# iOS Live Activity（灵动岛）实施计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** App 存活期间，Dart 侧宠物状态变化实时更新灵动岛与锁屏活动卡片；点岛打开对应会话。第一阶段纯本地驱动，ContentState 与服务端协议草案四字段对齐（runRef/state/revision/occurredAt），APNs 链路只预留接口。

**Architecture:** 新建 Widget Extension target（iOS 16.1，Runner 保持 iOS 15）持有活动视图；Runner 内 `LiveActivityManager` 把 `dsh/notify` 的 `live` 方法映射为 ActivityKit 的创建/更新/结束，每轮分配稳定 runRef（本地 UUID），同一轮 done/failed 沿用旧 runRef 更新原卡。`ActivityAttributes` 与 `ContentState` 定义在两个 target 共享的文件里。Dart 侧新增 `notify/open` 链接处理器，外加两处最小桥接改动（waiting 结构化子态、done/failed 保留轮次 sinceMs）。

**Tech Stack:** Swift + ActivityKit + WidgetKit（iOS 16.1+）、Flutter MethodChannel（既有 `dsh/notify`、`dsh/links`）、Dart LinkRouter。

**Spec:** `docs/superpowers/specs/2026-11-24-ios-live-activity-design.md`
**服务端协议草案：** Xagent 仓库 `docs/design/ios-live-activity-protocol.md`

## Global Constraints

- Runner 部署目标保持 iOS 15；Extension 部署目标 iOS 16.1；所有 ActivityKit 调用必须 `#available(iOS 16.1, *)` 门控。
- 不改 `dsh/notify` 的方法名。Dart 侧允许两处最小桥接改动：①`toMap()` 携带 waiting 的结构化子态（`waiting_approval` / `waiting_input`，复用 `liveActivityOf` 已有的 `question` 布尔，不解析 chip）；②done/failed 的 `sinceMs` 不再置 null（保留轮次标识）。其余 `LiveActivity` 模型、`livePushProvider`、`liveActivityOf` 的状态语义与文案不动。
- **ContentState 与服务端四字段一致**：`runRef`（在 ActivityAttributes）/ `state` / `revision` / `occurredAt`。`state` 用线上 7 态枚举（`running` / `waiting_approval` / `waiting_input` / `done` / `failed` / `stopped` / `ended`）。标题、命令、路径、问题和回答不进 ContentState，Widget 按 `state` 本地生成文案。`host` / `sessionId` 在 ActivityAttributes（不进 ContentState），Widget 据此设置 `.widgetURL(...)`。
- **轮次标识 runRef**：一期由 Manager 为每轮生成本地 UUID（`UUID().uuidString`），放进 `ActivityAttributes`（不可变）。done/failed 沿用本 runRef 更新，不换新。不能用 `host|sessionId|sinceMs` 做键（sinceMs 在 done/failed 时曾为 null，见 Dart 改动 ②）。
- **revision**：一期由 Manager 每轮从 1 递增；`revision <= 当前已保存` 的更新丢弃。二期由 Host 维护（协议 §3.2）。
- widgetURL 形如 `xagent://notify/open?host=<HostRef.encode()>&sessionId=<id>`，从 ActivityAttributes 的 host/sessionId 拼出，在 Widget 里 `.widgetURL(...)` 设置。
- 创建条件：收到 `enabled == true` 且 `activity != nil`，**且 App 在前台**。后台不创建，等回前台 Manager 显式校正再创建（`fireImmediately` 不在回前台时重触发，见设计稿决策 7）。
- 结束策略区分三种「没有状态」：`enabled == false` → 立即结束；Host 确认本轮结束（二期）→ 立即结束；「暂时没有宠物状态」→ 不立即结束，由回前台校正或下一轮 running 决定（设计稿决策 4）。换 runRef → 结束旧的再创建。
- 点岛走 widgetURL → SceneDelegate `openURLContexts`（冷启动走 `willConnectTo`）→ `DshGoChannels.pushLink` → `dsh/links` → Dart `LinkRouter` 的 `notify/open` 处理器。现有普通通知 tap 回调（`dsh/notify/taps`）不覆盖此入口。
- scheme 前缀是 `xagent`（全仓已由 `dshgo` 改名完成，Info.plist 的 `CFBundleURLTypes` 已注册 `xagent`，勿改回）。
- 一期暂缓计时器：`occurredAt` 是状态变化时间，不是开始时间，Widget 不显示计时。
- 不用无声音乐、伪 VoIP、高频静默推送等保活手段。

## Review Focus

- **同一轮从 running 转 done/failed**：沿用本 runRef 更新原卡，不触发「结束旧卡、创建新卡」。回归用例：running → done 两次推送后，`runner.request` 只被调一次（创建时），`runner.update` 被调一次（done 时），无第二次 request。→ Task 2 测试覆盖。
- **A 轮迟到事件抵达时 B 轮卡已存在**：A 轮以旧 runRef 抵达，Manager 丢弃，不更新也不结束 B 轮卡。→ Task 2 测试覆盖。
- **`enabled: false` 且活动进行中**：活动结束，岛消失。→ Task 2 测试覆盖。
- **有效推送到达但 App 在后台**：不创建活动，不报错；回前台后 Manager 校正创建（不依赖 Dart 重推）。→ Task 2 测试覆盖。
- **iOS < 16.1 设备**：`applyLivePush` 静默 return，`liveStatus.supported == false`，App 与通知功能不受影响。→ Task 3 的 `liveStatus` 返回值覆盖。
- **推送字典字段缺失**（无 host/sessionId、kind 未知值）：不崩溃；无 host/sessionId 时 widgetURL 退化为 `xagent://notify/open`（打开 App 主界面，不路由会话）。→ Task 2 测试覆盖。
- **系统在设置中全局禁用 Live Activities**：`Activity.request` 抛错，被捕获，App 正常运行。→ Task 3 代码要求 + 手动验收。
- **`xagent://notify/open` 缺少 host 或 sessionId 查询参数**（手敲链接、旧链接）：弹「无法打开这个链接」toast，不崩。→ Task 4 测试覆盖。
- **waiting 的两种子态**：审批 → `waiting_approval`（岛显示「待审批」），问答 → `waiting_input`（岛显示「待回答」），不靠 chip 文案解析。→ Task 2 测试覆盖。

---

### Task 1: 共享模型与纯映射函数

**Files:**
- Create: `app/ios/Runner/LiveActivityAttributes.swift`
- Create: `app/ios/RunnerTests/LiveActivityModelTests.swift`
- Modify: `app/ios/Runner.xcodeproj/project.pbxproj`（把 `LiveActivityAttributes.swift` 加入 Runner 的 Compile Sources；LiveActivityWidget target 在 Task 3 创建，本任务先只加 Runner 的 Sources，Task 3 再补 Extension 的）

**Interfaces:**
- Produces: `LiveActivityAttributes: ActivityAttributes`，字段 `runRef: String` / `host: String` / `sessionId: String`（均不可变），嵌套 `struct ContentState: Codable, Hashable`，字段 `state: String` / `revision: Int` / `occurredAt: Int`。
- Produces: `enum LiveActivityDecision { case none, create, update, end, discard }`。`discard`：迟到事件（runRef 与当前不同且非首轮）直接丢弃，不结束也不创建。
- Produces: `struct LiveActivityPlan: Equatable`，字段 `decision: LiveActivityDecision`、`runRef: String?`、`host: String?`、`sessionId: String?`、`state: LiveActivityAttributes.ContentState?`。
- Produces: 纯函数 `planLiveActivity(push: [String: Any]?, currentRunRef: String?, isAppForeground: Bool, nextRevision: Int) -> LiveActivityPlan`（决策 + 映射全在这里，Manager 只负责执行）。Dart 侧 `kind` 到 `state` 的映射：`running` → `running`；`waiting` → 按 `waitingKind` 字段（`"approval"` → `waiting_approval`，`"question"` → `waiting_input`，缺省按 `waiting_approval`）；`done` → `done`；`failed` → `failed`。`revision` 取 `nextRevision`。`occurredAt` 取推送字典的 `occurredAtMs`（缺省取当前时间戳）。

- [ ] **Step 1: 写失败的测试**（`app/ios/RunnerTests/LiveActivityModelTests.swift`，XCTest）

覆盖这些用例（用 `planLiveActivity` 作为被测函数）：
- push 为 nil → `.none`
- `enabled: false` 且 currentRunRef 非空 → `.end`
- `enabled: true`、activity 字典存在、无活动（currentRunRef 为 nil）、前台 → `.create`，runRef 由 Manager 生成（纯函数返回 `.create` 时 runRef 由调用方传入，测试传固定值 `"test-run-1"`），host=`"relay:abc"`、sessionId=`"s1"`，state.state=="running"、state.revision==传入的 nextRevision、state.occurredAt==推送字典的 occurredAtMs
- `enabled: true`、activity 存在、currentRunRef 相同 → `.update`，state 与 create 时同构
- `enabled: true`、activity 存在、currentRunRef 不同（新一轮 running）→ `.create`（Manager 执行时先 end 旧活动再 create）
- **同一轮 running → done**：currentRunRef 非空且与 activity 字典的轮次一致（Dart 改动 ②后 done/failed 保留 sinceMs，Manager 用 runRef 判同一轮），decision 为 `.update`，state.state=="done"，runRef 不变
- **A 轮迟到事件**：currentRunRef=`"run-b"`，activity 字典携带轮次标识 `"run-a"`（旧轮），decision 为 `.discard`（不 end、不 create、不 update）
- `enabled: true`、activity 为 nil（宠物 idle）且 currentRunRef 非空 → `.none`（「暂时没有宠物状态」，不立即结束，由回前台校正决定）；currentRunRef 为空 → `.none`
- 后台 + 无活动 + 有效 activity → `.none`（决策 1：后台不创建）
- activity 字典缺 host 或 sessionId → `.none`（无法定位任务，不创建活动）
- activity 字典 kind 为 `"weird"` → state.state=="running"（未知 kind 按 running 兜底），不崩
- activity 字典 kind 为 `"waiting"`、`waitingKind` 为 `"question"` → state.state=="waiting_input"；`waitingKind` 为 `"approval"` → state.state=="waiting_approval"；`waitingKind` 缺失 → state.state=="waiting_approval"（缺省）
- ContentState 编解码往返：`JSONEncoder` 编码后 `JSONDecoder` 解码，与原始相等

- [ ] **Step 2: 运行测试确认失败**

Run: `cd app/ios && xcodebuild test -workspace Runner.xcworkspace -scheme Runner -destination '<已安装的 iOS 模拟器>' -only-testing:RunnerTests/LiveActivityModelTests`
Expected: 编译失败（`LiveActivityAttributes` 未定义）

- [ ] **Step 3: 实现 `LiveActivityAttributes.swift`**

`LiveActivityAttributes` 按 Interfaces 定义；`planLiveActivity` 按测试用例实现。`discard` 语义：currentRunRef 非空且与 activity 的轮次标识不同，且当前活动未结束（非 done/failed/stopped/ended）时，丢弃。同一轮 done/failed 沿用本 runRef，decision 为 `.update`。后台 + 无活动 → `.none`。`activity == nil` → `.none`（不立即 end）。

- [ ] **Step 4: 运行测试确认通过**

Run: 同 Step 2。Expected: PASS（全部用例）。

- [ ] **Step 5: Commit**

```bash
git add app/ios/Runner/LiveActivityAttributes.swift app/ios/RunnerTests/LiveActivityModelTests.swift app/ios/Runner.xcodeproj/project.pbxproj
git commit -m "feat(ios): Live Activity 共享模型与纯决策函数（runRef/state/revision/occurredAt）"
```

---

### Task 2: Dart 最小桥接改动 + LiveActivityManager + dsh/notify 桥接

**Files:**
- Modify: `app/lib/notify/live_activity.dart`（两处最小改动，见 Step 1）
- Modify: `app/lib/notify/notify_channel.dart`（`LivePush.toMap()` 透传新字段，不改结构）
- Create: `app/ios/Runner/LiveActivityManager.swift`
- Modify: `app/ios/Runner/DshGoChannels.swift`（`wireNotify` 的 `live` / `liveStatus` / `openLiveSettings` 三个 case）
- Create: `app/ios/RunnerTests/LiveActivityManagerTests.swift`
- Create: `app/test/notify/live_activity_waiting_test.dart`（Dart 侧 waiting 子态测试）

**Interfaces:**
- Consumes: `LiveActivityAttributes`、`planLiveActivity`、`LiveActivityPlan`（Task 1）。
- Produces: `LiveActivityManager.shared: LiveActivityManager`，方法 `applyLivePush([String: Any]?)`、`reconcileOnForeground()`，属性 `currentRunRef: String?`、`isAppForeground: Bool`。
- Produces: Dart 侧 `LiveActivity.toMap()` 新增两个字段：`"waitingKind": "approval" | "question"`（仅 waiting 时，从 `liveActivityOf` 的 `question` 布尔推导）、`"sinceMs"` 在 done/failed 时保留原值（不再置 null）。其余字段不变。

- [ ] **Step 1: 改 `live_activity.dart`（两处最小改动）**

改动 ①：`make(...)` 里加一个 `waitingKind` 参数。`LiveKind.waiting` 分支（`liveActivityOf` 的 `case PetStateName.notification`）传入 `question ? "question" : "approval"`。`LiveActivity` 类加 `final String? waitingKind` 字段，`toMap()` 透传（非 waiting 时为 null，不写入 map）。

改动 ②：`make(...)` 里 `since:` 条件从 `kind == LiveKind.running || kind == LiveKind.waiting` 改为 `kind != null`（即所有 kind 都保留 sinceMs）。注意：done/failed 的 sinceMs 来自 `started(target)`，同一轮的 running 和 done 的 sinceMs 相同（都是本轮开始时间），这就是 runRef 的依据——Manager 用这个 sinceMs 做轮次比对。

- [ ] **Step 2: 写 Dart 测试确认改动正确**（`app/test/notify/live_activity_waiting_test.dart`）

- waiting + question → `toMap()["waitingKind"] == "question"`、`toMap()["chip"]` 含「待回答」相关文案
- waiting + approval → `toMap()["waitingKind"] == "approval"`
- done 的 `toMap()["sinceMs"]` 非 null（改动 ②生效）
- failed 的 `toMap()["sinceMs"]` 非 null
- running 的 `toMap()["sinceMs"]` 非 null（原本就非 null，回归）
- 非 waiting 的 `toMap()` 不含 `"waitingKind"` 键

Run: `cd app && flutter test test/notify/live_activity_waiting_test.dart`
Expected: PASS

- [ ] **Step 3: 写 Swift Manager 失败的测试**（`LiveActivityManagerTests.swift`）

Manager 的可测缝：持有 `currentRunRef`、`isAppForeground`、`revisionCounter`、`noPetState`，`applyLivePush` 的决策委托给 `planLiveActivity`。用 `ActivityRunner` 协议（`request` / `update` / `end` 三个方法，测试用假实现记录调用）验证：
- 前台 + 有效 push（running）→ 调 `runner.request`，`currentRunRef` 变为 Manager 生成的 UUID，revisionCounter 从 1 起递增
- 同 runRef 第二次 push（done，sinceMs 相同）→ 调 `runner.update`，state.state=="done"，不 request（**同一轮完成更新原卡**，Review Focus 第一条）
- 新 running（不同 sinceMs，新轮）→ 先 `runner.end` 再 `runner.request`，currentRunRef 更新
- **A 轮迟到 done（旧 sinceMs）抵达时 B 轮已存在** → `runner.end` 不调、`runner.request` 不调、`runner.update` 不调（decision 为 `.discard`，**Review Focus 第二条**）
- `enabled: false` → `runner.end`，currentRunRef 清空
- activity nil + 有活动 → `runner.end` 不调（decision 为 `.none`，`noPetState` 置 true，由 `reconcileOnForeground` 决定）
- 后台 + 无活动 + 有效 push → 三个方法都不调
- `reconcileOnForeground()`：`noPetState` 且 currentRunRef 非空 → `runner.end`；`noPetState` 且 currentRunRef 为空 → 不操作；有活动且状态仍有效 → 不操作

- [ ] **Step 4: 运行 Swift 测试确认失败**

Run: `cd app/ios && xcodebuild test -workspace Runner.xcworkspace -scheme Runner -destination '<模拟器>' -only-testing:RunnerTests/LiveActivityManagerTests`
Expected: 编译失败（`LiveActivityManager` 未定义）

- [ ] **Step 5: 实现 `LiveActivityManager.swift`**

Manager 内部用 `ActivityRunner` 协议抽象 ActivityKit 调用（生产实现 `SystemActivityRunner` 调 `Activity.request/update/end`，全部 `#available(iOS 16.1, *)` 门控，不可用时 no-op；测试注入假实现）。`applyLivePush` 调 `planLiveActivity`，按 decision 执行：`.create` 时生成 runRef（`UUID().uuidString`），拼 widgetURL 传给 runner；`.update` 时调 runner.update；`.end` 时调 runner.end 并清空 currentRunRef；`.discard` 时不操作；`.none` 时置 `noPetState`（若 activity 为 nil）或不操作。`isAppForeground` 由 `UIApplication` 的 `didBecomeActiveNotification` / `willResignActiveNotification` 维护（测试直接设值）。`reconcileOnForeground()`：`noPetState` 且有活动 → end；`noPetState` 且无活动 → 不操作；有活动且状态有效 → 不操作（由下一轮 running 的 push 触发 create 或 update）。`Activity.request` 的异常（全局禁用 Live Activities）捕获忽略。`pushTokenUpdates` 监听挂上，token 只 `debugPrint`（二期上报网关时再改）。

- [ ] **Step 6: 修改 `DshGoChannels.swift` 三个 case**

```swift
case "live":
    LiveActivityManager.shared.applyLivePush(call.arguments as? [String: Any])
    result(nil)
case "liveStatus":
    result(["native": true,
            "supported": #available(iOS 16.1, *),
            "allowed": LiveActivityManager.shared.isActivityAuthorized,
            "settings": true,
            "xiaomiFocus": false])
case "openLiveSettings":
    if let url = URL(string: UIApplication.openSettingsURLString),
       UIApplication.shared.canOpenURL(url) {
        UIApplication.shared.open(url); result(true)
    } else { result(false) }
```

`isActivityAuthorized` 是 Manager 的属性，内部返回 `#available(iOS 16.1, *) ? ActivityAreActivitiesEnabled() : false`。

- [ ] **Step 7: 运行测试确认通过**

Run: 同 Step 4。Expected: PASS。再跑 Dart 测试确认无回归：`cd app && flutter test test/notify/live_activity_waiting_test.dart test/notify/live_activity_test.dart`。Expected: PASS。

- [ ] **Step 8: Commit**

```bash
git add app/lib/notify/live_activity.dart app/lib/notify/notify_channel.dart app/ios/Runner/LiveActivityManager.swift app/ios/Runner/DshGoChannels.swift app/ios/RunnerTests/LiveActivityManagerTests.swift app/test/notify/live_activity_waiting_test.dart app/ios/Runner.xcodeproj/project.pbxproj
git commit -m "feat(ios): LiveActivityManager 接入 dsh/notify + Dart waiting 子态桥接"
```

---

### Task 3: Widget Extension target 与视图

**Files:**
- Create: `app/ios/LiveActivityWidget/LiveActivityWidget.swift`、`LiveActivityViews.swift`、`Info.plist`、`LiveActivityWidget.entitlements`
- Modify: `app/ios/Runner.xcodeproj/project.pbxproj`（新建 Extension target、把 `LiveActivityAttributes.swift` 加入其 Compile Sources、嵌入 Runner）
- Modify: `app/ios/Runner/Info.plist`（加 `NSSupportsLiveActivities`）

**Interfaces:**
- Consumes: `LiveActivityAttributes.ContentState`（Task 1，共享文件）。
- Produces: `LiveActivityWidget` Bundle，声明 `SupportedFamilyName.dynamicIsland` 与 `.accessoryLiveActivity`；内容是 `ActivityConfiguration(for: LiveActivityAttributes.self)`——`content` 构建锁屏视图，`dynamicIsland` 构建岛的紧凑/最小/展开布局。widgetURL 由 Widget 从 `context.attributes` 的 host/sessionId 拼出并 `.widgetURL(...)` 设置。

- [ ] **Step 1: 写 Extension 源码**

`LiveActivityWidget.swift`：`@main` WidgetBundle；声明两个 family；`ActivityConfiguration(for: LiveActivityAttributes.self, content: { session in LockScreenView(state: session.state, runRef: session.attributes.runRef) }, dynamicIsland: { session in IslandViews(state: session.state) })`。widgetURL 在两个视图的 `.widgetURL(URL(string: "xagent://notify/open?host=\(encodedHost)&sessionId=\(sessionId)"))` 设置，host 做 URL 查询编码，缺 host/sessionId 时退化为 `xagent://notify/open`。

`LiveActivityViews.swift`：按 `state` 本地生成文案（`running` → 「运行中」；`waiting_approval` → 「待审批」；`waiting_input` → 「待回答」；`done` → 「完成」；`failed` → 「出错」；`stopped`/`ended` → 「已结束」）。紧凑/最小：圆点占位图 + 状态文案。展开：状态文案大字；一期无计时。锁屏：左圆点、中间状态文案、右 runRef 前 4 位（脱敏）。kind 为 `done`/`failed` 时文案照常显示，Widget 不另造文案。

`Info.plist`（Extension）：`CFBundleDisplayName` 随意，`NSExtension` 字典声明 `NSExtensionPointIdentifier: com.apple.widgetkit-extension`。

`LiveActivityWidget.entitlements`：空 entitlements 即可。

- [ ] **Step 2: 改 pbxproj**

新建 App Extension target `LiveActivityWidget`：产品类型 `com.apple.product-type.app-extension`，部署目标 `IPHONEOS_DEPLOYMENT_TARGET = 16.1`，Bundle ID `$(PRODUCT_BUNDLE_IDENTIFIER).LiveActivityWidget`，`CODE_SIGN_STYLE = Automatic`，`SUPPORTS_MACCATALYST = NO`。把 4 个新文件加入其 Sources/Resources；把 `LiveActivityAttributes.swift` 也加入其 Compile Sources（Runner 的已有）。Runner target 的 `Embed Foundation Extensions` 阶段加入 `LiveActivityWidget`。object ID 用 24 位十六进制，不与现有冲突（`grep` 现有 ID 后取未用值）。

- [ ] **Step 3: Runner Info.plist 加键**

```xml
<key>NSSupportsLiveActivities</key>
<true/>
```

- [ ] **Step 4: 构建验证**

Run: `cd app && flutter build ios --no-codesign`
Expected: 构建成功，产物含 `LiveActivityWidget.appex`（`ls build/ios/iphoneos/Runner.app/PlugIns/` 看到）。若沙箱不允许 flutter build（Xcode 工具链权限），改用 `cd app/ios && xcodebuild -workspace Runner.xcworkspace -scheme Runner -configuration Debug -destination '<模拟器>' CODE_SIGNING_ALLOWED=NO build`。

- [ ] **Step 5: Commit**

```bash
git add app/ios/LiveActivityWidget app/ios/Runner.xcodeproj/project.pbxproj app/ios/Runner/Info.plist
git commit -m "feat(ios): Live ActivityWidget Extension（ActivityConfiguration）与灵动岛/锁屏视图"
```

---

### Task 4: Dart `notify/open` 链接处理器 + 冷启动导航

**Files:**
- Create: `app/lib/links/notify_links.dart`
- Modify: `app/lib/links/app_links.dart`（`LinkHost.initState` 注册 `registerNotifyLinks`，与 `registerHostedLinks`/`registerPlugins`/`registerPageLinks` 同一处）
- Modify: `app/ios/Runner/SceneDelegate.swift`（`willConnectTo` 捕获启动 URL，`DshGoChannels` 原生暂存，就绪后只投递一次）
- Modify: `app/ios/Runner/DshGoChannels.swift`（`pushLink` 暂存逻辑 + `ready` 投递暂存）
- Create: `app/test/links/notify_links_test.dart`

**Interfaces:**
- Consumes: `LinkRouter.registerLinkHandler(String host, LinkHandler)`（host 形如 `"notify/open"`）。
- Consumes: `HostRef.decode(String?)`（`dsh_client` 包）。
- Consumes: 打开会话的既有入口——`ChatAlertHost._onTap` 用的 `ref.read(chatAlertsProvider.notifier).open(tap.host, tap.sessionId)`（`app/lib/ui/notify/chat_alert_host.dart`，`open` 签名以该文件为准）。
- Produces: `VoidCallback registerNotifyLinks(LinkRouter router, {Future<void> Function(HostRef, String)? open})`——注册 `xagent://notify/open?host=...&sessionId=...` 处理器，open 缺省用真实 chatAlerts 逻辑，返回注销函数。
- Produces: `SceneDelegate.willConnectTo` 捕获启动 URL，调 `DshGoChannels.shared?.stashLaunchLink(url)`；`DshGoChannels` 的 `ready` 调用时投递暂存链接（只投递一次），之后走现有 `pushLink` 逻辑。

- [ ] **Step 1: 写失败的测试**（`app/test/links/notify_links_test.dart`，仿 `link_router_fallback_test.dart` 的写法）

- 构造 `LinkRouter` + attach，`registerNotifyLinks(router)`，投递 `Uri.parse('xagent://notify/open?host=relay%3Aabc&sessionId=s1')` → open 回调被调，host 解码为对应 HostRef、sessionId 为 `s1`。
- 缺 sessionId：`xagent://notify/open?host=relay%3Aabc` → 处理器返回 false，LinkRouter 弹「无法打开这个链接」。
- 缺 host：`xagent://notify/open?sessionId=s1` → 返回 false。
- 非法 host 编码（decode 失败）→ 返回 false。

- [ ] **Step 2: 运行测试确认失败**

Run: `cd app && flutter test test/links/notify_links_test.dart`
Expected: FAIL（`registerNotifyLinks` 未定义）

- [ ] **Step 3: 实现 `notify_links.dart` + 注册 + SceneDelegate 冷启动**

`registerNotifyLinks` 注册 `notify/open` handler：从 query 取 `host`、`sessionId`，`HostRef.decode` 失败或缺任一 → 返回 false；成功则调 open 回调（默认实现：`Navigator popUntil isFirst` + `chatAlertsProvider.notifier.open(host, sessionId)`，与 `ChatAlertHost._onTap` 一致）。在 `LinkHost.initState` 注册。

`SceneDelegate.willConnectTo`：`override func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions)`，遍历 `connectionOptions.urlContexts`，调 `DshGoChannels.shared?.stashLaunchLink(url.absoluteString)`。

`DshGoChannels`：加 `private var stashedLaunchLink: String?`；`stashLaunchLink(_ str: String)` 暂存；`ready` case 里，暂存有值时 `pushLink(stashedLaunchLink!)` 并清空暂存，再 `result(true)`。这样冷启动链接在 Flutter 就绪后只投递一次，不重复。

- [ ] **Step 4: 运行测试确认通过**

Run: `cd app && flutter test test/links/notify_links_test.dart`，再跑既有链接测试确认无回归：`flutter test test/links/ test/system_entry/link_router_fallback_test.dart`。Expected: PASS。

- [ ] **Step 5: Commit**

```bash
git add app/lib/links/notify_links.dart app/lib/links/app_links.dart app/ios/Runner/SceneDelegate.swift app/ios/Runner/DshGoChannels.swift app/test/links/notify_links_test.dart
git commit -m "feat(links): notify/open 处理器 + 冷启动导航暂存"
```

---

### Task 5: 真机验收（一期范围）

无代码改动，手动验收（模拟器不反映灵动岛与锁屏的真实行为，需真机 iOS 16.1+）。一期验收只含本地创建/更新/结束、锁屏展示和点岛回正确会话。手机挂起后在电脑批准、岛自动恢复「运行中」，依赖二期 APNs，**不在一期验收范围内**。

- [ ] **Step 1: 本地更新链路**

真机装 App，前台发起一个会持续跑的任务（宠物进 thinking/working），回主屏：灵动岛出现，显示「运行中」。锁屏：锁屏卡片同状态。

- [ ] **Step 2: 状态切换（本地）**

任务转为待审批：岛变「待审批」。任务转为待回答：岛变「待回答」。在 App 内（前台）批准：岛回「运行中」。任务完成（后台时）：岛显示「完成」。回前台：岛消失（Manager 校正读到无活动状态）。

- [ ] **Step 3: 点击导航**

点灵动岛 / 锁屏卡片，App 唤起并打开对应会话；冷启动（先杀 App）与已有进程两种情况都测。用两条会话验证：原来打开 A，点 B 的卡片，热启动和冷启动都进入 B。

- [ ] **Step 4: 降级**

iOS 15 模拟器/设备：无岛、不崩溃、通知照常。系统设置全局关掉 Live Activities：岛不出现，App 正常。

- [ ] **Step 5: 记录验收结论**

把结果写进 spec 的「测试策略」节或提交 PR 描述，无代码改动不 commit。一期偶尔在短暂后台执行窗口内更新成功，单独记录，不算一期验收项。

---

## 二期（不在本计划内，记录边界）

APNs `liveactivity` 推送链路：token 上报协议（`dsh/notify` 新增 `liveToken` 方法）、网关事件表、`content-state` / `end` 推送、`stale-date` 处理。依赖 Xagent 仓库的 Notification Gateway（协议草案已就绪，实现待建）。本计划已预留：`pushType: .token`、`pushTokenUpdates` 监听、四字段 ContentState、`revision` 乱序保护、widgetURL 点击入口。二期端到端验收：手机挂起后，电脑批准，岛自动恢复「运行中」。

### 二期状态更新（2026-12-03，源码核对）

上段「实现待建」已过时。三端代码核对：

- **iOS**：`app/lib/state/host_live_activity_state.dart:71` 已接 `managedAgent/trackLiveActivity`（`fetchSnapshot`/`fetchWithClient`），`:87` 将活动 token 注册到 Server，`:101` 监听 `liveTokens` 事件流。一期代码里的 token 只 `debugPrint` 已替换为实际上报。
- **Host**（Xagent 仓库）：`packages/plugin/src/managed-agent-backend.ts:413` 实现 `managedAgent/trackLiveActivity`，按已认证连接识别订阅设备，返回 runRef/state/revision/occurredAt/sinceMs/source。
- **Server**（Xagent 仓库）：`apps/server/src/server.ts` 导入 `createApnsSender`，配置 APNs 后安装实际发送器。

生产锁屏更新仍待端到端验收（手机挂起、电脑批准、岛恢复「运行中」）。

**原生 DSH 会话的灵动岛（2026-12-03 三轮修订，最终状态）**：Host 侧 `managed-agent-backend.ts:25` 的 `liveActivitySource` 能映射 `agentId='dsh'`，但 iOS 客户端 `host_live_activity_state.dart:142/172` 的 `managedSessionProvider(session) == null → return` 过滤挡在调用之前——**原生 DSH 会话的投影不带 `managedAgent` 字段**，所以 `isManagedAgent` 为 false，`managedSessionProvider` 返回 null，原生 DSH 当前 100% 进不了二期 Host 跟踪路径，iOS 上原生 DSH 的锁屏灵动岛只来自一期宠物卡（`live_activity_state.dart` → `petSignalsProvider`）。我此前说"原生 DSH 走二期 Host 跟踪灵动岛"是错的——只核了 Host 侧映射，没核客户端过滤。打通原生 DSH 的锁屏推送需要 Task 5（2026-12-03-ios-subsecond-resume-reconnect.md），即：客户端白名单放行 `liveActivity/track`、优先调新方法旧 Host 回退、去掉 `managedSessionProvider` 过滤。

**二期待办**：
- ~~token 秒锁屏后补登~~ **已完成**。`app/lib/notify/host_live_activity.dart:225` `_listenTokens` 是持续性监听器，`liveTokens` 流每次发 token 事件（含秒锁屏后系统轮换 token）都触发 `_registerToken` 重报；注册失败时 `_pendingToken` 保留，下次 start/reconcile 补登。
- 点击岛跳回原会话的冷启动解析（spec 要求冷启动后能用持久化映射或经授权的 Host 查询解析到原会话——未逐项核对实现状态）
- 无有效活动绑定时转普通 APNs 提醒兜底（spec 要求，未逐项核对实现状态）
- 浏览空闲会话时保留当前运行卡（A 运行时看空闲 B，B 查询失败/迟到均保留 A——spec 要求，未逐项核对实现状态）
- Widget 文案双语（按系统语言切——未逐项核对实现状态）

**2026-12-07 漏跟踪修复尝试 → 已回退（代码回到 dccd7d0 基线）**

当日按与 Server 方（xagent）对齐的范围做了两处改动并一度验证通过：删 `_maybeStart` 的早退行 `if (notifier.currentSessionId == sessionId) return`（第二轮漏跟踪修复），并给建卡/token 注册补 `[LiveActivity]` 取证日志（Dart 6 条 + Swift 4 条，含把 `.catchError((_) {})` 静默吞错改为可见）。`dart analyze` 干净、tracker 相关 7 个用例通过。但用户真机反馈：**原问题未解决，且出现新症状——「老是找不到对应 harness 启动对话」**（推断是删早退行后 provider 每次重发都无条件走 `start()`，tracker 在 stop/rebuild/reconcile 间抖动、对 Host 反复 track/untrack 所致，未验证）。用户要求回退，三文件已 `git checkout HEAD --` 还原：早退行回到 `host_live_activity_state.dart:202`，所有 `[LiveActivity]` 日志零残留，`.catchError((_) {})` 恢复原样。
- 现状：漏跟踪缺陷仍在（早退行的存在正是第二轮订阅不建立的原因，方向对、但无条件放行是错的修法）；token 链路断点仍未定位（需要日志，但日志不能和修复合在一个包里一起上）。
- 教训（本次 over-claim 后收回）：把「删除一行」当作修复、又在没真机验证的前提下宣告方向正确，是这次引入新 bug 的根因。修复与取证必须分开提交——先只加日志、真机拿到逐轮记录确认断点，再设计只针对断点的修法。
- 横幅链路（设备 token）不受本次回退影响，`dccd7d0` 已接通，Server 确认收到注册。
- 下一步：与用户确认「找不到 harness 启动对话」的具体触发场景，再决定日志先行还是修法先行。

**2026-12-07 真机取证确认根因 → 针对性修复（含临时探针，待真机最终确认）**

上一段回退的是「盲删一行」的修法；这次是先拿真机取证、确认两个根因，再做只针对根因的修复。两个根因（均有设备/Server 记录支撑，非推断）：
1. **同一会话第二轮被旧 sessionId 早退拦截**：`_maybeStart` 的 `if (notifier.currentSessionId == sessionId) return` 在首轮成功后，同会话再触发时直接 return，`start()`/track 从不发出，订阅建不起来。真机日志复现出 `skip.same-session`。
2. **活动 token 没从 Swift 到 Dart**：系统为该轮记录了推送 token（`liveactivitiesd.sql` 可查到），但 Dart 侧没有 `token.dart` / `register.begin`，订阅从未上报。断点集中在 Swift 交付 token → 转发 Dart 这一段。

**修复**（工作区，逐个核过、连贯成套）：
- `_maybeStart`（`host_live_activity_state.dart:279`）：早退改条件判断——同会话不再裸 return，落到 `start()` 的 reuse 路径（`:89` → `await tracker.reconcile`），按 runRef 换卡；异会话才走 peek 粘性换卡。`reconcile` 现在 `await` 并处理返回后的 stop（不再 `unawaited` 丢结果）。
- bridge（`:196`）：加 `schedule` 串行化，running 边沿与连接重建不并发打 track，generation 防重复排队。
- Swift `attachTokenStream`（`SystemActivityRunner.swift:38`）：任务加 `@MainActor`（Flutter 事件 sink 必须在主线程调，后台线程调会被静默丢——**这是 token 丢失最可能的真凶，推断、待真机证实**）；先同步读 `activity.pushToken`（`:46`）再挂 `pushTokenUpdates` 流，补「流未起、token 已交」的窗口；`lastToken != token` 去重。
- `DshGoChannels.swift`：`trackedTokenRun` 门控丢旧轮 token；`pendingLiveToken` 暂存（token 早于 Dart 订阅到达时不丢，`hostLive`/重新 onListen 时补发）；`ackLiveToken`（注册成功清暂存）。
- Dart `_listenTokens`（`host_live_activity.dart:289`）：换轮取消重订 → 单一持久监听 + 按 runRef 过滤，消除丢事件窗口；`_registerPendingToken`（`:304`）：fire-and-forget → 串行循环（成功清、失败等 reconcile）。
- **临时探针**（生命周期：真机确认根因后的下一个 commit 移除，代码内已标注）：`_liveTrace`/`[LA-DBG]`（track/card/token.native/token.dart/register.begin/ok/failed 逐跳）、`XAGENT_LIVE_TRACE` 编译条件（`Debug.xcconfig`）。

**验证**：`xcrun swiftc -frontend -parse SystemActivityRunner.swift -D XAGENT_LIVE_TRACE` 通过；`dart analyze` 四个 Dart 文件无 error；`flutter test host_live_activity_test.dart live_activity_track_test.dart` 7/7 过。

**未验证项（诚实标注）**：`@MainActor` 是 token 丢失的真凶——**推断**，需真机跑一轮确认 `token.native → token.dart → register.ok` 全链。七轮现场（12-06）能否逐轮归因，仍需设备日志。截图的「运行中」已被纠正为后续创建的本地宠物卡（runRef=`host|sid|sinceMs`），不是 Host 卡卡住，属另一条链路。

**下一步**：真机同一对话连跑两轮、第二轮出运行态后锁屏，按 `[LA-DBG]` 逐跳对照候选会话/track/卡片/token.native/token.dart/register。全链通则移除探针、正式提交；仍有断点则按缺失的那一跳继续定位。
