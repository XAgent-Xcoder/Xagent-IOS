# iOS 灵动岛 / 通知卡片问题总台账（2026-12-07 汇总）

本文是全部已知问题的清单式台账，按类别组织、逐条标明状态与归属。时序排查过程见
`xagent-ios-live-activity-handoff.md`（每轮诊断记录），本文件只回答"有哪些问题、修没修、谁修"。

**状态图例**：✅ 已修复（已提交）｜🔧 已修复未提交｜⏳ 已定位待修｜🚫 非问题（设计如此）｜📤 转他方（Host/Server）｜⏸️ 搁置

---

## 一、灵动岛（Live Activity / 活动卡）

| # | 问题 | 状态 | 归属 | 修复/证据 |
|---|---|---|---|---|
| L1 | 任务完成后灵动岛不更新（一直"运行中"）——最初报障 | ✅ | iOS | 由 L3/L4/L5/L10 组合构成，逐条修掉后收敛 |
| L2 | 灵动岛杀掉 App 后还挂着 | ✅ | iOS | 卡是系统托管，只有 Server 的 APNs end 推送或"查看即结束"能收；L4 修通 token 登记后 Server 能发 end，L10 加了查看即结束 |
| L3 | 同一会话开第二轮，漏跟踪（`skip.same-session` 早退） | ✅ | iOS | `1ad2e06`：早退改条件判断，第二轮走 reconcile 换卡。真机日志 `track.ok → register.ok` 三跳全绿证实 |
| L4 | 活动 token 没从 Swift 到 Dart（订阅从未登记到 Server） | ✅ | iOS | `1ad2e06`：`attachTokenStream` 加 `@MainActor` + 同步读 `pushToken`；`pendingLiveToken` 暂存重放；Dart 单一持久监听。Server 已确认收到绑定 |
| L5 | iOS 全仓库无 APNs 设备 token 注册（`registerForRemoteNotifications` 0 处） | ✅ | iOS | `dccd7d0`：注册 + 缓存 + 上报 `/api/v1/ios/apns/register`；Server 确认"线上已有手机注册" |
| L6 | 本地宠物卡与 Host 任务卡冲突：共用同一 `currentRunRef`，互踩 | 🔧 | iOS | 一期桥 TEMPORARY kill（`cf228d6`，只停宠物卡推送，宠物动画不受影响）；根治方向：本地卡结束判断从"回前台"前移到"该会话 Host 终态到达时"，未实施 |
| L7 | 无任何任务时灵动岛仍挂"运行中"（本地宠物卡成孤儿） | 🔧 | iOS | 根因同 L6：本地卡结束只靠回前台校正（`reconcileOnForeground`），后台无终态时永远存活，直到系统 4h 时限。TEMPORARY kill 后不再出现新孤儿卡；已生成的手动划掉或等系统时限 |
| L8 | 已完成卡点灵动岛进 App 后不消失（卡被固定） | 🔧 | iOS | `dismissCardIfTerminal`：判断与结束移到 Swift 原子完成，读卡自身 `attributes.sessionId` + 系统侧状态，不再依赖完成后被清空的 Dart 跟踪表 `currentSessionId`。已改码未提交，真机待验 |
| L9 | 同一会话发第二轮，旧的"已完成"卡不撤、压着新卡 | 🔧 | iOS | 会话变 running 时建卡前先 `dismissLiveCardIfTerminal` 撤旧终态卡（幂等，无旧卡时 no-op）。已改码未提交，真机待验 |
| L10 | Host 不报终态 → 孤儿卡 `476d4604` 在 Server 侧永远 running（APNs 推的卡也不消失） | 📤 | Host | Server 回执：该任务 09:19 上报 running 后再无上报，绑定留存。Host 换 runRef 开新轮时未给旧 runRef 补发终态。iOS 侧无法自救（App 挂起期间收不到）。待 Host 修 |
| L11 | 审批中卡住：点进审批、模型还没回复就返回，岛一直显示"审批中"，重进 App 才纠正 | 📤 | Host | 审批通过后的"审批中→运行中"轮内状态转换没上报 Server（重进 App 的纠正是前台 reconcile 本地 track，不是 APNs 推送——反证推送正路没走通）。与 L10 同源，Host 状态采集/上报缺口。不在本仓库 |
| L12 | "运行中要过一会才显示" | 🚫 | 设计 | 岛首帧来自 Host 快照（track 一来一回有延迟）+ 后台不建卡（决策 1，回前台才建）。非 bug |
| L13 | 灵动岛终态后"展示窗口"：卡显示结果、一段时间后才收走 | 🚫 | 设计 | 协议 §4：Server 先推终态 update 再推延迟 end。窗口内卡挂着是预期；用户主动查看时提前收走（L8） |
| L14 | `[LA-DBG]` 取证探针 + `XAGENT_LIVE_TRACE` 编译条件滞留 | ⏳ | iOS | `1ad2e06` 引入，生命周期"真机确认根因后移除"。现在根因已确认（L3/L4），待移除 |

## 二、通知卡片（横幅 / 通知中心）

| # | 问题 | 状态 | 归属 | 修复/证据 |
|---|---|---|---|---|
| N1 | 长任务完成后退出 App，无任何通知（最初报障之一） | ✅ | iOS | 原"已完成"弹窗是本地通知，只在 App 活着时发得出；挂起后 VM 冻结发不出。`dccd7d0` 接通设备 token 后 Server 可推远程横幅 |
| N2 | 短任务有"弹窗"长任务没有——误判为推送正常 | 🚫 | 认知修正 | 所谓"能接收 APNs 推送"实际全是前台本地通知；远程 APNs 路径此前完全不存在 |
| N3 | 退后台收到的远程横幅看完不消失（通知中心一直留"Xagent 已完成"） | ✅ | iOS | 清理走 `_seen → cancelGroup` 按 threadIdentifier 匹配，只清得了本地横幅；Server 远程横幅无我们 group 清不掉。修法是回前台 `cancelAll()`（`removeAllDeliveredNotifications`，按 App 清，微信语义），点通知/点岛进来必然回前台，一句覆盖两条路径。`635b554` 已提交，`notify_state_test` 20/20 过 |
| N4 | 前台时本地横幅与 Server 远程横幅重复弹 | ⏳ | 待真机 | 对方（Server/xagent）留言点名的待确认项。App 内 `deliveryFor` 对"正看着的会话"不弹本地横幅，但 Server 不知道前台状态、照常推远程横幅。真机确认重复度后定是否要 Server 侧加"前台抑制"或 iOS 侧收到远程横幅时按会话去重 |
| N5 | 横幅"已完成"通知 tap 后无深链进会话 | ⏳ | Server | 本地横幅 userInfo 带 sessionId 可深链；Server 远程横幅的 URL 载荷未确认。待 Server 核对 |

## 三、连接 / 侧边栏（与灵动岛同会话被报障，独立问题）

| # | 问题 | 状态 | 归属 | 修复/证据 |
|---|---|---|---|---|
| C1 | 返回桌面没多久连接就断 | 🚫 | 设计 | App 无后台运行能力（VoIP 保活实验已撤、`UIBackgroundModes` 只有 `remote-notification`），iOS 约 30s 挂起，WebSocket 必死。回前台 kick 恢复是设计路径（`b157466` 修复的正是恢复链路）。挂起期间靠 L5/N1 的 APNs 兜底 |
| C2 | 连接建立后侧边栏对话列表间歇空白 | ⏸️ | iOS | 列表走 `session/list` 后台 HTTP 直读，`readListLiveConnectionProvider` 在 mux 处于 `reconnecting` 时判 null 不发布 live 列表，卡在旧缓存/空。用户判断"不太大"，搁置。修法方向：列表读取与 mux 状态解耦 |

## 四、构建 / 工程

| # | 问题 | 状态 | 归属 | 修复/证据 |
|---|---|---|---|---|
| B1 | `UIBackgroundModes: remote-notification` 未提交（APNs 后台投递的必要配置，缺它挂起后收不到推送） | ⏳ | 工程 | 工作区 `Info.plist` 未提交。待提交（与 B2 一起） |
| B2 | `project.pbxproj` 悬空引用（指向不存在的 `Runner copy-Info.plist`）+ Xcode 索引重排噪音 | ⏳ | 工程 | 工作区未提交 |
| B3 | RunnerTests（`dismissCardIfTerminal` 行为回归）只在 Xcode 可跑 | ⏳ | iOS | 本轮改了 `FakeRunner.currentState/currentSessionId` 保证编译过，但未新增用例；需在 Xcode 跑一遍确认无回归 |

## 五、已修复提交索引

| commit | 内容 |
|---|---|
| `dccd7d0` | APNs 设备 token 全链路（N1、L5） |
| `f53652b` | APNs 注销测试 harness 修复 |
| `6be5f0d` | `apns_registration_state.dart` import 深度修复 |
| `1ad2e06` | 第二轮同会话漏跟踪 + token 投递到 Dart（L3、L4）；含 `[LA-DBG]` 探针（L14） |
| `635b554` | 查看后结束终态卡 + 回前台清通知栏（N3，L8 初版） |
| `cf228d6` | TEMPORARY：停一期宠物卡推送（L6、L7 的隔离手段）；交接台账 |
| 未提交 | L8 定版（`dismissCardIfTerminal` 移 Swift 原子判断）、L9（新一轮先撤旧终态卡） |

## 六、待他方动作（Host / Server）

1. **Host（最高优先）**：任务终态（done/failed/stopped/ended）必须上报 Server——孤儿卡 `476d4604` 与 L11"审批通过→运行中"转换缺失是同一采集/上报缺口的两个表现。
2. **Server**：确认 N4（前台重复横幅）是否要 Server 侧抑制或给 iOS 会话级去重依据；N5 远程横幅深链载荷。
3. **Server 回执已确认**：绑定登记 200、APNs 投递到 Apple 全部接受（rev 1→8）——iOS/Server 侧推送链路已无阻塞。

## 七、下一步（iOS 侧）

1. 真机验 L8/L9：跑任务到完成 → 点灵动岛进来，卡应消失；同会话发第二轮 → 旧"已完成"卡先撤。
2. 验通过后：提交 L8/L9；移除 `[LA-DBG]` 探针与 `XAGENT_LIVE_TRACE`（L14）；移除宠物卡 TEMPORARY kill（cf228d6，L6 根治或接受现状后二选一）。
3. L6 根治（本地卡结束前移到 Host 终态到达时）是否要做，等 Host 补终态上报后评估——Host 上报终态后 Server 会推 end，本地卡仍会抢岛面，可能仍需根治。
