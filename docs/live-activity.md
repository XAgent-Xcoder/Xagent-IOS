# 普通通知与实时活动

| 观察点 | 设备横幅 | 锁屏与灵动岛 |
| --- | --- | --- |
| 登记 | 设备推送令牌和偏好 | 轮次授权及当前活动的独立令牌 |
| 排查 | [通知通道](../app/lib/notify/notify_channel.dart) | [活动状态](../app/lib/state/host_live_activity_state.dart)、[原生执行器](../app/ios/Runner/SystemActivityRunner.swift) |
| 验收 | 点击后回原会话、检查重复提醒 | 锁屏时状态推进、终态和轮次隔离 |

[跟踪入口](../app/lib/notify/host_live_activity.dart)优先请求 `liveActivity/track`，兼容旧 Host 的 `managedAgent/trackLiveActivity`。分别记录 Host 版本和实际方法。按 runRef 区分轮次，同轮用 revision 判断新旧。收到横幅只证明普通通知路径有结果。

## 真机复验

1. 用实际签名环境匹配的推送配置。前台创建活动后锁屏。逐个验证 DSH、Claude Code 和 Codex。
2. 电脑触发审批，观察等待审批。批准后应回到运行中。提问单独验证。完成后检查展示窗口，点击回到对应主机及会话。
3. 同会话立即开始第二轮，旧终态不能覆盖新轮。交替使用本地活动和 Host 活动，确认不会互相覆盖或遗留。对应 L6–L11。
4. 前台、后台、冷启动分别点击通知。核对重复横幅和目标会话，对应 N4、N5。L14 临时调试标记与工程签名在发版前核查。
5. 失败时按 Host 上报、服务端登记与投递、设备接收、Widget 渲染逐段记录。仅保留脱敏错误码。见[旧问题编号](archive.md)与[当前验收](../TODO.md#ios-task-003)。

在 app 下选择 `flutter test test/notify/live_activity_track_test.dart` 和 `flutter test test/notify/host_live_activity_test.dart`。模拟器与逻辑测试不覆盖真实 APNs 投递。
