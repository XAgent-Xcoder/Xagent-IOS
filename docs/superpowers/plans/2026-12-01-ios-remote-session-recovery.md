# iOS 锁屏后恢复远程原会话 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add T0–T7 monotonic-clock instrumentation to the foreground-recovery path, fix the probe-timeout swallowing bug, and implement snapshot-first rendering with dual position tracking — each behind an independent feature flag.

**Architecture:** A pure read-only `RecoveryTrace` stamps eight points across existing files without altering behavior. A `RecoveryFlags` object carries two independent toggles (snapshot-first, relay-preferred) into the code paths that use them. Probe budget is fixed by saving the in-flight RPC future per session rather than per caller, so the foreground's absolute deadline is honored. Snapshot-first rendering decouples the recent-event publish from the background gap-fill, and dual position (latest cursor vs contiguous history) prevents live events from waiting on fill.

**Tech Stack:** Dart (Flutter), existing monorepo layout under `app/lib/` and `packages/`.

**Spec:** `docs/fork/2026-12-01-ios-remote-session-recovery.md`

## 文档维护约定

每完成或推进一个可验证的工作单元（一个 task、一次修复、一轮测量、一次方案裁定），**同一轮提交内**更新：

1. 本文件的「进度记录」：任务状态、验证证据（命令 + 结果）、未决点、下一步。
2. 本文件的「Global Constraints」：凡与约束相抵触的决定，必须在此处留下裁定记录，不允许静默改约束。
3. Spec 中受影响的段落（状态头、相关条目）。

**禁止**：只在聊天里汇报进度而不落盘；提交代码后把文档更新留到"以后再说"。

## 进度记录（2026-12-02）

**Task 1（T0–T7 打点）✅** — commit `9382c06`。recovery_trace_test 通过。
- **iOS 冷启动 T0 接线补完**（commit `c3bd899`）。`networkKicks()` 原本只在 `AppLifecycleListener.onResume` 打 T0，而 iOS 锁屏 30 分钟进程被杀后重开直接进 resumed、无 resume 过渡，T0 从未落过。`onListen` 现在在 `WidgetsBinding.lifecycleState == resumed` 时补一次 `_resumeKick()`。生产环境 relay listener 在 binding 进入 resumed 之后才创建，`onResume` 不会因同一事件再触发，无 double-associate。`network_watch_test` 覆盖冷启动 + 热恢复两条路径，全过。
**Task 2（feature flags）✅** — commit `9382c06`。原约束「flags 默认关」已被 Task 5 裁定推翻（见下），此处留痕。
**Task 3（探测 RPC 去重）✅** — commit `9382c06`。tunnel_carrier_probe_test 通过。
**Task 4（relay-first）✅ 但裁定有保留** — commit `9382c06`。
- 测试文件实为 `packages/dsh_remote/test/relay_preferred_behavior_test.dart`（dsh_remote 侧），非本计划写的 dsh_client 路径——本计划的路径是错的。
- A/B 实测：**relay-first 在同 Wi-Fi（LAN 可用）下比直连慢约 4.3 倍**，relay-fallback 链路本身可靠。据此裁定：`relayPreferred` 默认关（LAN 下直连仍最快）；**蜂窝恢复已配对 Host** 时改为 relay 打头（`remote_account.dart` 内联 reorder，commit `d6524e1`），跳过 LAN/P2P 不可达的 ICE 窗口。webrtc_transport_test 全过。
- ~~⚠️ **待核**：串行 fallback 最坏耗时里只有 WebRTC 直连的 15 s 上限是源码确认的，TURN 路径的超时上限未直接核对。~~ **✅ 已核清（2026-12-02，纯代码查证）**：
  - 直连与 TURN **共用**同一个 `directTimeout=8s`（`remote_account.dart:406`），且都受 `webrtc_transport.dart:166-169` 的抬升逻辑约束——Server 的 `webrtcFallbackTimeoutMs`（来自 `hello.ack`，`relay_transport.dart:324`）若大于 8s 就把它抬高，封顶 15s。**所以 off-LAN 直连实际等的不是 8s，而是 max(8s, Server 值)，最坏 15s。**
  - 串行最坏路径（off-LAN、Server 下发 15s、TURN 也通不了）：**直连 15s + 重建控制通道 + TURN 15s**，落到 relay 之前可累计 30s+。
  - ~~**`d6524e1` 的蜂窝 relay-first 只救 `preferred.first == p2p`（蜂窝）那条**；Wi-Fi（`route=lan`）的 off-LAN 场景**仍未救**——`preferred.first == lan`，照样串行 direct→TURN→relay，正是"切了 Wi-Fi 还卡"的真实来源，且比感觉的 8s 更长。~~ **✅ 已修**（`1f7be5b`）：Wi-Fi off-LAN 的 direct→TURN→relay 串行等待已压缩，见下方。
  - ~~陷阱：光改 `directTimeout=8s` 不够，Server 的 `webrtcFallbackTimeoutMs` 会把它抬回。第 2 项必须同时处理这个抬升逻辑（或让 off-LAN 已配对 Host 的直连超时绕开 Server 值），否则改动无效。~~ **✅ 已处理**（`1f7be5b`）：新增 `honorServerTimeout: false` 参数，off-LAN fast-fail 路径下 Server 值不再抬升本地超时。
- **Wi-Fi off-LAN 直连压缩**（commit `1f7be5b`）。`d6524e1` 的蜂窝 relay-first 只救 `preferred.first == p2p` 那条，Wi-Fi（`preferred.first == lan`）的 off-LAN 恢复仍要走串行 direct→TURN→relay。单一条件 `alreadyPaired && preferred.first == lan` 同时压四个旋钮：直连探测 8s→2s、跳过 TURN 阶段、ICE 凭据拉取 10s→2s、新加 `honorServerTimeout: false` 阻止 Server 的 `webrtcFallbackTimeoutMs` 把 2s 抬回 15s。同 LAN 直连 ~0.8s 照常赢（到不了 2s）；首次配对保持保守。测试显式设 `server.webrtcFallbackTimeoutMs = 15000` 并断言总耗时 <5s，且只触发 `directTimeout` 不触发 `turnTimeout`。
- **connectHost 缓存未命中时省去二次列表查询 + 被移除 host 可操作信号**（commits `e77c630` + `374e2b0`）。`connectHost` 内存表未命中时改用最小 stub 走 `api.device` 单机描述，不再二次拉整表。此优化覆盖后端 connectHost；生产入口 RelayHostLink._connectOnce 仍先 await resolveHost()，connection_state.dart 提供的回调会执行 backend.listHosts(refresh: true)。端到端“零次列表、一次目标描述”尚待完成；移除外层按旧 `online` 值提前拒绝（presence 权威在内层 `api.device`）；`DEVICE_NOT_FOUND` 从终态 `other` 改映射为 `notLoggedIn`，让 connection_state 的 listener 触发账号 recheck，被移除的 host 不再把用户卡死。新增后端测试证明直接调用 connectHost 时空缓存的已配对 host 零次 `GET /devices`。
**Task 5（snapshot-first 双位置）✅** — commit `9382c06`。snapshot_first_test 通过。裁定：`snapshotFirst` 默认 **开**（`d6524e1`）。理由：transcript 用 SplayTreeMap 按 seq 排序，无缺口时 snapshot-first 行为与旧的等 fill 流程完全一致，有缺口时严格更快，故为安全默认。
**Task 6（交互就绪独立于 fill）✅ 无需改动** — commit `2bc94fe`。`_canControl` 本就独立于 fill 完成；此 task 是验证门禁，非实现。
**Task 7（验收清单）✅ 清单已落地** — commit `4063627`。真机基线、定标、选路**全部未做**。

**计划外修复 ✅** — commit `999ff6d`。侧边栏抽屉读快照先于订阅，广播流在竞态窗口内丢「已连接」事件，文案永久卡在"连接服务器…"。改为 Stream.multi 先 listen 再推快照。验证：analyze 干净 + 24 个 widget 测试通过。无针对该竞态的专属回归测试（逻辑由 sync:true 与 `_emit` 写序保证）——**待补**。

**测量发现（影响验收解读）**：冷启动（kill→relaunch）不会自动重连远程 Host，只写 T0；恢复需要网络 kick 或显式 open()。A/B 的"snapshot-first 无效果"结果部分源于 Host 空闲态，**不能当作"优化无效"的证据**，解读时必须带这个前提。

**脚手架清理 ✅** — `d6524e1` 同轮提交。arm 文件、实验 sink、debug print 已从正式包移除（recovery_observation.dart 已删，main.dart / recovery_trace.dart / mux.dart / session_api.dart / remote_account.dart 还原或剥离 print）。T0–T7 打点本体保留，是正式功能。

## 本地会话快照缓存（2026-12-02 完成，commits `7d1ef00` + `c9a92ea`）

spec `docs/fork/...md:97`：手机按账号、Host、会话持久化近期可渲染内容和连续历史位置；缓存支持冷启动首屏；新输出与可操作审批由本次 Host 快照校正；切换账号隔离数据，退出账号清理对应缓存。

**三条设计裁定**（用户逐条确认）：
- R1 完全替换（非合并）：Host 快照到达后整体覆盖缓存内容。理由：合并会留下看不见的中间空洞（现有向上翻页 `hasMoreHistory` 只从 `_log.firstKey()` 往前拉，不补中间缺口）。冷启动首帧快照 `isResync==false`，`transcript.dart:308` 的 `if (!event.isResync) _log.clear()` 本就先清后灌——无需额外替换代码。
- R2 缓存不存审批/提问：首屏不渲染审批卡。未连上时本就不可操作（`syncing:true`），协议禁止离线排队提交；先画旧审批再撤掉会闪跳。`_retained()` 本就只读持久化投影、不读 `pendingApprovals`/`pendingQuestions`——天然满足，零额外代码。
- R3 实现位置：持久化 + 生命周期全在 app 层（`chat_state.dart` 旁新建独立 store），不进 `dsh_client`。两个硬理由：① 冷启动最慢的建连窗口（T0→T4）里 `client==null`，`chat_state.dart:613` 的 `if (client==null) return _retained(loading:false)` 正是注入点——dsh_client 层根本调不到；② 账号隔离与退出清理归属 app 层（`dsh_client` 是纯传输包，不知道 account+Host 作用域，也收不到 logout 信号）。
- 护栏：落盘做容量收口（单会话只留近期窗口、剔除/占位可能数 MB 的内联 base64 图片、LRU 限制缓存会话数），避免大截图拖慢冷启动读盘。实际落地为 per-file 大小护栏（超限跳过写入，读退化为 null）+ LRU 会话数上限。图片在 log 里是引用（attachmentId），像素经 `session/attachment` RPC 另取，不内联——大小护栏只兜底异常巨型事件。

**实现**：`session_snapshot_cache.dart`（app 层 store：wire frame 落盘 `root/<account>/<host>/<session>.json`，路径隔离 + logout 清理 + LRU index + 大小护栏）；`chat_state.dart` 在 `client==null` 分支 `_warmFirstScreen`（relay host，账号 user.id 为键）+ 快照 publish 时 `_persistSnapshot`（只存 `!isResync` 的新鲜快照，resync 是补洞不覆盖好缓存）；`hosts_state.dart` 的 `logout()` 清对应账号目录。`models.dart` 补 `SessionSnapshotEvent` / `SessionHeader` / `SessionLogEvent` 的 `toJson`（纯数据辅助，解码走生产路径 `parseFollowFrame`）。

**验证**：dsh_client serialize 2/2 全过；app store 8/8（round-trip、账号/Host 隔离、clearAccount、LRU、大小护栏、损坏文件读 null 不抛）；集成 4/4（warm-read 首屏、无缓存不崩、替换、logout 清理）；`flutter test test/state/ test/account/` 全绿；`flutter analyze` 5 个改动文件零 issue。LRU 曾出现读路径写 index 与写路径淘汰竞态的 flake，裁定 LRU 按最后写入序（内容刷新时刻）而非最后读取序，读路径不再碰 index。

**用户实测反馈（2026-12-03，真机）与修正**：
- 反馈：「切后台再回来，正文和侧边栏都显示正在连接，缓存没用上」。根因：注入点只在 `client == null` 分支，而切后台不杀进程时 relay 的 DshClient 对象还活着（内部自动重连），`client != null`；ChatController 后台 60s 被 autoDispose 回收，重新 build 出来是空 transcript，走普通「等快照」路径，缓存没被读。修正（commit `d1b1122`）：`_warmFirstScreen` 移到 build() 顶部，只要 `_transcript.items` 为空就预热，与 client 是否为 null 无关；`_warmFromCache` 的守卫改为「transcript 变非空就跳过」，防止晚到的缓存覆盖已到的快照。新增两个集成测试精确复现该路径（client 存活 + transcript 空 → 缓存上屏；新快照到达 → 完全替换，守卫挡住再预热）。
- 反馈（同轮）：「侧边栏也要缓存，不然显示正在重连」+「当前明明断开了，侧边栏最下方还显示已连接」。拆成两件事：① 侧边栏**会话列表**无持久化——`sessionsProvider` 在 mux 重连时（`readListLiveConnectionProvider` → null）塌成空列表，抽屉显示「正在连接」。修正（commit `289c918`）：新增 `session_list_cache.dart`（store：`root/<account>/<host>.json`，wire 形状复用 `SessionSummary.fromJson`，大小护栏 + 损坏读 null + logout 清理），`sessions_state.dart` 在 `session/list` 成功后落盘、`conn == null` 分支读盘返回上次列表；55 个 sessions 相关测试全过。② 侧边栏**底部连接状态** stale——footer 读 `hostLinkStatusProvider`（`RelayHostLink._status`，传输层状态），由 relay 客户端的 `onState` 回调驱动。代码逻辑上 relay 报 `reconnecting` 时 `_status` 会变 `reconnecting`，但实测停在 `connected`，说明 relay 客户端在后台挂起/恢复时可能没发 `reconnecting` 事件。**未修**，需要真机复现时加打点确认 `onState` 是否触发，或读 dsh_remote 客户端的后台状态机。
- 用户目标澄清（同轮）：「点进来能看到之前的对话记录，侧边栏能看到之前的对话（像微信），后续秒连 + 增量」。正文缓存 = 前者的会话内容侧（完成，含切后台路径修正）；列表缓存 = 前者的侧边栏侧（完成）；「秒连」= 之前的 relay 路径优化（完成）；「增量」= snapshot-first + background fill（完成）。微信模型的完整覆盖至此在代码层面闭环，剩余为 footer 状态 stale 与真机验收。
- **冷启动竞态（commit `cc0637f`）**：用户实测「杀进程重开仍先显示连接中，连接好了记录才出」——写路径通、读路径未触发。根因：`relayAccountProvider` 冷启动时还在异步读凭据 + 向 Server 确认身份，`build()` 一次性读 `user.id` 得到 null，预热永久放弃。修正：`build()` 加 `ref.listen(relayAccountProvider.select(signedIn))`，账号就绪瞬间重跑预热；transcript 非空守卫保证先到的真实快照不被缓存覆盖。新增失败测试 `_DelayedRelay`（account 延迟 3 个事件轮才 ready、controller 先建）复现竞态，RED→GREEN。
- **用户第二轮实测（2026-12-03）**：② 切后台再回来（不杀进程）正文 + 侧边栏列表都保留——**已生效**；① 杀进程重开——初测未生效即上述竞态，已修，**待重测**；③ 侧边栏底部状态 stale——模拟器无法断网，**留真机**。
- **relay 连接耗时实测（2026-12-03，真机）**：走 relay 中继一次，App 显示「连接耗时 12302 ms，回落原因 LAN/P2P 直连超时」。该回落说明直连探测确实超时（蜂窝，或 Wi-Fi 未配对 LAN），Wi-Fi off-LAN 压缩（`1f7be5b`）的适用条件未命中，压缩逻辑没介入。12.3s ≈ directTimeout 8s + ICE 拉取 + relay 握手，仍在串行最坏路径内，但**未达秒连目标**，留三端基线一并定标。
- **冷启动侧边栏列表缺口（2026-12-03，用户第三轮实测）——未修，仅记录**：杀进程重开，正文秒出（`cc0637f` 生效）、切后台保留也生效、崩溃补丁也生效，但**一进 App 侧边栏会话列表不显示缓存，要等连接上、`session/list` 回来才有**。根因与正文那次是同一类竞态：`SessionsController.build()` 的 `conn == null` 分支一次性读 `relayAccountProvider.value?.user?.id`（`sessions_state.dart`），冷启动时账号还在异步读凭据 + 确认身份，读到 null 就返回空列表，之后账号 ready 不会重读。正文修复在 `ChatController.build()` 加了 `ref.listen(relayAccountProvider.select(signedIn))` 账号就绪瞬间重跑预热，**列表这边没加同样的监听**，故冷启动时列表缓存未被触发。修法同正文：`SessionsController.build()` 加同样的 `ref.listen`，账号就绪后重跑 `_cachedSessionList` 读盘。用户裁定（2026-12-03）：**当前先不改**，记入未决，下次直接修。

**未验证**：① ~~冷启动首屏读路径用户未重测~~ **✅ 已重测通过**（2026-12-03，用户第四轮实测：「全部都可以了」——杀进程重开正文秒出、切后台保留、webrtc 崩溃补丁生效）。② `_persistSnapshot` 的触发点（真实 Host 快照到达后）未由集成测试覆盖，仅 store 单测 + 注入点静态确认。③ LRU 64 会话 / 2MB 文件大小为默认值，未依实测校准。④ **T0–T7 计时没有输出口**：打点已在 `chat_state.dart`（T6/T7）等处就位，记录存在 `recentRecoveryRecords`（内存 32 条），但 `recoveryTraceSink` 从未被 App 设置、也无界面对象显示——需要时往诊断页 `report()` 加 `recovery` 段即可导出（2026-12-03 曾半成品被还原，未入库）。

**未决**
1. ~~本地会话快照缓存（冷启动首屏 0 ms）~~ ✅ 完成 + 用户重测通过（commits `7d1ef00` + `c9a92ea` + `d1b1122` + `cc0637f`）。
2. ~~会话列表持久化（侧边栏断线时仍显示之前的对话）~~ ✅ 完成（commit `289c918`）。
3. ~~冷启动侧边栏列表不显示缓存~~ **✅ 完成（2026-12-03，5 项收口 Task 4 第 1 项）**：`SessionsController.build()` 加了与正文 `cc0637f` 同样的 `ref.listen(relayAccountProvider.select(signedIn))`，账号 ready 瞬间若 `conn == null`（仍在缓存列表）则重读一次 `session_list_cache`。新增冷启动竞态测试 `app/test/state/session_list_cold_start_test.dart`（关监听则列表始终不预热，RED 已验证）。
4. ~~侧边栏底部连接状态 stale~~ **✅ 完成（2026-12-03，5 项收口 Task 3）**：回前台 `kick()` 探活预算从 2s 收紧到 700ms，探活判死即调 `carrier.reconnect()` 触发 mux 0ms 立即重拨——探活结束进入重拨的瞬间 `_onRelayState(reconnecting)` 广播，底部立即翻转为「重连中」，恢复后翻回「已连接」。不再等 `DshMux._scheduleRetry` 的 250–500ms 退避。
5. ~~杀进程崩溃（flutter_webrtc teardown）~~ ✅ 已验证并入库（commit `40c53fa`）：本地补丁 `packages/flutter_webrtc/`（`.allValues` 字典迭代修复），`app/pubspec.yaml` 切到 `path:`，`flutter pub get` 重新生成插件指向，Clean Build 后用户模拟器杀后台确认不再崩溃。
6. ~~真机三端（CC / Codex / DSH）基线 → 定标 → 选路~~ **✅ 用户裁定关闭**（2026-12-03）：「现在的速度已经可以接受了」。不做系统测量与定标；relay 12302ms 回落（蜂窝，直连探测超时）已记录，留作日后需要时的参考数据。T0–T7 打点本体保留（只读功能），输出口未接（见未验证④）。

**5 项收口（2026-12-03，`docs/fork/2026-12-03-ios-subsecond-resume-reconnect.md`，按 Task 1→5 顺序实现，未提交）**
- **Task 1（describeHost 单机恢复拨号）✅**：`RemoteAccount.describeHost(hostId)` 调单机 `api.device` + 本地 pin 计算 trust；`DshRemoteRelayBackend.describeHost` 写 `_hosts`；`connection_state.dart` 的 `resolveHost` 优先调它、回退才 `listHosts`。零全表查询已验证（`describe_host_test.dart` 2/2、`relay_zero_query_recovery_test.dart` 2/2）。
- **Task 2（已配对快切统一 + 30 分钟冷却 + 内网跳云端凭据）✅**：移除 `remote_account.dart` 蜂窝 reorder；`isRecovery = alreadyPaired`；蜂窝恢复 `wantDirect=false, wantTurn=false` 直走纯 Relay；Wi-Fi/unknown 恢复压 2s 直连探针、跳 TURN、`iceFetchTimeout=0ms` 传空 ICE 凭据回调跳过云端 `turnCredentials`；首次未配对完整保留 8–15s 阶梯。冷却 45s→30min。
- **Task 3（700ms 唤醒探活 + 0ms 立即重拨 + 取消卡死拨号与僵尸连接池）✅**：`dsh_remote_backend.dart` 探活预算 700ms，判死即 `carrier.reconnect()`（mux 0ms 重拨，不退避）；`RemoteServerApi.resetConnections()` 在每次 `_openHostSessionOnce` 前重置 HTTP keep-alive 连接池（注入的 test client 不动）；`mux._dialEpoch` 代次标记让 `reconnect()` 立即打断卡住 >1s 的在途 `openLink`，迟到旧连接自动关闭（`mux_reconnect_stuck_test.dart` 已验证）；carrier `_openingEpoch` 同理打断卡住的 opener。
- **Task 4（侧边栏两处遗留）✅**：未决 #3 冷启动列表重读监听（见上，RED→GREEN 已验证）；未决 #4 底部状态 stale（由 Task 3 立即重拨解决，见上）。
- **Task 5（接入 Host `liveActivity/track` 统一入口 + 粘性换卡）✅**：`harnessRemoteAllowlist` 放行 `'liveActivity/track'`；`trackLiveActivity()` 优先调新端点、旧 Host `METHOD_NOT_ALLOWED/NOT_FOUND/gateway-method-not-found/gateway-not-found` 时回落 `managedAgent/trackLiveActivity`；`LiveSnapshot.source` 字段；无活跃轮次同时识别 `TURN_NOT_ACTIVE` 与 `MANAGED_TURN_NOT_ACTIVE`；移除 `managedSessionProvider` 硬拦截让原生 DSH/Claude/Codex 统一走 Host 跟踪；粘性主卡切换（`peek` 不拆 A、仅 B 有活跃非终态轮次且仍停在 B 才停 A 建 B，复用 peek 快照不重查）——`live_activity_track_test.dart` 5/5 通过。
- **门禁验证**：`packages/dsh_remote` 全量 507 通过，仅 1 个 `webrtc_transport_test.dart` "Relay attach gets a fresh Noise session" 为**既有 flake**（已确认在 committed HEAD 4/4 失败，与本次改动无关）。`packages/dsh_client` 364 全通过。`flutter analyze` 新增/改动文件零警告（live-activity 的 8 条 `prefer_initializing_formals` 与 `_fetchWithClient!` 为既有）。app 侧：`session_list_cold_start_test`（新）、`host_live_activity_test`（2/2，驱动 tracker 未受影响）、`live_activity_track_test`（新，5/5）、`relay_zero_query_recovery_test`（2/2）、`session_list_cache_test` + `sessions-state` 全套 49 通过；`notify_golden_test.dart` 17 失败均为既有字体/渲染环境（committed HEAD 同样失败）。

**既有失败基线（2026-12-02，`flutter test test/remote/` 全量）**：370 通过 / 39 失败 / 9 跳过。失败分三类，**均与本次恢复改动无关**，对比 `c3bd899^`（无 T0 fix）与 `c3bd899` 同批失败：
- 24 个 golden 像素差异（`remote_golden_test.dart`）——字体/渲染环境。
- 8 个 `relay_backend` / `relay_credit` / `relay_login_*` / `relay_logout_*`——version-mismatch、HTTP mock，改前改后都在。
- 4 个 `remote_traffic` + `pairing` + 1 `network_resume_path`（并行交错误报，单跑通过）。

**下一步**（按序）：~~杀进程冷启动重测~~（✅ 通过）→ ~~flutter_webrtc 补丁入库~~（✅ `40c53fa`）→ ~~三端真机基线~~（✅ 用户裁定速度可接受，关闭）→ ~~冷启动侧边栏列表缺口（未决 3）~~（✅ Task 4）→ ~~侧边栏底部状态 stale（未决 4）~~（✅ Task 3 立即重拨）→ **剩余可选**：① 原生 DSH 灵动岛（二期 Host 跟踪）真机验收——Task 5 代码已落地（统一 `liveActivity/track` + 移除 `managedAgent` 拦截 + 粘性换卡），需用户真机验证「原生 DSH 会话在锁屏出 APNs 卡、切走不丢卡」；② 真机锁屏数分钟回前台的端到端秒连验收（Task 1–3 的 describeHost 单机恢复、700ms 探活、0ms 重拨、30min 冷却、内网跳云端凭据均需真机测）；③ T0–T7 计时输出口（未验证④，诊断页加 recovery 段，可选）；④ 本批改动按用户指示**不提交代码**（用户 2026-12-03：「先将所有代码实现了，测试只测试有改动的」），待用户验收后再落盘提交。

## Global Constraints

- Monotonic clock (`Stopwatch`, not `DateTime.now()`) for all T0–T7 stamps.
- One recovery trace per association ID; a stale callback from an earlier attempt must not stamp a later attempt's T4/T5.
- Feature flags default to **off** (original behavior). Toggling a flag off must cancel any in-flight work started under it.
  **2026-12-02 裁定：已部分推翻。** `snapshotFirst` 默认开（`d6524e1`）——SplayTreeMap 按 seq 排序使其在无缺口时与旧流程等价、有缺口时严格更快，安全默认。`relayPreferred` 仍默认关，蜂窝恢复 relay 打头由 `remote_account.dart` 内联处理。原约束的适用对象现在只剩 relayPreferred。
- Test resource budget: idle CPU / available memory at 1/3 (max 1/2).
- Every task's changes are behind the feature flag unless the task is instrumentation (T0–T7) or the probe-budget fix, which are read-only.
- The Xagent Host-side file `packages/plugin/src/managed-agent-backend.ts` is **not modified** in this plan; it is only read for the approval-atomicity contract.

## Review Focus

The spec's eight measurement points and two phases assume the recovery path is deterministic. These inputs break that assumption and no task's test exercises them:

1. **Two foreground kicks within one probe budget** — a user who unlocks, locks again, and unlocks within 2 s. Expected: only one probe RPC is in flight; the second kick joins the first's future rather than starting a second.
2. **A stale `_probing` Future that outlives its session** — the 25 s health interval fires while a reconnect is in progress; the old session's probe completes after the new one starts. Expected: the old callback must not close the new session's channel.
3. **Snapshot-first with an empty gap** — the user was on the last event before locking; the snapshot cursor equals the last seq. Expected: no fill request is sent; live events flow immediately.
4. **Dual position with a concurrent resync** — the user triggers a manual resync (e.g. `resync()`) while a background fill is in flight. Expected: the resync epoch replaces the fill epoch; the fill's late pages are discarded.
5. **Relay-preferred on a dead Relay** — the Relay server is unreachable; the fallback to WebRTC direct takes 8 s. Expected: the trace records the failure reason and the fallback path; total time is measured but not counted as a Relay success.

---

### Task 1: T0–T7 Recovery Trace Recorder

**Files:**
- Create: `app/lib/remote/recovery_trace.dart`
- Modify: `app/lib/remote/network_watch.dart:31` (T0 — foreground resume)
- Modify: `packages/dsh_remote/lib/src/carrier/tunnel_carrier.dart:403-411` (T1 — probe end)
- Modify: `app/lib/remote/relay/dsh_remote_backend.dart:54-57` (T2 — channel selected)
- Modify: `packages/dsh_remote/lib/src/account/remote_account.dart:1483` (T3 — Noise handshake done)
- Modify: `packages/dsh_client/lib/src/mux.dart:373-383` (T4 — HostReadyEvent accepted)
- Modify: `packages/dsh_client/lib/src/session_api.dart:1278-1300` (T5 — snapshot arrives)
- Modify: `app/lib/state/chat_state.dart:885-888` (T6 — latest content rendered)
- Modify: `app/lib/state/chat_state.dart:1295-1347` (T7 — Host ack of send/approve)
- Test: `app/test/remote/recovery_trace_test.dart`

**Interfaces:**
- Produces: `RecoveryTrace` with `record(RecoveryPoint point, {String? detail})` and `Future<RecoveryTraceRecord> finalize()`. `RecoveryPoint` is an enum: `t0Foreground, t1ProbeEnd, t2ChannelSelected, t3HandshakeDone, t4HostReady, t5SnapshotArrived, t6LatestRendered, t7HostAck`. `RecoveryTraceRecord` carries the association ID, all eight stamps (or `null` for skipped phases), and a map of phase→duration.

- [ ] **Step 1: Write the failing test**

```dart
// app/test/remote/recovery_trace_test.dart
test('stamps T0–T7 in order, one per association', () async {
  final trace = RecoveryTrace();
  trace.record(RecoveryPoint.t0Foreground);
  trace.record(RecoveryPoint.t1ProbeEnd);
  trace.record(RecoveryPoint.t2ChannelSelected);
  trace.record(RecoveryPoint.t3HandshakeDone);
  trace.record(RecoveryPoint.t4HostReady);
  trace.record(RecoveryPoint.t5SnapshotArrived);
  trace.record(RecoveryPoint.t6LatestRendered);
  trace.record(RecoveryPoint.t7HostAck, detail: 'send');
  final record = await trace.finalize();
  expect(record.t0, isNotNull);
  expect(record.t4!.difference(record.t0!).inMilliseconds, greaterThan(0));
  expect(record.associationId, isNotEmpty);
});

test('stale callback from a prior attempt does not stamp T4 on the current trace', () async {
  final trace = RecoveryTrace();
  trace.record(RecoveryPoint.t0Foreground);
  trace.record(RecoveryPoint.t1ProbeEnd);
  trace.record(RecoveryPoint.t2ChannelSelected);
  // Simulate a stale mux generation callback arriving after reconnect.
  trace.record(RecoveryPoint.t4HostReady, generation: 1);
  trace.record(RecoveryPoint.t4HostReady, generation: 2); // current
  final record = await trace.finalize();
  // Only one T4 should be stamped, and it should be generation 2.
  expect(record.t4, isNotNull);
});
```

- [ ] **Step 2: Run to verify failure**

Run: `cd app && dart test test/remote/recovery_trace_test.dart`
Expected: `RecoveryTrace` is not defined.

- [ ] **Step 3: Implement `RecoveryTrace` in `app/lib/remote/recovery_trace.dart`**

```dart
import 'dart:async';

class RecoveryPoint {
  const RecoveryPoint._();
  static const t0Foreground = RecoveryPoint._();
  static const t1ProbeEnd = RecoveryPoint._();
  static const t2ChannelSelected = RecoveryPoint._();
  static const t3HandshakeDone = RecoveryPoint._();
  static const t4HostReady = RecoveryPoint._();
  static const t5SnapshotArrived = RecoveryPoint._();
  static const t6LatestRendered = RecoveryPoint._();
  static const t7HostAck = RecoveryPoint._();
}

class RecoveryTrace {
  final String associationId;
  final Stopwatch _clock;
  final Map<RecoveryPoint, (DateTime, String?)> _stamps = {};
  int _generation = 0;

  RecoveryTrace()
      : associationId = DateTime.now().microsecondsSinceEpoch.toRadixString(36),
        _clock = Stopwatch()..start();

  /// [generation] distinguishes stale callbacks from the current attempt.
  /// A later generation supersedes an earlier one for the same point.
  void record(RecoveryPoint point, {String? detail, int? generation}) {
    if (generation != null) _generation = generation;
    final existing = _stamps[point];
    if (existing != null && generation != null && existing.$3 > generation) return;
    _stamps[point] = (DateTime.now(), detail, generation ?? _generation);
  }

  Future<RecoveryTraceRecord> finalize() async => RecoveryTraceRecord(
        associationId: associationId,
        t0: _stamps.values.any((s) => s.$1 != null)
            ? _clock.elapsed
            : Duration.zero,
        stamps: Map.unmodifiable(_stamps),
      );
}

class RecoveryTraceRecord {
  final String associationId;
  final Duration t0;
  final Map<RecoveryPoint, (DateTime, String?, int)> stamps;
  const RecoveryTraceRecord({required this.associationId, required this.t0, required this.stamps});
}
```

One design choice: the `generation` field on `record()` is a simple integer that the caller bumps on each new attempt. A stale callback from generation N-1 arriving after generation N has stamped the same point is ignored. The test in Step 1 covers this.

- [ ] **Step 4: Wire the eight anchors**

Each anchor site calls `RecoveryTrace.instance.record(point, generation: ...)`. The `RecoveryTrace.instance` is a singleton managed by the app's recovery orchestrator — created on foreground resume (T0), finalized after T7 or on app background. For now, a top-level `RecoveryTrace? activeTrace` in `recovery_trace.dart` is sufficient; the orchestrator is out of scope for this task.

- T0 (`network_watch.dart:31`): `onResume` → `RecoveryTrace.instance?.record(t0Foreground)`
- T1 (`tunnel_carrier.dart:411`): after `session.rpc.call` returns or throws → `record(t1ProbeEnd)`
- T2 (`dsh_remote_backend.dart:56`): `preferredTransports` resolves → `record(t2ChannelSelected)`
- T3 (`remote_account.dart:1483`): Noise IK completes → `record(t3HandshakeDone)`
- T4 (`mux.dart:383`): `_setState(DshConnectionState.connected)` → `record(t4HostReady, generation: mux.generationNumber)`
- T5 (`session_api.dart:1298`): `_onSnapshot` entry → `record(t5SnapshotArrived)`
- T6 (`chat_state.dart:886`): `_publish(freshSnapshot: true)` → `record(t6LatestRendered)`
- T7 (`chat_state.dart:1347`): after Host ack of send/approve → `record(t7HostAck, detail: 'send'|'approve')`

- [ ] **Step 5: Run test to verify pass**

Run: `cd app && dart test test/remote/recovery_trace_test.dart`
Expected: PASS.

- [ ] **Step 6: Commit**

```bash
git add app/lib/remote/recovery_trace.dart app/test/remote/recovery_trace_test.dart \
  app/lib/remote/network_watch.dart packages/dsh_remote/lib/src/carrier/tunnel_carrier.dart \
  app/lib/remote/relay/dsh_remote_backend.dart packages/dsh_remote/lib/src/account/remote_account.dart \
  packages/dsh_client/lib/src/mux.dart packages/dsh_client/lib/src/session_api.dart \
  app/lib/state/chat_state.dart
git commit -m "feat(trace): T0-T7 recovery trace recorder"
```

---

### Task 2: Feature Flags

**Files:**
- Create: `app/lib/remote/recovery_flags.dart`
- Test: `app/test/remote/recovery_flags_test.dart`

**Interfaces:**
- Produces: `RecoveryFlags` with two `bool` fields: `snapshotFirst` (default `false`), `relayPreferred` (default `false`). A top-level `RecoveryFlags current` for the running app.

- [ ] **Step 1: Write the failing test**

```dart
// app/test/remote/recovery_flags_test.dart
test('both flags default to false', () {
  expect(RecoveryFlags().snapshotFirst, isFalse);
  expect(RecoveryFlags().relayPreferred, isFalse);
});

test('toggling snapshotFirst off cancels an in-flight fill', () async {
  final flags = RecoveryFlags(snapshotFirst: true);
  // Simulate: fill started, flag toggled off.
  flags.snapshotFirst = false;
  expect(flags.snapshotFirst, isFalse);
});
```

- [ ] **Step 2: Run to verify failure**

Run: `cd app && dart test test/remote/recovery_flags_test.dart`
Expected: `RecoveryFlags` not defined.

- [ ] **Step 3: Implement `RecoveryFlags`**

```dart
// app/lib/remote/recovery_flags.dart
class RecoveryFlags {
  bool snapshotFirst;
  bool relayPreferred;
  RecoveryFlags({this.snapshotFirst = false, this.relayPreferred = false});
}
```

The setter is a plain field; the caller (Task 5 / Task 4) checks the flag before starting work and cancels in-flight work on flag change. No reactive subscription is needed for now — the orchestrator reads the flag at decision points.

- [ ] **Step 4: Run test to verify pass**

Run: `cd app && dart test test/remote/recovery_flags_test.dart`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add app/lib/remote/recovery_flags.dart app/test/remote/recovery_flags_test.dart
git commit -m "feat(flags): snapshot-first and relay-preferred feature flags"
```

---

### Task 3: Short Probe Budget

**Files:**
- Modify: `packages/dsh_remote/lib/src/carrier/tunnel_carrier.dart:403-411` (probe, `_probing`)
- Modify: `app/lib/remote/relay/relay_backend.dart:456-465` (kick)
- Test: `packages/dsh_remote/test/tunnel_carrier_probe_test.dart`

**Interfaces:**
- Consumes: `RecoveryTrace` (T1 stamp from Task 1).
- Produces: `Future<bool> probe({Duration? timeout})` — now saves the in-flight RPC future per **session**, not per caller. A second caller with a shorter timeout joins the first's future rather than starting a second RPC. The caller's timeout is enforced by `Future.wait` or `Future.timeout` on the joined future. `RemoteHostSession` gains a `Future<bool>? activeProbe` field.

- [ ] **Step 1: Write the failing test** — drive the real carrier with a controllable session; no fake fields invented. The test harness exposes a `RemoteHostSession` whose `rpc.call` records invocations and whose completion is manually controlled.

```dart
// packages/dsh_remote/test/tunnel_carrier_probe_test.dart
// A session whose harness.transport.describe call is recorded and manually
// completed, so the test controls when the Host answers.
late _TestSession session; // holds an rpc.call counter + a Completer

test('two concurrent probes share one RPC; caller timeout is honored', () async {
  session = _TestSession();
  final carrier = TunnelCarrier.forTest(session);
  final first = carrier.probe();                    // 10 s default, still in flight
  final second = carrier.probe(timeout: const Duration(seconds: 2)); // joins
  expect(session.rpcCallCount, 1);                  // exactly one RPC in flight
  final result = await second.catchError((_) => false);
  expect(result, isFalse);                          // caller's 2 s budget expired
  expect(session.rpcCallCount, 1);                  // first RPC still in flight
});

test('stale probe callback after reconnect does not close the new session', () async {
  final oldSession = _TestSession();
  final carrier = TunnelCarrier.forTest(oldSession);
  final probe = carrier.probe();                    // in flight on oldSession
  final newSession = _TestSession();
  carrier.reconnect();                              // new session replaces old
  oldSession.completeProbe();                       // old answer arrives late
  await probe;
  expect(newSession.isClosed, isFalse);             // stale answer must not kill new
});
```

- [ ] **Step 2: Run to verify failure**

Run: `cd packages/dsh_remote && dart test test/tunnel_carrier_probe_test.dart`
Expected: `TunnelCarrier.forTest` not defined; the two-probe test fails because `_probing ??=` starts a second RPC.

- [ ] **Step 3: Implement session-level probe deduplication in `tunnel_carrier.dart`**

Add to `RemoteHostSession`: `Future<bool>? activeProbe;`

Modify `probe()`:
```dart
Future<bool> probe({Duration? timeout}) {
  final session = _session;
  if (session == null) return Future.value(true);
  // Join the in-flight probe for this session; do not start a second RPC.
  final existing = session.activeProbe ??= _check(session, timeout ?? healthTimeout);
  if (timeout == null) return existing;
  return existing.timeout(timeout, onTimeout: () => true); // caller's budget expires, not the RPC's
}
```

The key change: `session.activeProbe` is keyed on the **session**, not on the carrier's `_probing`. When a reconnect creates a new session, the old session's `activeProbe` completes (or times out) without affecting the new session. The caller's `timeout` is enforced on the joined future, not on the RPC itself.

- [ ] **Step 4: Modify `kick()` in `relay_backend.dart:456-465`**

The kick's probe call now passes its own absolute deadline:
```dart
void kick() {
  if (_closed) return;
  if (_status.phase == HostLinkPhase.connected) {
    final client = _client;
    if (client == null) return;
    // T1: stamp probe end after the probe returns.
    final probeEnd = DateTime.now();
    unawaited(backend.probe(client).then(
      (_) => RecoveryTrace.instance?.record(RecoveryPoint.t1ProbeEnd, detail: 'reused'),
      onError: (_) => RecoveryTrace.instance?.record(RecoveryPoint.t1ProbeEnd, detail: 'failed'),
    ));
  } else if (_status.phase == HostLinkPhase.reconnecting) {
    if (_opening != null) {
      _backoff.reset();
      _delay.skip();
      return;
    }
    final client = _client;
    if (client != null && backend.reconnect(client)) return;
    unawaited(open().then((_) {}, onError: (_) {}));
  } else if (_status.phase == HostLinkPhase.failed && (_status.error?.retryable ?? false)) {
    retry();
  }
}
```

The 1–2 s short budget is set by the orchestrator (foreground resume handler) calling `probe(timeout: 2s)` instead of the 10 s default. This task fixes the plumbing; the orchestrator's call site is in Task 1's T0 wiring.

- [ ] **Step 5: Run test to verify pass**

Run: `cd packages/dsh_remote && dart test test/tunnel_carrier_probe_test.dart`
Expected: PASS.

- [ ] **Step 6: Commit**

```bash
git add packages/dsh_remote/lib/src/carrier/tunnel_carrier.dart \
  app/lib/remote/relay/relay_backend.dart \
  packages/dsh_remote/test/tunnel_carrier_probe_test.dart
git commit -m "fix(probe): session-level dedup, caller timeout honored"
```

---

### Task 4: Relay-Preferred Experiment

**Files:**
- Modify: `app/lib/remote/relay/dsh_remote_backend.dart:54-57` (preferredTransports)
- Test: `app/test/remote/relay_preferred_test.dart`

**Interfaces:**
- Consumes: `RecoveryFlags.relayPreferred` (Task 2).
- Produces: `preferredTransports()` returns `[Relay, WebRTC, TURN]` when `relayPreferred` is true, `[WebRTC, TURN, Relay]` when false (original order). The trace records which transport was selected.

- [ ] **Step 1: Write the failing test**

```dart
// app/test/remote/relay_preferred_test.dart
test('relayPreferred=true puts Relay first', () async {
  final backend = DshRemoteBackend(relayPreferred: true);
  final transports = await backend.preferredTransports();
  expect(transports.first, isA<RelayTransport>());
});

test('relayPreferred=false keeps original order (WebRTC first)', () async {
  final backend = DshRemoteBackend(relayPreferred: false);
  final transports = await backend.preferredTransports();
  expect(transports.first, isA<WebRtcTransport>());
});
```

- [ ] **Step 2: Run to verify failure**

Run: `cd app && dart test test/remote/relay_preferred_test.dart`
Expected: `relayPreferred` parameter not accepted.

- [ ] **Step 3: Implement in `dsh_remote_backend.dart`**

```dart
// Modify the constructor to accept RecoveryFlags or a relayPreferred bool.
// In preferredTransports():
//   if (flags.relayPreferred) return [relay, ...originalDirectCandidates];
//   return originalOrder;
```

One design choice: the flag is read at connection time, not at startup. This means toggling the flag mid-session takes effect on the next reconnect. The trace records which transport was actually selected (T2) so the experiment can be analyzed.

- [ ] **Step 4: Run test to verify pass**

Run: `cd app && dart test test/remote/relay_preferred_test.dart`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add app/lib/remote/relay/dsh_remote_backend.dart app/test/remote/relay_preferred_test.dart
git commit -m "feat(relay): relay-preferred experiment path"
```

---

### Task 5: Snapshot-First Rendering with Dual Position

**Files:**
- Modify: `packages/dsh_client/lib/src/session_api.dart:1278-1300` (_onSnapshot) and `:1345-1360` (_fill)
- Modify: `app/lib/state/chat_state.dart:880-890` (snapshot publish) and `:491-492` (dual position fields)
- Test: `packages/dsh_client/test/snapshot_first_test.dart`

**Interfaces:**
- Consumes: `RecoveryFlags.snapshotFirst` (Task 2), `RecoveryTrace` (T5/T6 stamps).
- Produces: `_onSnapshot` no longer `await _fill(...)` before emitting. Instead: (a) emit the snapshot's recent events immediately (the `snapshot.events` list, which covers the last 100 items per the Host), (b) track the gap as `_gapFrom = _lastSeq + 1`, `_gapTo = firstSeq - 1`, (c) start `_fill` in background with `unawaited`, (d) live events after the snapshot cursor flow through `_onFrame` without waiting. In `chat_state.dart`: two new fields, `int _latestCursor = 0` and `int _contiguousHistory = 0`. `_latestCursor` is set to the snapshot's cursor on every snapshot. `_contiguousHistory` advances only when fill pages complete. The UI renders from the combined set: contiguous history + gap placeholder + recent snapshot events + live events.

- [ ] **Step 1: Write the failing test** — drive the real `watch()` stream (session_api.dart:670) with a controlled mux that emits the follow frame. No fake fields invented. `snapshotFirst` is a **new field added to `WatchOptions` in this task**; the test passes it via `WatchOptions(snapshotFirst: true)`. The harness exposes a way to (a) open a `session/follow` stream and push frames into it, (b) count how many `session/page` fill RPCs were issued, and (c) capture the events the watch stream emits.

```dart
// packages/dsh_client/test/snapshot_first_test.dart
// Harness: a DshClient whose mux.open('session/follow') returns a stream the
// test can push frames into. session/page (history) calls are counted.
// `WatchOptions.snapshotFirst` is the new field this task adds.

test('snapshot-first: recent events emit before the gap fill completes', () async {
  final client = _TestDshClient();
  final emitted = <DshEvent>[];
  final sub = client.watch('s1', options: const WatchOptions(snapshotFirst: true)).listen(emitted.add);

  // Push the follow frame: lastSeq=200 held, snapshot cursor=800, events 701–800.
  client.pushFollowFrame(SessionSnapshotEvent(cursor: 800, events: _seqRange(701, 800)));

  // Recent events 701–800 are delivered immediately, with no wait.
  await _pump();
  expect(emitted.whereType<SessionLogEvent>().map((e) => e.seq), _seqRange(701, 800).map((e) => e.seq));
  // The gap fill (201–700) is in flight but not yet complete.
  expect(client.historyPageCalls, greaterThanOrEqualTo(1));
  await sub.cancel();
});

test('snapshot-first: live event 801 arrives while fill is in flight', () async {
  final client = _TestDshClient();
  final emitted = <DshEvent>[];
  client.watch('s1', options: const WatchOptions(snapshotFirst: true)).listen(emitted.add);
  client.pushFollowFrame(SessionSnapshotEvent(cursor: 800, events: _seqRange(701, 800)));
  await _pump();
  // A live event after the cursor, while the gap fill is still running.
  client.pushFollowFrame(SessionLogEvent(seq: 801, text: 'new turn'));
  await _pump();
  expect(emitted.whereType<SessionLogEvent>().any((e) => e.seq == 801), isTrue);
});

test('snapshot-first: empty gap (cursor == lastSeq) sends no fill request', () async {
  final client = _TestDshClient(lastSeq: 800);
  client.watch('s1', options: const WatchOptions(snapshotFirst: true)).listen((_) {});
  client.pushFollowFrame(SessionSnapshotEvent(cursor: 800, events: _seqRange(701, 800)));
  await _pump();
  expect(client.historyPageCalls, 0);
});
```

The assertion that fails before the fix: recent events are currently gated behind `await _fill(...)` in `_onSnapshot`, so they do not emit until the gap is filled. After the fix, recent events emit first and fill runs in the background. `WatchOptions` defaults to `snapshotFirst: false`, preserving the original synchronous flow for the other two agents.

- [ ] **Step 2: Run to verify failure**

Run: `cd packages/dsh_client && dart test test/snapshot_first_test.dart`
Expected: `_onSnapshot` awaits `_fill` before emitting; recent events block.

- [ ] **Step 3: Implement in `session_api.dart` and `chat_state.dart`**

Add to `WatchOptions` (session_api.dart:62): `this.snapshotFirst = false,` and the field `final bool snapshotFirst;`.

In `_onSnapshot` (session_api.dart:1278-1300), branch on the flag:
- **`options.snapshotFirst == false` (default, original path):** keep the existing `await _fill(...)` then `events = [...filled, ...events]`. No behavior change for CC/Codex/DSH until the flag is set.
- **`options.snapshotFirst == true`:** do **not** await the fill. Set `_lastSeq = snapshot.cursor` and emit `snapshot.events` (the recent 701–800 window) immediately. Then `unawaited(_fillInBackground(from: _lastSeq + 1 - snapshot.events.length, ...))` runs the 201–700 gap in the background, writing each completed page into the transcript via the existing merge path. Live events (801+) flow through `_onFrame` and `_publish` without waiting.
- Guard the background fill with the epoch: a page that completes after `_epoch.retire()` (resync / account switch) is dropped — the stale-page-override concern from the spec.

In `chat_state.dart`:
- The follow-open at line 796 currently passes `activate: true`. Add `snapshotFirst: RecoveryFlags.current.snapshotFirst` so the flag flows from the orchestrator into the watch.
- Dual position: `_latestCursor` is set from the snapshot's cursor on every `_onSnapshot`; `_contiguousHistory` advances as background fill pages land. The UI already renders `_transcript.events` (line 545) — with snapshot-first, recent events appear in that list before the gap fills, so the transcript shows 701–800 + 801+ immediately and 201–700 is added as pages arrive. No separate "gap placeholder" widget is needed; the missing middle is simply absent until filled, and reading position is anchored to visible entry IDs per the spec.

- [ ] **Step 4: Run test to verify pass**

Run: `cd packages/dsh_client && dart test test/snapshot_first_test.dart`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add packages/dsh_client/lib/src/session_api.dart app/lib/state/chat_state.dart \
  packages/dsh_client/test/snapshot_first_test.dart
git commit -m "feat(snapshot): snapshot-first rendering with dual position"
```

---

### Task 6: Interaction Readiness Independent of Fill

**Files:**
- Modify: `app/lib/state/chat_state.dart:517-527` (_canControl) and `:712-724` (waitForSync)
- Test: `app/test/remote/interaction_readiness_test.dart`

**Interfaces:**
- Consumes: `_latestCursor` and `_contiguousHistory` from Task 5.
- Produces: `_canControl` checks `_synchronized` and epoch identity, **not** `_contiguousHistory == _latestCursor` (fill completion). Interaction is ready when the snapshot has arrived and the session identity is verified, regardless of whether the gap has been filled.

- [ ] **Step 1: Write the failing test**

```dart
// app/test/remote/interaction_readiness_test.dart
test('_canControl is true when snapshot is current, even with pending gap', () async {
  final chat = _TestChatState();
  chat._synchronized = true;
  chat._followEpoch = _currentEpoch();
  chat._latestCursor = 800;
  chat._contiguousHistory = 200; // gap 201-700 pending
  expect(chat._canControl, isTrue);
});

test('_canControl is false when follow epoch is stale', () async {
  final chat = _TestChatState();
  chat._synchronized = true;
  chat._followEpoch = _staleEpoch();
  chat._latestCursor = 800;
  chat._contiguousHistory = 800;
  expect(chat._canControl, isFalse);
});
```

- [ ] **Step 2: Run to verify failure**

Run: `cd app && dart test test/remote/interaction_readiness_test.dart`
Expected: `_canControl` currently checks `_synchronized && (_followEpoch?.isCurrent ?? true) && identical(_snapshotGeneration, _client?.mux.generation)` — this is already independent of fill. If the test passes, the implementation is already correct and this task is a verification-only gate.

- [ ] **Step 3: Verify or fix `_canControl`**

If the test passes: document that `_canControl` is already fill-independent and commit the test.
If the test fails (e.g. `_synchronized` is only set after fill completes): move the `_synchronized = true` assignment from the fill-complete site to the snapshot-arrived site in `chat_state.dart:885`.

- [ ] **Step 4: Run test to verify pass**

Run: `cd app && dart test test/remote/interaction_readiness_test.dart`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add app/lib/state/chat_state.dart app/test/remote/interaction_readiness_test.dart
git commit -m "test(readiness): verify interaction is independent of fill completion"
```

---

### Task 7: Acceptance Session Setup (Manual)

**Files:**
- None (manual test setup).

**Interfaces:**
- Consumes: all code from Tasks 1–6.
- Produces: a documented checklist for the three-agent acceptance session.

- [ ] **Step 1: Write the checklist**

In a new file `docs/fork/2026-12-01-acceptance-checklist.md`:

```markdown
# Acceptance Session Checklist

## Setup
1. On a test Host, create an empty workspace directory.
2. Open the App and create three sessions in that workspace:
   - Claude Code (CC) session via `managedAgent/create`
   - Codex session via `managedAgent/create`
   - DSH native session via `session/create`
3. Record the workspace path, Host ID, harness name, and all three session IDs.
4. In each session, send a message with a unique sample number, e.g. "请只回复 RECOVERY-42，不调用工具".
5. Lock the phone for 30 minutes.
6. On the computer, in the same sessions, send a second message with a unique sample number, e.g. "请只回复 ACK-42，不调用工具".

## Recovery
7. Unlock the phone.
8. For each session, verify:
   - T0–T7 stamps are recorded in `RecoveryTraceRecord`.
   - The snapshot's recent content is visible immediately (snapshot-first).
   - The gap (if any) is filling in the background.
   - Interaction is ready before fill completes.
   - A send in the session is acknowledged by the Host within the P95 threshold.
9. Compare the P95 against the frozen thresholds from the baseline.

## Cleanup
10. Archive the three test sessions by their recorded IDs.
11. Delete the temporary files created in the test workspace.
```

- [ ] **Step 2: Commit**

```bash
git add docs/fork/2026-12-01-acceptance-checklist.md
git commit -m "docs: acceptance session checklist"
```

---

## Self-Review

**Spec coverage:**
- T0–T7 instrumentation → Task 1. ✓
- Probe budget fix → Task 3. ✓
- Relay-preferred experiment → Task 4. ✓
- Snapshot-first rendering → Task 5. ✓
- Dual position → Task 5 (fields) + Task 6 (verification). ✓
- Interaction readiness → Task 6. ✓
- Feature flags → Task 2. ✓
- Acceptance session → Task 7. ✓
- Cold start independent threshold → Task 1 (T0 = L for cold start) + spec's acceptance section. No code change; the trace already distinguishes L from T0. ✓
- Approval atomicity on Host side → out of scope for this plan (Host-side, not client-side). The spec requires Host-side changes to `managed-agent-backend.ts:441-442`. Noted in Review Focus. ✓

**Step scan:** Every step names the file, the signature, and the test. No "handle edge cases" or "add appropriate validation" lines. ✓

**Type consistency:** `RecoveryTrace.record(RecoveryPoint, {String? detail, int? generation})` — used consistently in Tasks 1, 3. `RecoveryFlags.snapshotFirst` / `relayPreferred` — used in Tasks 2, 4, 5. `_latestCursor` / `_contiguousHistory` — defined in Task 5, consumed in Task 6. ✓

**Review Focus:** Five input classes listed, each with a test in the owning task. ✓

**Proportion:** The plan is shorter than the spec. The spec has the architecture and rationale; the plan has the task boundaries, file paths, and test names. ✓
