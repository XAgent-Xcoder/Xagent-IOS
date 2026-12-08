# Xagent Host 与服务端交接：iPhone 后台任务状态

目标仓库为 Xagent，建议归档于 docs/design/ios-live-activity.md。本文是待实施方案。配套设计见相邻 Xagent-IOS 仓库 docs/fork/2026-11-23-ios-移动端连接与同步增强-design.md 第五节。

## 用户场景

用户在手机发起或查看一轮正在运行的任务，随后锁屏。电脑上的 Claude Code 或 Codex 请求权限时，锁屏和灵动岛显示“待审批”。从电脑批准后恢复“运行中”，结束后显示结果。首版由 iOS 在前台创建 Live Activity。电脑独立发起任务时远程新建卡片留待后续。

## Host 插件

1. 先沿 packages/plugin/src/managed-agents/runtime.ts、claude-adapter.ts、codex-adapter.ts 和 questions.ts 核对两个 harness 的真实事件。原生 dsh 的真实事件来自 Gateway 的 $events 流；tui-event-source.ts 只探测 ready 帧。首版覆盖 managed Claude Code 和 Codex。记录各模式能可靠识别哪些转换；缺事件的模式应明确标明。尤其检查手机断开后事件源是否继续工作。
2. 为每轮执行分配稳定、不透明的 runRef，建立与本机 host、会话、轮次的映射。向经既有归属校验的 iOS 客户端提供 runRef。一个会话的下一轮获得新的标识。子任务事件归并时，以本轮仍待处理的请求集合决定状态。
3. 在 Host 确认状态变化时上报下表事件。每轮维护递增 revision、最新状态及发生时间。离线时保存最新待发送状态，重连后重试，重复上报应幂等。保持事件采集独立于手机的 session/follow 或 WebRTC 订阅。

| 活动状态 | Managed Claude Code | Managed Codex | 原生 dsh |
| --- | --- | --- | --- |
| running | 本轮 turn-started | turn/started | 未验证 |
| waiting_approval | 本轮未决 approval | 本轮未决 approval | 未验证 |
| waiting_input | 本轮有 question 且无待审批项 | 同左 | 未验证 |
| running（恢复） | 最后一项已确认处理且本轮仍在执行 | 同左，响应发送失败时需核对真实状态 | 未验证 |
| done / failed | result 在 claude-adapter.ts 按 is_error 投影，须用真实结果核验取消场景 | turn/completed 对应已确认完成或失败 | 未验证 |
| stopped | 当前缺可靠信号，需验证所用 SDK 的中断结果 | turn.status 为 interrupted | 未验证 |

以上是代码事件覆盖，真机链路待验收。取消请求只记录本轮取消意图；确认中断后才发 stopped。若只确认结束且原因不明，双方应先冻结通用“已结束”的协议表示，避免误报成功。终态优先于清理未决请求引发的变化；Map 删除不能单独证明任务已恢复。

令牌输出和计时跳秒不产生推送。Host 掉线只说明状态可能过期，不应生成失败或完成事件。

## Server 与 iOS 协议

优先评估将推送模块加入 apps/server。检查 src/server.ts、gateway.ts、store.ts、config.ts 的路由、身份、持久化和配置接入点。以下为拟新增操作，先与 iOS Agent 冻结字段、状态枚举、时间单位和样例，再实现双方。保持现有加密会话和 relay 协议兼容。

| 操作 | 调用方 | 内容与校验 |
| --- | --- | --- |
| 注册／轮换活动 | iOS → Server | hostDeviceId、runRef、activityId、活动专用 push token。校验设备身份、Host 归属及本轮订阅授权。环境按签名构建和服务端部署配置匹配。替换旧 token 后补发最新状态 |
| 上报状态 | Host → Server | runRef、revision、state、occurredAt。身份取自已认证 Host，只接受其拥有的任务；原子保存较新版本。允许先收到状态再注册活动 |
| 结束订阅 | iOS／Server | 用户关闭活动、解绑设备或 APNs 报告 token 失效时停发。设备解绑同时撤销该设备全部绑定，避免重试队列继续发出 |

建议由 Host 在已有会话访问校验通过后，向 Server 登记限于 hostDeviceId、runRef 和具体 iOS deviceId 的订阅许可。Server 从设备认证上下文确定调用者，检查归属、撤销状态、runRef 所属 Host 和许可。客户端传入的 hostDeviceId 只用于定位。覆盖同账号另一设备无许可、跨 Host 替换 runRef、解绑后重试三种拒绝用例。

服务端将状态分发给匹配且有效的订阅。推送仅含通用枚举、必要时间和不透明标识。会话标题、命令、路径、问题和回答留在加密业务通道。禁止记录原始 token 和密钥。

## APNs 投递

- iOS 负责前台创建活动、观察 pushTokenUpdates、注册和轮换 token、点击后恢复会话。普通通知的 device token 与活动 token 分开存储。
- Server 使用服务端密钥调用 APNs，开发与生产隔离。使用 liveactivity 推送类型及 <主应用 Bundle ID>.push-type.liveactivity 主题。aps 包含 Unix 秒 timestamp、event 和与 Swift ContentState 完全一致的 content-state。按任务串行发送，合并过时事件，重试前再次比对 revision，覆盖同秒连续转换。
- 建议完成时先发送显示终态的 update，再由可恢复的延迟任务发送 end 并携带最终状态。与 iOS 约定展示窗口、stale-date 和过期文案。只在状态有变化时推送，App 回到前台以 Host 真实状态校正。
- 按 APNs 响应分别处理接受、永久失败和可重试失败。对限流／临时故障退避重试，失效 token 仅撤销对应绑定。记录脱敏关联标识、revision、APNs 响应及错误类别。

## 交付顺序与验收

1. 先提交共享协议样例及两个 harness 的事件映射，再实现 Host 与 Server。服务端用模拟发送器验证乱序、重复、token 注册滞后、轮换、解绑、跨账号订阅拒绝，以及两轮任务并行。遵循 Xagent 仓库的测试资源约定。
2. 在联调环境部署带推送模块的 Server，配置相应 APNs 凭据，更新测试电脑上的 Host 插件，与带 Widget Extension 的 iOS 构建联调。旧客户端和旧插件应能继续正常使用既有会话。
3. 分别用 Claude Code 和 Codex 在真机执行：手机发起任务 → 锁屏 → 电脑触发审批 → 电脑批准 → 继续执行 → 完成；另测待回答、失败、点岛定位及漏推后回前台恢复。分别记录 Host 事件、APNs 接受结果、真机显示结果。
4. 发布记录标明 Server 版本、插件版本、iOS 构建及实际通过的场景。推送模块应可独立停用，不影响对话和审批。生产发布按仓库现行流程单独执行。

Apple 协议参考：[Starting and updating Live Activities with ActivityKit push notifications](https://developer.apple.com/documentation/activitykit/starting-and-updating-live-activities-with-activitykit-push-notifications)。

协议冻结时同步 docs/protocol.md 和共享类型。若在 apps/server 实现，作为可选 APNs 投递模块，默认可无凭据运行既有服务；同步 docs/server.md、apps/server/README.md、apps/server/README.zh.md 的配置、能力及验证边界。正式部署另行安排。

## 2026-11-30 问题记录：锁屏后连接暂停与 CallKit 编译失败

提交 `de4a783` 尝试在 App 进入后台时上报一通模拟外呼，目的是让手机继续通过 WebSocket／WebRTC 接收电脑上的聊天内容和执行日志，减少解锁后的重连等待。该实现目前阻塞 Runner 编译，后台连接效果未经真机验证。

**复现与定位**　使用 Xcode 26.6 和 iOS Simulator 26.5 SDK 对 `VoIPKeepAlive.swift` 做 Swift 类型检查，可复现 Xcode 中的一组红错。配置阶段引用了 SDK 中不存在的 `supportedReasonForReset` 和 `maximumActiveCalls`，结束通话时调用了不存在的 `endCalls`，代理还缺少必需的 `providerDidReset(_:)`。后续枚举类型推断错误由这些无效调用引起。[对应实现](../../app/ios/Runner/VoIPKeepAlive.swift)

| 用户场景 | 影响与待验收项 |
| --- | --- |
| 锁屏查看待审批、恢复运行和完成状态 | 已建卡、活动 token 注册成功且 Server 配好 APNs 后，由 Host 上报、Server 推送、系统更新灵动岛。此路径独立于手机的聊天连接。真机锁屏后从电脑触发审批、批准并完成任务，依次记录 Host 状态、APNs 接受结果和同一张卡的实际显示。 |
| 解锁后继续看原会话 | App 挂起期间，实时文字和日志可能暂停。真机验收时让电脑在锁屏期间继续输出，解锁后核对手机能否自动重连原会话并补齐消息，检查有无遗漏或重复。 |
| 锁屏时每条回复都弹通知 | 这是普通远程通知的需求。仅靠手机收到实时消息后生成本地提醒，在挂起期间可能错过；活动 token 注册成功只能证明灵动岛的推送地址已登记。 |

**建议处置（待实施）**　撤除本次模拟外呼保活实现及其专属接线，包括 Runner 的源文件和工程引用、AppDelegate 的前后台调用、Info.plist 中为它添加的 `voip` 项。保留现有前台重连、ActivityKit 和 APNs 链路。撤除后先重新构建 Runner，再分别验收锁屏状态更新与解锁后消息补齐。

## 2026-12-07 灵动岛漏订阅静态复核

**结论**　同一会话的新一轮可以在 track RPC 前被旧 sessionId 拦截。原生建卡也存在提前返回成功的路径。两者均已从代码确认，是否命中现场尚待真机验证。

**证据**　执行 `rg -n 'currentSessionId|_startedSessionId|_maybeStart|reconcile' app/lib/state/host_live_activity_state.dart`，可见 running 变回 false 时 bridge 直接返回，同会话下次触发时在 controller.start 前返回。执行 `nl -ba app/ios/Runner/SystemActivityRunner.swift`，可见 request 将 Activity.request 放入 Task 后直接返回 true。执行 `nl -ba app/lib/notify/host_live_activity.dart`，可见 register 失败静默保留 pending，解除跟踪会清除它。

**未验证项**　现场七轮计数来自 Server 摘要，缺每轮设备记录。APNs 接受与设备展示需分别验收。

**下一步**　同一前台会话连续跑两轮，按轮核对 track；对卡住的一轮按 runRef 与 activityId 关联真实建卡结果、token 交付、Dart 接收、注册请求与 Server 响应。仅记录标识及结果，不输出 token。

### 2026-12-07 同会话入口复现与真机取证

**结论**　当前工作树中，首次成功记录 sessionId 后，同会话第二次进入 _maybeStart 会直接跳过。已复现这个分支，七轮现场记录尚不能逐轮归因。原生 DSH 的 Host 发现逻辑与 Claude/Codex 走不同路径。

**证据**　临时 Dart 驱动直接取当前文件的 _maybeStart 函数体，模拟前台 relay 连接和已记录首次成功的 controller，连续两次传同一 sessionId。用 dart --old_gen_heap_size=128 --no-background-compilation 执行，输出 skip.same-session 和 controller.start calls=1。仅针对入口分支，未模拟 RPC 或 ActivityKit。dart analyze lib/state/host_live_activity_state.dart 无问题，swiftc -frontend -parse 对两份改动的 Swift 源文件通过。对照 Xagent 协议构造器和 Runner 的 LiveContentState，三个字段一致。

**未验证项**　devicectl list devices --timeout 5 未能连接 CoreDeviceService。本次没有七轮的设备日志，无法判断 17:03 停在哪一步。

**下一步**　Xcode Debug 真机在同一对话完成两轮，第二轮出现运行态后锁屏，按 [LA-DBG] 对照候选会话、track、卡片类型/创建结果、原生 token、Dart 接收、注册结果。此诊断不更改控制流，探针随根据设备证据修复根因的提交移除。

### 锁屏审批样本（12-07）

**结论**　截图对应 Widget 的锁屏 Live Activity。两次 track.ok 属于不同 runRef，第二轮返回 waiting_approval rev=2。未获得同一活动的 token 注册及 APNs 送达证据。MANAGED_TURN_NOT_ACTIVE 后再次 skip.same-session，符合 tracker 已解除但 controller 仍保留会话标记的代码路径。

**证据**　检查 Debug-iphonesimulator 与已安装模拟器 Runner.debug.dylib 的二进制字符串，能找到 LiveActivity request failed，找不到原生 card.created / token.native 探针；日志缺行不能用来判断系统没有建卡。给 Runner 的 Debug.xcconfig 添加专属 Swift 条件 XAGENT_LIVE_TRACE；swiftc -frontend -parse -D XAGENT_LIVE_TRACE 通过。未修改跟踪逻辑。

**未验证项**　模拟器服务在当前环境拒绝连接，未重装。没有该轮 Server 绑定、审批 revision 投递结果或真实 iPhone 上的复现。

**下一步**　Server 按 badb7565-514f-4008-98c0-67883e8d9329 查 rev=2、设备活动绑定、liveactivity 投递和独立审批横幅投递。若需手机复现，用新 Debug 构建核对 card 与 token 标记。

### 同一轮 Server 回查（用户提供）

**结论**　badb7565 轮有订阅许可，结束后 9 分钟查询时无活动绑定。结合正常保留约一小时，审批时无可用绑定是首要解释。无法从当前快照重建完整历史。

**证据**　手机 track.ok 读到 waiting_approval rev=2；Server 保存 done rev=6。18:24:04 至 18:24:40 间隔 36 秒；Server 无 rev=2 独立收件时间。完成横幅有 APNs 接受记录，审批横幅无独立回执。

**未验证项**　活动未建、token 未转发、注册被拒、已绑定再解绑均需逐轮证据。普通横幅的最后结果不证明之前审批横幅曾投递或显示。

**下一步**　真机重编 Debug，用一轮需要工具审批的任务关联 card、token.native、token.dart、register 结果；若注册成功但绑定消失，再查 end 或失效清理。

### 复核截图上的活动归属（12-07）

**结论**　02:26 截图所在的模拟器有一张同会话的本地运行卡。该卡 02:25:12 创建，晚于审批任务结束；它的 runRef 严格等于 host、sessionId、sinceMs 拼接的本地值。截图无法证明审批任务的 Host 卡当时仍在显示 running。

**证据**　用 sqlite3 只读查询 liveactivitiesd.sql 的 Activities 表，按 Runner bundle ID 取 request/payload，解码 attributesData 与 contentState。活动 CA3AFEE2 的 sessionId 对应现场会话，内容为 running rev=10。只读解压同期系统 trace，另一活动 FE1EED3D 的属性与内容分别为 233、68 字节，与该会话替换为 Host UUID、状态 waiting_approval 后的序列化长度吻合；系统将此活动标记为 ended。原始属性未取到，长度仅为旁证。日志含第二次 skip.same-session，没有 token.dart 或 register.begin。

**未验证项**　系统为活动记录 APNs token 信息不能证明 App 的 pushTokenUpdates 迭代器收到值。现存日志不能区分 Swift 未收到、回调未转发和切换监听时丢失。

**下一步**　据同一活动 ID 核对 Debug 原生回调与 Dart 接收；同会话触发被旧 sessionId 拦截、解除跟踪后恢复本地卡须分别验收。

### 真机后台停在运行中，按活动 ID 复核（12-07）

**结论**　按服务端反馈，69D69911… 的终态展示推送已被 APNs 接受。当前源码两端字段吻合，尚未定位设备上停住的具体原因。

**证据**　用 `rg -n 'buildLiveActivityAps|pushInFlight' ../Xagent/apps/server/src` 核对了成功后推进版本、跳过中间版本及独立延时 end 的实现。用 `head -12 app/ios/Runner/LiveActivityModel.swift` 对照服务端编码，三字段为 String、Int、Int。Widget 紧凑态显示状态，最小态仅显示 X。服务端以 occurredAt 的整秒值生成 aps.timestamp，终态 update 和延时 end 共用该值。

**未验证项**　未读取生产回执或本轮真机日志。屏幕上究竟是哪张卡、系统收到并应用的最后一条更新、476d4604… 是否属于同一轮，均待确认。

**下一步**　同一次复现对齐 activityId、runRef、服务端 aps.timestamp/event/state 和手机 liveactivitiesd 时间线；分别判断旧卡缺终态、推送未到或更新被忽略。

### 更正测试设备并核对模拟器活动记录（12-07）

**结论**　用户确认观察设备为模拟器，长岛一直显示「运行中」。模拟器同一会话确实留有一条本地 running 记录，另外两条 Host 活动的系统状态都为 done。

**证据**　对四个模拟器的 liveactivitiesd.sql 以 sqlite mode=ro 查询 Activities，三库为空。解码另一库的 request.attributesData 与 payload.contentState：2CB68C6B… 的 runRef 等于 host|sessionId|sinceMs，running rev=2；B8F958CE… 对应 6b05c8c5…，done rev=2；9E632C25… 对应 59c7235e…，done rev=4。上节两张候选卡均未出现在当前记录中。

**未验证项**　数据库未记录用户当时看到哪个活动。尚未确认本地卡残留的具体代码路径或其是否仍在岛上展示。

**下一步**　追同会话本地卡切换到 Host 卡时旧 activityId 的 end 调用、系统结束结果与进程重启后的接管逻辑。

### 孤岛"运行中"归属确认（12-07，用户反馈：无任何任务岛仍挂运行中）

**结论**　用户岛上持续的"运行中"即上文解码出的本地宠物卡（runRef=host|sessionId|sinceMs，running rev=2），不是 Host 任务卡。两张 Host 任务卡的系统记录均已 done，灵动岛推送链路工作正常。本地卡的结束只发生在回前台校正（LiveActivityManager.reconcileOnForeground），后台无终态时它一直存活，直到前台校正或系统时限。

**未验证项**　用户未手动结束该卡确认岛上展示的归属（推断基于 runRef 拼法 + 系统记录，非直接看到）。

**下一步**　用户长按结束该 running 卡后观察岛面是否只剩 done 卡；若要根治，本地卡结束判断需从"回前台"前移到"该会话的 Host 终态到达时"（applyLivePush 拦截 hostTracked 同会话本地推送的缝隙：跟踪开始前已建的本地卡、或 sinceMs 不同导致 runRef 不匹配的本地卡不受拦截）。

### 隔离测试：kill 一期宠物卡触发（12-07，用户裁定）

**结论**　为隔离测试 Host 任务卡，暂时停掉一期宠物卡的建卡触发。kill 点选在 `liveActivityBridgeProvider`（让桥不再调 `channel.live()`），**不能**选在 `livePushProvider` 的正常关闭（`enabled=false` / `activity=null`）——一期卡与二期 Host 卡共用 `LiveActivityManager` 的同一个 `currentRunRef`，正常关闭会让 `planLiveActivity` 走 `.end` / `noPetState` 分支，把当时正显示的 Host 任务卡一并 end 掉，误杀被测对象。直接不推送则 `noPetState` 保持 false、`pending` 保持 nil，`reconcileOnForeground` 对 Host 卡无本地路径副作用，也不再新建宠物卡。App 内宠物叠层动画是独立链路，不受影响。

**改动**　`app/lib/state/live_activity_state.dart` 的 `liveActivityBridgeProvider`：listener 回调 early-return，`channel.live(next)` 调用注释保留。`dart analyze` 无问题。

**生命周期**　临时测试脚手架，测完移除 early-return、恢复推送（代码内已标注）。移除前不要做其它灵动岛改动，避免与恢复混淆。

**未验证项**　真机验证"无宠物卡干扰后，Host 任务卡的运行态→终态是否正常显示在岛面"。

### 灵动岛停在 running 的收口：断点在 Host 未上报终态（12-07，方案裁定）

**结论**　iOS 侧与 Server 侧均排除，断点在 Host → Server 的"状态上报"：任务完成后 Host 没向 Server 发终态，Server 只有 running、没东西推灵动岛。iOS 真机日志 track.ok → token.dart → register.ok 三跳全绿（卡建成、token 交付、Server 确认绑定 activityId C03B35B7…/runRef 59537c1f…），证明推送链路在 Server 侧已就绪；Server 自述"没收到 Host 的任务完成上报"，故无法推终态。APNs 灵动岛推送直进 ActivityKit、不经 App，"Server 推没推终态/state 是什么"手机端日志不可见，需 Server 侧记录对账。

**同因确认**　孤儿卡 476d4604（Server 侧停在 running 09:19 后再无上报）与本卡同一 Host 缺陷：一轮结束或换新 runRef 时没补发终态上报。不是两个 bug。

**归属**　Host 侧，不在本仓库（Xagent 仓库 packages/plugin 那条 managedAgent 链）。iOS 不动代码。

**未验证项（被动隐患，暂不修）**　Widget 对不在冻结 7 态词汇表的 state 字符串会静默回退渲染成"运行中"。若 Host 补了终态上报但词汇不对，岛仍看着没变。等 Host 修好真机验一轮后若又停在 running，再评估在 Host 或 iOS 加词汇归一。当前先修 Host。

**下一步**　把"任务终态时补发上报状态（runRef 59537c1f…/activityId C03B35B7…）+ 孤儿卡 476d4604 同因"转给 Host 方。Host 修复后真机重测：岛应从 running 翻到终态。iOS 侧 kill 一期宠物卡的隔离改动与 [LA-DBG] 探针仍待真机通过后移除。

### 查看后结束终态卡（12-07，用户裁定）

**结论**　任务终态后卡一直占着灵动岛，是协议 §4"展示窗口"设计的副作用：卡的消失只依赖 Server 的延迟 end 推送，App 侧 untrackHost 明确不 end 卡。用户裁定：点灵动岛进 App、或已在 App 内看着该会话时，立即结束终态卡。已在 iOS 侧实现"查看后结束"。

**改动**　Swift 侧 ActivityRunner 协议加 currentState（SystemActivityRunner 实现为 activity?.contentState.state；FakeRunner 为 updates.last?.state）；LiveActivityManager 加 cardState() 与 dismissCard()（end 当前卡 + 清跟踪）；DshGoChannels 加 cardState（返回卡当前状态）与 dismissLiveCard（调 dismissCard）两个 channel case。Dart 侧 NotifyChannel 加 cardState() / dismissLiveCard()；hostLiveActivityBridgeProvider 监听 viewedChatProvider（= 前台 && 聊天页 && 当前会话，覆盖点岛深链与点横幅两个落点），当所看会话正是被跟踪的会话时，读 Swift 侧卡状态，是终态（done/failed/stopped/ended）就 dismissLiveCard。终态判断以系统侧真实卡状态为准，不用 Dart 的 _activeTerminal（任务后台完成时该标志过期）。异步读状态后复核仍在看同一会话，防止期间切走误 end 新卡。

**验证**　dart analyze 两文件 No issues；LiveActivityManager.swift + LiveActivityModel.swift 联合 swiftc -parse 通过。dismissCard 的行为回归只进 Xcode RunnerTests（新增协议要求补 FakeRunner.currentState，保证测试编译），未经测试。真机验证：跑一个任务到完成 → 不点任何东西等 Server 延迟 end（基线行为）→ 再跑一个任务到完成、点灵动岛进来 → 卡应立即消失。

**横幅留存问题（微信语义，已修，12-07）**　退后台收到的 Server APNs 终态横幅看完不消失。先前我判断"主因可能在 Server 没设 threadIdentifier"，被用户纠正——微信打开 App 后通知栏清空就是纯 App 侧行为，iOS 给 App 全权清自己已交付的通知。根因是 App 侧清理走 `_seen→cancelGroup`，按 threadIdentifier 匹配，只清得掉本地横幅；Server 远程横幅没我们的 group，匹配不到。修法：`notify_state.dart` 的 `appForegroundProvider` 监听里，回前台时 `cancelAll()`（Swift 的 removeAllDeliveredNotifications，按 App 清，不依赖 threadIdentifier）。点通知/点灵动岛进来都回前台，这一句覆盖两条路径。`flutter test notify_state_test.dart` 20/20 过。审批等未处理项在 App 内会话里仍可见可操作，通知栏留存只是冗余。

### 已完成卡固定住 + 新一轮旧终态卡不撤（12-07，iOS 修复）

**结论**　两个现象一个根源族：判断"该不该收掉这张卡"依赖 Dart 跟踪表（currentSessionId），而它会在任务终态后 reconcile 报 TURN_NOT_ACTIVE 时被清成 null，导致"点岛进来看着已完成会话"的 dismiss 条件永远不成立、卡挂着；同一会话开新一轮时，旧的终态卡也不撤，等新卡建出来才换。修法是**把判断和结束移到 Swift 侧原子完成**，读卡自身的系统状态 + attributes.sessionId（卡还在系统里这两个值就在），不再读 Dart 跟踪表。

**改动**　Swift：ActivityRunner 协议加 currentSessionId（SystemActivityRunner 实现为 activity?.attributes.sessionId；FakeRunner 补 currentSessionId + createdContent，request 时记初始 content、end 时清掉，否则首帧即终态的卡读不到状态）；LiveActivityManager 的 dismissCard() 改成 dismissCardIfTerminal(_ sessionId:)，按卡自身 sessionId 与 currentState 判断再 end；DshGoChannels 的 cardState / dismissLiveCard 两个 case 合并成 dismissLiveCardIfTerminal（带 sessionId 参数）。Dart：NotifyChannel 删 cardState()、dismissLiveCard() 改成 dismissLiveCardIfTerminal(sessionId)；hostLiveActivityBridgeProvider 的两处监听简化——viewedChatProvider 直接调 dismissLiveCardIfTerminal(viewed.sessionId)（不再三段式读卡状态→判断→结束，消除读和结束之间的竞态），currentRunningRelayProvider 在建卡前先 dismiss 该会话的旧终态卡（新一轮撤掉上一轮的"已完成"）。

**验证**　dart analyze 两文件无问题；无残留旧符号引用；LiveActivityManager.swift + LiveActivityModel.swift 联合 swiftc -parse 通过；SystemActivityRunner.swift 单独 parse 通过；flutter test host_live_activity_test.dart live_activity_track_test.dart 7/7 过。dismissCardIfTerminal 的行为回归（FakeRunner 改了 currentState/currentSessionId 实现）只进 Xcode RunnerTests，未经测试。真机验证：跑任务到完成 → 点灵动岛进来 → 卡应立即消失；同一会话发第二轮 → 旧的"已完成"卡在新卡出现前就被撤掉。

**未覆盖（审批中卡住、重进 App 才纠正）**　Host 没把"审批中→运行中"的轮内状态转换上报给 Server，iOS 重进 App 用本地 track 校正才恢复。与"不报终态"同源，判 Host 的账，不在本仓库。
