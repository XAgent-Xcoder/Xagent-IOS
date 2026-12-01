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
