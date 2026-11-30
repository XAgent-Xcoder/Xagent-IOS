# iOS Live Activity（灵动岛）适配设计

2026-11-24，基于当前 `app/` Flutter 工程与 `app/ios/` 原生工程。本设计是
`docs/fork/2026-11-23-ios-移动端连接与同步增强-design.md` 第五节（APNs 通知
系统）的一个终端：灵动岛 / 锁屏活动卡片。第五节的 Notification Gateway 与
APNs 凭据签发在 Xagent 仓库，尚未建设；本设计的第一阶段不依赖它。

## 背景

AgentPort 的宠物状态（thinking / working / juggling / sweeping /
notification / attention / error）已由 Dart 侧 `LiveActivity` 模型与
`livePushProvider` 计算好，经 `dsh/notify` 方法通道下发。iOS 原生侧
`DshGoChannels.swift` 的 `live` 桩直接返回 `nil`（注释：「Live Activity 超出
"少量 Swift"」），`liveStatus` 固定返回 `supported: false`。灵动岛与锁屏
因此看不到任何实时状态。

## 意图与为什么

用户发起任务后切到主屏 / 锁屏，仍能看到这一轮任务的状态：运行中、
待审批、待回答、完成、出错。第一阶段先实现**本地驱动**的活动卡片：
App 存活期间，Dart 侧状态变化直接经方法通道更新卡片，不经过任何网络。
第二阶段（依赖 Xagent 仓库的网关）再接 APNs `liveactivity` 推送，让卡片
在 App 挂起后也能被更新。

## 目标

- App 在前台、宠物进入 running / waiting 状态时，灵动岛显示对应
  chip（「思考」「运行中」「待确认」「待回答」等）与计时。
- 宠物进入 done / failed 状态时，灵动岛显示「完成」「出错」。
- 锁屏 Live Activity 以横向布局展示同一状态。
- 宠物回到 idle（Dart 侧推送 `activity == null`）后，活动结束，
  灵动岛消失。
- 点灵动岛 / 锁屏卡片，打开 App 并直达对应会话；待审批时定位待
  处理事项。冷启动与已有进程两种情况都要走通。
- 活动绑定到明确的一轮任务（主机 + 会话 + 本轮），宠物焦点切换或
  一次空值推送不足以结束活动。

## 非目标

- 不改 Dart 侧 `LiveActivity` 模型、`livePushProvider`、`liveActivityOf`
  的状态语义与文案。允许两处最小桥接改动（评审拍板）：①`toMap()` 携带
  `waiting` 的结构化子态（审批还是问答，复用 `liveActivityOf` 已有的
  `question` 判断，不解析 chip 文案）；②done/failed 的 `sinceMs` 不再置
  null，保留轮次标识，供原生区分同会话的迟到事件。
- 第一阶段不做 APNs 推送链路（token 上报、content-state 接收、
  stale-date）——但 ContentState 从第一天就按最小字段设计，避免
  第二阶段返工。
- 不做 Live2D 动效（活动卡片只支持静态图）。
- 不做通知动作按钮（approve / reject 走普通通知，不在 ActivityKit）。
- 不改 `dsh/notify` 通道名与方法名；沿用现有 `live` / `liveStatus` /
  `openLiveSettings`。
- 不做「手机从未打开、电脑上新开任务，岛自动出现」的 push-to-start
  流程；首版只跟踪手机前台发起或正在查看的任务。

## 决策记录（与评审确认过的）

1. **创建条件**：业务条件是收到 `enabled == true` 且 `activity != null`
   的 `LivePush`；系统条件是 App 在前台。第一次有效状态到达时若 App
   已在后台，不创建，等回前台后重新读取当前状态再决定。对**已创建**的
   活动，只要 App 获得执行时间并收到新状态，就本地 `update()`；
   Flutter engine 在内存中不保证 Dart 在执行。
2. **时限**：Apple 现行限制是常规 Live Activity 从活动**开始**算起最多
   活跃 8 小时，期间用户或 App 可提前结束；结束后最终内容在**锁屏**
   额外保留最多 4 小时。「岛保证保留 4 小时」不写入产品承诺或验收
   标准，只作为系统兜底描述。
3. **APNs 更新不走 AppDelegate**：网关发 `apns-push-type: liveactivity`
   后，由系统经 ActivityKit 更新活动。iOS 端职责是创建时传
   `pushType: .token`、监听活动的 `pushTokenUpdates`、上报轮换后的
   token、回前台后校正状态。这同时覆盖「App 进程仍在但到 Host 连接已
   断」的场景。此条属于第二阶段，但架构上现在就要预留。
4. **任务绑定**：活动绑定到一轮任务，不是全局宠物状态。一期纯本地活动由
   Manager 为每轮生成本地 runRef（UUID）作为活动标识，Widget 从
   `context.attributes` 读取它；二阶段远程订阅以 Host 返回的 runRef 为准
   （见 Xagent 仓库 `docs/design/ios-live-activity-protocol.md`）。宠物切换
   焦点、一次空值，都不结束活动。用户关闭实时活动、Host 确认任务结束，
   分别按对应策略收尾。**不能用 `host|sessionId|sinceMs` 做活动标识**：
   Dart 侧 `liveActivityOf` 在 done/failed 时把 since 置 null
   （`live_activity.dart:153`），同一轮从运行转完成，键会从时间戳变成 0，
   触发「结束旧卡、创建新卡」——这恰好常发生在后台，而后台不允许走普通
   创建流程。轮次身份的判定规则（含 A 轮迟到事件不覆盖 B 轮的回归用例）
   见实施计划 Task 1 / Task 2。
5. **ContentState 对齐服务端四字段**：`runRef` / `state` / `revision` /
   `occurredAt`，与 Xagent 仓库协议草案 §4 完全一致；`state` 用线上 7 态
   枚举（`running` / `waiting_approval` / `waiting_input` / `done` /
   `failed` / `stopped` / `ended`）。会话标题、命令、路径、问题和回答不进
   ContentState，Widget 按 `state` 本地生成文案。「待审批」和「待回答」
   靠 `state` 区分，不靠解析 chip 文案。一期暂缓计时器：`occurredAt` 是
   「这次状态变化的时间」，不是任务开始时间，不能当计时起点；持续计时
   需要服务端加稳定的 `startedAt` 字段，属跨仓库改动，不在一期。
   乱序保护由 `revision` 单调递增承担（`revision <= 已保存` 丢弃），不是
   自定义 version 字段。`revision` 每轮从 1 递增。
6. **注册 `xagent://` scheme**（独立审阅发现，已确认）：iOS 上此前从未
   注册 `CFBundleURLTypes`，Dart 侧写好的链接处理器（托管会话链接、
   论坛登录、分享码）在 iOS 从未生效。本次注册 `xagent` scheme 一并
   激活这些处理器，属预期行为而非事故；无匹配 handler 的链接会弹
   「无法打开这个链接」toast，不影响本设计。`Info.plist` 已加
   `CFBundleURLTypes`。
7. **回前台校正不是「重推」**：`fireImmediately: true` 只在监听注册时
   触发一次，App 回前台不会重新注册监听（`live_activity_state.dart:49-54`）。
   「回前台 Dart 重推」不是现成机制，需要显式实现：App 回到前台时，Manager
   重新读取当前状态，与岛上状态比对校正。一期在 Manager 的前台监听里做
   这个校正（本地状态在内存里，不需要 Dart 重推）；二期靠 Host 真实状态
   校正（协议 §4「App 回前台以 Host 真实状态校正」）。
8. **Widget API**：Live Activity 的入口是 `ActivityConfiguration(for:
   content: dynamicIsland:)`——`content` 构建锁屏视图，`dynamicIsland`
   构建岛的紧凑/最小/展开布局；不是 `StaticConfiguration` +
   `ActivityWidget`。widgetURL 由 Widget 从 `context.attributes` 读取稳定
   导航信息后设置 `.widgetURL(...)`，不是「系统用创建时的 widgetURL」。

## 现状接口（Dart 侧，两处最小桥接改动）

`app/lib/notify/live_activity.dart` 的 `LiveActivity.toMap()` 产出：

```
{
  "kind": "running" | "waiting" | "done" | "failed",
  "title": String,        // 对话标题（脱敏）
  "text": String,         // 描述行
  "chip": String,         // 灵动岛小字
  "publicText": String,   // 锁屏隐私文案
  "mood": String,         // PetStateName.name
  "sinceMs": Int?,        // 本轮任务开始时间（毫秒）
  "eventId": String?,     // 审批 / 问答事件 ID（waiting 时）
  // target 存在时：
  "host": String,         // HostRef.encode()
  "sessionId": String
}
```

推送时机由 `liveActivityBridgeProvider` 控制：`livePushProvider` 值变化
时调用 `notifyChannelProvider.live(push)`，`fireImmediately: true`，
App 回前台时会自动重推当前状态——这就是回前台校正的现成机制。

注意：Dart 侧 `done` / `failed` 只在 `!pet.foreground` 时产出，前台时
不显示「完成」「出错」。

## 架构

```
Flutter (Dart)
  liveActivityProvider → LiveActivity?   // 全局宠物状态，含 kind/mood/sinceMs
  livePushProvider     → LivePush(enabled, packId, activity)
        │
        │  MethodChannel("dsh/notify").invokeMethod("live", push.toMap())
        ▼
iOS 原生
  DshGoChannels.wireNotify()  case "live"
        │
        │  解析 push → 拆出 Attributes(runRef, widgetURL) 与 ContentState
        │  轮次身份判定（决策 4，含迟到事件不覆盖新一轮）
        ▼
  LiveActivityManager（Runner only）
    · activity == nil            → 暂存"无宠物状态"，不立即结束（见决策 4）
    · enabled == false           → 结束当前活动（.immediate）
    · 有活动且 runRef 相同         → activity.update(state)
    · 有活动且 runRef 不同         → 结束旧的，再创建新的
    · 无活动且 App 在前台          → Activity.request(...)
    · 无活动且 App 在后台          → 不创建，等回前台显式校正再创建
        │
        ▼
  Widget Extension（LiveActivityWidget，iOS 16.1+）
    · ActivityConfiguration(for:content:dynamicIsland:)
    · Dynamic Island 紧凑 / 最小 / 展开 + 锁屏横向布局
    · 点卡片 → widgetURL → 系统唤起 App → SceneDelegate → dsh/links
```

## 轮次身份与 widgetURL

**轮次标识（runRef）**：一期纯本地活动由 Manager 为每轮生成 UUID，作为
活动的稳定身份，放进 `ActivityAttributes`（不可变，创建时定死）。Dart 侧
`PetRun` 没有现成的轮次 ID，一期用本地 UUID；二期远程订阅以 Host 返回的
`runRef` 为准（协议 §2），本地活动如何衔接到远程 runRef 见实施计划 Task 1。

**为什么不用 `host|sessionId|sinceMs`**：Dart 侧 `liveActivityOf` 在
done/failed 时把 since 置 null（`live_activity.dart:153`），同一轮从运行
转完成，键会从时间戳变成 `0`，触发「结束旧卡、创建新卡」——这恰好常发生
在后台，而后台不允许走普通创建流程。所以 runRef 必须在 running 时生成并
持有到本轮结束，done/failed 沿用同一个 runRef 更新原卡，不换新。

**A 轮迟到事件不覆盖 B 轮**：同一会话 B 轮开始（新 runRef）时，A 轮的
迟到完成事件若以旧 runRef 抵达，Manager 比对 runRef 发现不是当前活动，
丢弃，不更新也不结束 B 轮卡片。实施计划 Task 1 / Task 2 有对应回归用例。

**widgetURL**：`xagent://notify/open?host=<encoded>&sessionId=<id>`。
`host`、`sessionId` 是稳定导航信息，放进 `ActivityAttributes`（不进
ContentState、不随 APNs 载荷出设备，决策 5 的「不进推送」约束只限推送
载荷）。Widget 从 `context.attributes` 读取后设置 `.widgetURL(...)`。
App 被唤起后走现有链路：SceneDelegate `openURLContexts` →
`DshGoChannels.pushLink` → `dsh/links` → Dart `LinkRouter`。Dart 侧新增
`notify/open` 链接处理器，按 host + sessionId 打开会话、定位待处理事项。
冷启动启动 URL 在 Flutter 就绪前的暂存与一次性交付见实施计划 Task 4。

## ActivityAttributes 与 ContentState

`LiveActivityAttributes.swift`（新建，加入 Runner 与 LiveActivityWidget
两个 target 的 Compile Sources）：

```swift
import ActivityKit
import WidgetKit

struct LiveActivityAttributes: ActivityAttributes {
    /// 一轮任务的稳定标识（一期本地 UUID，二期 Host runRef），创建后不可变。
    let runRef: String
    /// 稳定导航信息，Widget 据此设置 widgetURL；不进 ContentState。
    let host: String
    let sessionId: String

    struct ContentState: Codable, Hashable {
        /// 线上 7 态：running / waiting_approval / waiting_input / done /
        /// failed / stopped / ended（协议 §1）
        var state: String
        /// 每轮从 1 递增；revision ≤ 已保存则丢弃（乱序保护，协议 §3.2）
        var revision: Int
        /// 这次状态变化的时间（Unix 毫秒），不是任务开始时间；
        /// 一期不用于计时
        var occurredAt: Int
    }
}
```

**四字段原则**（决策 5，对齐 Xagent 仓库协议草案 §4）：ContentState 只含
`runRef`（在 attributes）、`state` / `revision` / `occurredAt`。会话标题、
命令、路径、问题和回答不进 ContentState。Widget 按 `state` 本地生成文案，
「待审批」与「待回答」靠 `waiting_approval` / `waiting_input` 区分，不解析
chip。一期暂缓计时器（决策 5）：`occurredAt` 是状态变化时间，不是开始时间，
持续计时需服务端加稳定 `startedAt`，跨仓库，不在一期。

`state` 的取值与 Dart `kind` 的映射由 Manager 负责：Dart `running` →
`running`；`waiting` → `waiting_approval` 或 `waiting_input`（按 Dart 侧
已有的 `question` 布尔区分，`live_activity.dart:172-177`，不做 chip 解析，
桥接字段不够时允许最小 Dart 改动，见实施计划 Task 2）；`done` → `done`；
`failed` → `failed`。`stopped` / `ended` 一期不产生（本地 Dart 侧没有
对应区分），二期由 Host 上报。

一期纯本地：`revision` 由 Manager 每轮从 1 递增；二期远程订阅由 Host 维护
（协议 §3.2），本地活动衔接到远程 runRef 见实施计划 Task 1。

## LiveActivityManager（Runner 侧）

新建 `LiveActivityManager.swift`（Runner only），持有
`Activity<LiveActivityAttributes>?`、当前 runRef、前台状态、当前 revision。

### 接收 `live`

```swift
case "live":
    self.applyLivePush(call.arguments as? [String: Any])
    result(nil)
```

### applyLivePush

```swift
func applyLivePush(_ push: [String: Any]?) {
    guard #available(iOS 16.1, *) else { return }
    guard let push else { return }                       // 无 native 载荷，忽略
    guard push["enabled"] as? Bool == true else {
        endCurrent(.immediate); return                   // 用户关掉开关
    }
    guard let a = push["activity"] as? [String: Any] else {
        noPetState = true; return                        // 暂时没有宠物状态，
        // 不立即结束（决策 4）；由前台校正或新一轮 running 决定
    }
    noPetState = false
    let runRef = currentRunRef ?? makeLocalRunRef(a)     // 沿用本 runRef，不随 since 变
    let state  = makeContentState(a)                     // state/revision/occurredAt
    if let activity = current, activity.attributes.runRef == runRef {
        activity.update(state)                           // 同一轮：更新
    } else {
        guard isAppForeground else { return }           // 决策 1：后台不创建，
        endCurrent(.immediate)                           // 换轮：结束旧的
        current = Activity.request(
            LiveActivityAttributes(runRef: runRef, host: host(a), sessionId: sid(a)),
            content: state,
            pushType: .token                             // 决策 3：为第二阶段预留
        )
    }
}
```

### 前台判定与回前台校正

监听 `UIApplication.didBecomeActiveNotification` /
`willResignActiveNotification` 维护 `isAppForeground`。Scene 模式下
以 `scenePhase == .active` 为准（SceneDelegate 转发），避免多 scene
语义下 UIApplication 状态的歧义。

**回前台显式校正**（决策 7）：`fireImmediately` 不在回前台时重触发，
所以 Manager 自己在校正时机重新读取内存里的当前宠物状态，与岛上状态
比对——若 `noPetState` 且岛仍在，结束活动；若岛缺失但状态仍在，创建。
一期本地状态在内存里，不需要 Dart 重推；二期靠 Host 真实状态校正。

### pushTokenUpdates（第二阶段钩子，第一阶段只接住）

```swift
activity.pushTokenUpdates // AsyncStream<String>
    .sink { token in /* 上报网关；第一阶段网关未建，仅 debugPrint */ }
```

token 上报通道预留为 `dsh/notify` 的新方法（如 `liveToken`），Dart 侧
转发给网关；网关协议在 Xagent 仓库定，本仓库只预留桥接点。

### 结束策略（区分三种「没有状态」）

| 条件 | 原生行为 | 说明 |
|---|---|---|
| `enabled == false`（用户关开关） | `end(.immediate)` | 明确关闭 |
| `activity == nil` 且本轮已被 Host 确认结束（二期 done/failed/stopped/ended） | `end(.immediate)` | 明确的终态 |
| `activity == nil` 但只是「暂时没有宠物状态」（前台切换、宠物 idle 瞬间） | 不立即结束，由回前台校正或下一轮 running 决定 | 决策 4：一次空值不足以结束活动 |
| 新一轮任务（runRef 变化） | 结束旧的，创建新的 | 同一轮 done/failed 沿用旧 runRef 更新，不触发此条 |

一期本地：Dart 侧 `done`/`failed` 只在后台产出，回前台后 Dart 推 idle
（nil），Manager 的回前台校正读到无活动状态则结束。不做「完成」窗口的
额外定时器。

### 并发保护

同一时刻最多一个活动。换轮时显式 end 旧的再创建新的，不依赖系统替换语义。
A 轮迟到事件以旧 runRef 抵达时，比对发现不是当前活动，丢弃，不影响 B 轮。

## MethodChannel 桥接变更（DshGoChannels.swift）

| 方法 | 现状 | 改后 |
|---|---|---|
| `live` | `result(nil)` 占位 | `LiveActivityManager.shared.applyLivePush(...)` |
| `liveStatus` | `supported: false` 固定 | `supported: #available(iOS 16.1, *)`；`allowed: ActivityAreActivitiesEnabled()`；`settings: true`；`xiaomiFocus: false`（iOS 无此概念） |
| `openLiveSettings` | `result(false)` | 打开 App 通知设置页（`UIApplication.openSettingsURLString`），该页内有 Live Activities 开关；返回是否成功打开 |

## Widget Extension

### 新 target

- Target 名：`LiveActivityWidget`，App Extension → Widget Extension。
- 部署目标 iOS 16.1；Runner 保持 iOS 15（评审确认：保留现有最低版本，
  16.1+ 才启用活动能力）。iOS 15 设备上系统忽略该 Extension，Runner
  内所有 ActivityKit 调用都有 `#available` 门控。
- 嵌入 Runner（Embed Foundation Extensions），Bundle ID 形如
  `<runner-bundle-id>.LiveActivityWidget`，签名与 Runner 同团队自动签名。
- Extension 无 Push Notifications capability（第一阶段无推送）。

### Runner Info.plist

```xml
<key>NSSupportsLiveActivities</key>
<true/>
```

### Widget 入口（决策 8）

`LiveActivityWidget.swift`：`@main` WidgetBundle，声明 `SupportedFamilyName.dynamicIsland` 与 `.accessoryLiveActivity`；内容是 `ActivityConfiguration(for: LiveActivityAttributes.self)`——`content` 构建锁屏视图，`dynamicIsland` 构建岛的紧凑/最小/展开布局。widgetURL 由 Widget 从 `context.attributes` 的 host/sessionId 拼出并 `.widgetURL(...)` 设置，不是 StaticConfiguration 的 `ActivityWidget` 写法。

### 视图（LiveActivityViews.swift）

按 `state` 本地生成文案：`running` → 「运行中」；`waiting_approval` → 「待审批」；`waiting_input` → 「待回答」；`done` → 「完成」；`failed` → 「出错」；`stopped`/`ended` → 「已结束」（一期不产生）。

**Dynamic Island 紧凑（收起）**：leading 占位圆点（一期无宠物图），trailing 状态文案。

**Dynamic Island 最小**：与紧凑同布局，文案缩到最短。

**Dynamic Island 展开**：状态文案大字；一期无计时（决策 5，occurredAt 不是开始时间）。

**锁屏（accessoryLiveActivity）**：左占位圆点，中间状态文案，右 runRef 短标识（脱敏前 4 位）。隐私模式下显示「实时活动」（无正文可显示，系统自动处理）。

### 图片（第二阶段，本设计的实现选择）

从 `app/assets/pets/<packId>/` 的 Live2D 模型提取每种 mood 一帧静态
PNG（64×64pt @3x 起），打进 Extension 的 asset catalog；ContentState
的 `mood` 字段已预留。是否做、何时做，不影响第一阶段的接口。

## 点击导航

链路：点岛 / 锁屏卡片 → 系统以 widgetURL 唤起 App →
`SceneDelegate.scene(_:openURLContexts:)` → `DshGoChannels.pushLink` →
`dsh/links` → Dart `LinkRouter` 的 `notify/open` 处理器。

**冷启动的缺口**（评审指出）：`SceneDelegate` 只处理 `openURLContexts`，
启动 URL 走 `willConnectTo`；通道的 `ready` 只返回 `true`，Flutter 就绪前
原生没有暂存。Dart 的 held 队列只接得住已经传到 Dart 的链接，接不住启动
URL。实施计划 Task 4 补：`willConnectTo` 捕获启动 URL、原生暂存、就绪后
只投递一次。验收用两条会话：原来打开 A，点 B 的卡片，热启动和冷启动都
进入 B。

**验收范围修正**（评审指出）：一期验收只含本地创建/更新/结束、锁屏展示
和点岛回正确会话。手机挂起后在电脑批准、岛自动恢复「运行中」，依赖二阶段
APNs，留作二阶段端到端验收。一期偶尔在短暂后台执行窗口内更新成功，单独
记录，不算一阶段验收项。

## 降级路径

- iOS < 16.1：`applyLivePush` 直接 return；`liveStatus.supported == false`；
  不影响现有通知与链接功能。
- 用户在系统设置全局禁用 Live Activities：`Activity.request` 抛错，
  捕获忽略，`liveStatus.allowed == false`，App 正常运行。
- Extension 崩溃：系统自动恢复，Runner 无感知。
- Dart 侧推送全字段而原生只取子集：字段缺失（如 sinceMs 为 null、host/
  sessionId 缺失）时，对应 UI 元素不显示或 widgetURL 退化为
  `xagent://notify/open`（打开 App 主界面，不路由会话），不崩溃。

## 改动文件清单

| 文件 | 操作 | 说明 |
|---|---|---|
| `Runner.xcodeproj` | 改 | 新增 `LiveActivityWidget` target，嵌入 Runner |
| `Runner/Info.plist` | 改 | 加 `NSSupportsLiveActivities`；加 `CFBundleURLTypes`（`xagent` scheme，决策 6） |
| `Runner/DshGoChannels.swift` | 改 | `live` / `liveStatus` / `openLiveSettings` 接 LiveActivityManager |
| `Runner/LiveActivityManager.swift` | 新建 | 活动生命周期、ContentState 构造、token 钩子 |
| `Runner/LiveActivityAttributes.swift` | 新建 | Attributes + ContentState（两 target 共享） |
| `Runner/SceneDelegate.swift` | 不改 | widgetURL 唤起复用现有 openURLContexts → pushLink |
| `LiveActivityWidget/` | 新建 | Widget Extension 全部源码 |
| `lib/links/app_links.dart`（或新文件） | 改 | 注册 `notify/open` 处理器 |
| Dart 其余 notify/live_activity 文件 | 不改 | 状态语义、文案、推送时机全部沿用 |

## 测试策略

- Swift 单元测试：`applyLivePush` 各输入组合（enabled=false、activity
  nil、同 taskKey 更新、异 taskKey 切换、后台不创建），mock Activity
  验证创建 / 更新 / 结束调用；ContentState 编解码往返。
- Dart 单元测试：`notify/open` 链接处理器路由正确（host + sessionId），
  冷启动 held 队列投递一次。
- 真机验收（模拟器不反映锁屏与灵动岛的真实行为）：
  1. 前台发起任务，回主屏，灵动岛显示「运行中」+ 计时；
  2. 锁屏，锁屏卡片显示同一状态；
  3. 任务转 waiting，岛变「待确认 / 待回答」；
  4. 完成，岛显示「完成」，回前台后消失；
  5. 点岛 / 锁屏卡片，冷启动与已有进程两种情况都进正确会话；
  6. iOS 15 设备 / 模拟器：无岛、不崩溃、通知照常。
- 第二阶段追加：「手机锁屏期间，电脑触发审批，岛自动变待审批」、
  漏推后回前台恢复真实状态。

## 边界

- 不重写 Flutter 客户端为原生；iOS 系统能力走原生桥接。
- 不改 DSH 线协议；`dsh/notify` 的方法名与载荷结构不变（Dart 侧仍
  推全字段，原生取子集）。
- 不用绕过系统的保活手段。
- 第二阶段的 APNs 链路（token 上报协议、content-state 推送、end 推送、
  stale-date）依赖 Xagent 仓库的 Notification Gateway，本设计只预留
  桥接点与最小 ContentState，不定义网关协议。
- Android 端共享 Dart 侧代码，本设计不影响 Android。
