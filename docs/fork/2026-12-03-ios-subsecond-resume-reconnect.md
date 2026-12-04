# iOS 回前台/切网 ~1 秒极速重连收口方案（消除剩余串行等待）

日期：2026-12-03  
目标仓库：`Xagent-iOS`（`app/`、`packages/dsh_client`、`packages/dsh_remote`）  
前置基线：已完成 T0–T7 打点、`snapshotFirst` 默认开启、正文与侧边栏本地快照缓存（`7d1ef00`~`cc0637f`）、Wi-Fi off-LAN 2s 压缩（`1f7be5b`）及 `flutter_webrtc` 字典遍历崩溃修复（`40c53fa`）  
关联文档：[2026-12-01-ios-remote-session-recovery.md](2026-12-01-ios-remote-session-recovery.md)、`docs/superpowers/plans/2026-12-01-ios-remote-session-recovery.md`

---

## 1. 背景：首屏缓存已秒出，为什么真实重连有时仍要 5~12 秒？

目前 iOS 冷启动与切后台回来的**视觉首屏**已由本地缓存兜底，但底层真实连接恢复（顶部/侧边栏变回真实在线并拿到最新增量）在锁屏数分钟后回来时，仍存在 **5 段客户端自设的串行等待**（含实测记录中出现的 `12302ms` 回落）：

1. **回前台死连接探活傻等超时 + 退避睡眠（白花 ~2.4s）**：
   - iOS 锁屏挂起后旧 Socket 已成黑洞，回前台探活等满预算才关闭，随后 `DshMux._handleLoss` → `_scheduleRetry()` 又先睡 `250~500ms` 才开始拨号；若挂起恢复交界处已有卡在半路的 `_connecting`，`mux.reconnect()` 因 `if (_connecting != null) return` 直接空转，还可能复用 `RemoteServerApi._http` 挂起前残留的死 Keep-Alive Socket。
2. **外层 `RelayHostLink.resolveHost` 仍在拉全量主机列表（多花 1~2 轮串行 HTTP）**：
   - 见实施计划进度记录：`connectHost` 内部虽已改用最小 stub，但生产入口 `connection_state.dart` 传给 `RelayHostLink` 的 `resolveHost` 每次重连仍在执行 `backend.listHosts(refresh: true)`（先 `GET /api/v1/devices` 全表，再对每台主机并发查详情，之后 `_openHostSessionOnce` 里又查一次目标 `api.device`），尚未真正达成「零次列表查询、一次单机查询」。
3. **`_directCooldown` 只有 45 秒，锁屏超过 1 分钟就“失忆”重撞 2 秒直连墙（白花 ~2.3s）**：
   - `remote_account.dart:1511, 1738` 将直连失败冷却写死为 **45 秒**。在公司/咖啡厅异地 Wi-Fi 下锁屏 2~5 分钟解锁，45 秒冷却早已过期，明知网络没变却每次重新跑一轮 WebRTC 2s 超时 + 拆第 1 条 WS + 建第 2 条纯 Relay WS。
4. **快切条件存在路由盲区（解释真机 `12302ms` 回落）+ 同局域网直连卡等云端凭据**：
   - 当前 `remote_account.dart:1668, 1698` 把蜂窝快切绑定在 `preferred.first != lan`，把 Wi-Fi 快切绑定在 `preferred.first == lan`；当 VPN 开启或启动瞬态 `checkConnectivity()` 超过 `500ms` 返回 `RemoteNetworkRoute.unknown` 时，容易漏出预期分支，且 `preferred` 在 `:1672` 被改写会影响 `hintKey` 稳定性。
   - 同时在家里同局域网恢复时，`webrtc_transport.dart:151` 在创建本机 `RTCPeerConnection` 前必须串行阻塞等待云端 `GET /api/v1/turn/credentials` 返回，拖慢本该毫秒级接通的内网 `192.168.x.x` 直连。
5. **计划台账遗留的 2 个小缺口**：
   - 未决 #3：冷启动时 `SessionsController.build()` 未像 `ChatController` 那样监听 `relayAccountProvider` `signedIn`，导致冷启动侧边栏会话列表不显示本地缓存；
   - 未决 #4：连接在后台断开时，侧边栏底部 `RelayHostLink._status` 偶现仍停留在 `connected` 状态。

---

## 2. 改后目标链路（纯移动端改动，零服务端改动）

- **异地 Wi-Fi / 蜂窝锁屏数分钟后解锁回 App（~1.2 ~ 1.5s 恢复在线）**：
  `0.0~0.7s` 快速探活判死（当场掐断卡超 1s 的僵尸拨号并刷新 HTTP 连接池）→ **0ms 立即重拨** → `describeHost` 单机直查（0 次列表查询）→ 命中同网络 **30 分钟直连冷却**（0s 跳过 WebRTC，只建 1 条纯 Relay WS）→ Noise 握手 + 快照上屏。
- **同局域网 Wi-Fi 锁屏数分钟后解锁回 App（~1.0 ~ 1.4s 恢复在线）**：
  `0.0~0.7s` 快速探活 → **0ms 立即重拨** → 单机直查 + 信令 WS → **不等云端 TURN 凭据**直接用内网 `host` candidate 秒通 LAN DataChannel → Noise 握手 + 快照上屏。

---

## 3. 具体改动清单（与 Android 共享包保持同构）

### Task 1：补齐 `describeHost(hostId)` 端到端单机恢复拨号（清零全表 `listHosts`）
- **位置**：`packages/dsh_remote/lib/src/account/remote_account.dart`、`app/lib/remote/relay/relay_backend.dart`、`dsh_remote_backend.dart`、`app/lib/state/connection_state.dart`。
- **做法**（与 Android `a2709f1` 对齐）：
  1. `RemoteAccount` 暴露 `Future<RemoteHost> describeHost(String hostId)`（调用单机 `api.device(token, hostId)` + 本地 `_loadPins()` 计算 `trust`；`peer.online` 缺省时置 `true` 交由连接阶段权威裁定，`online == false` 正常标记离线）；
  2. `RelayBackend` / `DshRemoteRelayBackend` 暴露 `describeHost(String hostId)` 并写入 `_hosts[host.id]`；
  3. `connection_state.dart` 中 `RelayHostLink` 的 `resolveHost` 优先调 `backend.describeHost(host.id)`，仅在返回空或抛错时回退 `backend.listHosts(refresh: true)`。
- **验收断言**：已配对主机冷启动恢复与断线重连全程 `GET /api/v1/devices`（列表）请求次数为 **0**，单机描述查询正常恢复。

### Task 2：统一已配对快切条件 + 30 分钟同网冷却 + 内网跳过云端凭据
- **位置**：`packages/dsh_remote/lib/src/account/remote_account.dart`、`lib/src/transport/webrtc_transport.dart`。
- **做法**：
  1. **不改写 `preferred` 列表，保持 `hintKey` 纯物理路由语义**：移除 `:1668-1676` 对 `preferred` 的重排；统一定义恢复快切条件 `final isRecovery = carrier.everConnected || alreadyPaired;`：
     - 蜂窝路由（`preferred` 不含 `lan`）：当 `isRecovery` 为真时，`wantDirect = false; wantTurn = false;` → **0s 等待直走纯 Relay**（连 `p2p` 打洞窗口也跳过）；
     - Wi-Fi 或 `unknown` 路由（含 `lan`）：当 `isRecovery` 为真时，保留 `wantDirect` 但压至 `1.5~2s` 探针预算、`wantTurn = false`、`honorServerTimeout = false`，且**传入空 ICE 凭据回调 `(_) async => const <RemoteIceServer>[]` 跳过云端 `turnCredentials` HTTP 请求**，让同局域网 `host` candidate 秒连、异地 Wi-Fi 1.5~2s 必落纯 Relay（彻底消除 `12302ms` 盲区）。
     - 首次未配对连接（`!isRecovery`）完整保留 `8~15s + STUN/TURN` 跨网打洞阶梯。
  2. **延长 `_directCooldown` / `_turnCooldown` 至 30 分钟**：
     - 将 `:1511` 与 `:1738` 的 `Duration(seconds: 45)` 改为 **`Duration(minutes: 30)`**；物理路由变化（`oldHint != hintKey`，`:1680`）照常立即清除冷却。

### Task 3：700ms 唤醒探活 + 0ms 立即重拨 + 取消卡死拨号与僵尸连接池
- **位置**：`app/lib/remote/relay/dsh_remote_backend.dart`、`packages/dsh_remote/lib/src/carrier/tunnel_carrier.dart`、`packages/dsh_remote/lib/src/server/server_api.dart`、`packages/dsh_client/lib/src/mux.dart`。
- **做法**：
  1. 回前台 `kick` 探活预算从 `2s` 收紧至 **`700ms`**；探活返回 `false` 时立即调用 `carrier.reconnect()` 发起重拨，不再等 `DshMux._scheduleRetry()` 的 `250~500ms` 退避 Timer；
  2. `RemoteServerApi` 增加 `resetConnections()` 重置空闲 `HttpClient` 连接池，避免挂起唤醒后写入半死 Keep-Alive Socket；
  3. `RemoteTunnelCarrier.reconnect()` / `DshMux.reconnect()` 支持打断已卡住超过 `1000ms` 的在途 `_opening` / `_connecting`（通过代次标记作废旧尝试并安全关闭迟到连接），确保解锁回前台那一刻立即使用活网络发起新连接。

### Task 4：顺手收口侧边栏两处遗留小缺口（未决 #3、#4）
- **位置**：`app/lib/state/sessions_state.dart`、`app/lib/remote/relay/relay_backend.dart`。
- **做法**：
  1. **未决 #3（冷启动侧边栏会话列表缓存）**：参照 `ChatController`（`cc0637f`），在 `SessionsController.build()` 增加 `ref.listen(relayAccountProvider.select((a) => a.value?.signedIn == true), ...)`，账号就绪瞬间若当前仍无实时列表则重读一次 `session_list_cache`；
  2. **未决 #4（侧边栏底部连接状态 stale）**：核对回前台 `kick()` 探活期间及失败切 `reconnecting` 时 `RelayHostLink._onRelayState` 的广播时序，确保探活判死进入重拨瞬间底部状态立即翻转为「重连中」，恢复后翻回「已连接」。

### Task 5：接入 Host 统一入口 `liveActivity/track`（打通原生 DSH 锁屏推送 + 粘性换卡守卫）
`Xagent` 仓库已在 Host 插件侧落地统一路由 `liveActivity/track`（覆盖原生 DSH、Claude Code、Codex，见 `Xagent/packages/plugin/src/managed-agent-gateway.ts`），但当前 iOS 客户端仍停留在仅限托管会话的旧入口：
- **现状缺口**：
  1. `app/lib/state/host_live_activity_state.dart:141, 170` 用 `managedSessionProvider(session) == null` 硬拦截了所有不带 `projections.managedAgent` 的会话——而真正的**原生 DSH 会话永远不带 `managedAgent` 标识**，导致原生 DSH 100% 进不了二期 APNs 锁屏推送路径；
  2. `app/lib/notify/host_live_activity.dart:50` 仍固定调用旧方法 `'managedAgent/trackLiveActivity'`，且客户端本地白名单 `packages/dsh_remote/lib/src/carrier/tunnel_carrier.dart:49` 尚未登记 `'liveActivity/track'`；
  3. `app/lib/state/host_live_activity_state.dart:38-43` 在 `currentSessionProvider` 变化时无条件调用 `_stopCurrent()` 立即撤卡，尚未落实四端约定的粘性换卡规则。
- **具体做法**：
  1. **客户端隧道白名单放行**（`packages/dsh_remote/lib/src/carrier/tunnel_carrier.dart:49`）：在 `harnessRemoteAllowlist` 中新增 `'liveActivity/track'`（保留 `'managedAgent/trackLiveActivity'` 兼容旧版 Host）。
  2. **优先调 `liveActivity/track` + 旧 Host 回退**（`app/lib/notify/host_live_activity.dart`）：
     - `LiveSnapshot` 增加可选字段 `final String? source;`；
     - `trackLiveActivity()` 优先调用 `'liveActivity/track'`；仅当旧 Host 返回 `METHOD_NOT_ALLOWED / METHOD_NOT_FOUND / gateway/method-not-found / gateway/not-found` 时回落调用 `'managedAgent/trackLiveActivity'`；
     - 无活跃轮次错误码同时识别 `'TURN_NOT_ACTIVE'` 与旧 `'MANAGED_TURN_NOT_ACTIVE'`。
  3. **放开原生 DSH 跟踪 + 落实粘性换卡条件**（`app/lib/state/host_live_activity_state.dart`）：
     - 移除 `managedSessionProvider(session) == null` 过滤条件，让远程 Relay 连接下的原生 DSH、Claude Code、Codex 统一走 Host 跟踪器；
     - **粘性主卡切换**：当 `_tracker` 正在跟踪活跃会话 A、用户切换浏览会话 B 时，**不要立即 `_stopCurrent()` 撤掉 A**；先对 B 发起一次快照查询，**仅当 Host 确认 B 有活跃轮次（非终态）且异步返回时 `ref.read(currentSessionProvider)` 仍为 B**，才停止 A 并建 B 的新卡；若 B 是空闲历史会话、查询报 `TURN_NOT_ACTIVE` 或用户已切到 C，则继续保留 A 的活动卡。

---

## 4. 验证门禁

1. `packages/dsh_remote` 全量单测通过，新增断言：
   - 同网络异地 Wi-Fi 直连超时后，5 分钟内再次重连 0 次 WebRTC 协商、直接走纯 Relay；切网后冷却清零；
   - 已配对恢复路径试 `lan` 时 `turnRequests` 为空（0 次 `/api/v1/turn/credentials` 调用）；
   - 已配对主机通过 `RelayHostLink` 恢复时 `GET /api/v1/devices` 全表请求为 0 次；
   - 卡住 >1s 的在途拨号被 `reconnect()` 立即打断重拨，迟到旧连接自动关闭无泄漏；
   - `harnessRemoteAllowlist` 放行 `'liveActivity/track'`。
2. `packages/dsh_client` 与 `app` 相关单测、`flutter analyze` 零警告，新增覆盖：
   - 原生 DSH 会话（无 `managedAgent` 投影）能触发 `liveActivity/track` 建卡与 token 注册；旧 Host 返回 `METHOD_NOT_ALLOWED` 时托管会话平滑回落 `managedAgent/trackLiveActivity`；
   - 粘性换卡三场景：跟踪运行中的 A 时点开空闲历史会话 B（A 保留不撤）、查询 B 期间切到 C（不误绑 B）、B 确认运行中且仍停留在 B（正常换绑到 B）。
   - 同步更新 `docs/superpowers/plans/2026-12-01-ios-remote-session-recovery.md` 进度记录。
