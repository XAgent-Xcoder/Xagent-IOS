# iOS 客户端架构

[产品与系统图](../README.md#系统架构) · [开发流程](development.md) · [验收](../TODO.md)

手机负责展示、用户操作、缓存和系统集成。工作电脑持有工作区与会话。Xagent 账号连接、SSH 直连和历史 Orca 通道有不同的授权与创建流程，不能交叉复用凭据。

| 入口 | 负责内容 | 排查方向 |
| --- | --- | --- |
| [Flutter 状态](../app/lib/state/) | 登录、主机选择、工作区、会话列表与本地 SQLite 持久化（[IOS-ADR-002](decisions/IOS-ADR-002.md)） | 当前账号、Host、连接代次与本地库隔离 |
| [Dart 客户端](../packages/dsh_client/lib/src/) | 会话 RPC、事件与恢复 | 请求错误、游标与重复输入 |
| [远程传输](../packages/dsh_remote/lib/src/) | 远程服务、连接与通道 | 服务地址、路径协商、重连 |
| [Runner](../app/ios/Runner/) | 原生授权与通知桥 | 生命周期、回调和签名 |
| [Widget](../app/ios/LiveActivityWidget/) | 锁屏和灵动岛 | 轮次绑定、状态和终态展示 |

## 登录排查

1. 设备发起浏览器授权，客户端保存本次领取凭据和 verifier。登录网页、设备兑换和主机上线是三个观察点。
2. [原生授权桥](../app/ios/Runner/DshGoChannels.swift)使用 `xagent` 回调方案。检查 [Info.plist](../app/ios/Runner/Info.plist) 与实际安装包的注册。不能把任意 HTTPS 导航当授权结束。
3. 网页通过 POST 完成绑定，App 轮询并兑换设备凭据。网页已成功而设备未上线时，分别核对取消、过期、撤销和身份不匹配。只记录错误分类，不记录完整登录 URL 或凭据。
4. 参考提交 `b3c4fbf` 的已登出身份重建路径。不要用清空全部缓存替代定位。真机复验见 [IOS-BUG-001](tasks.md#ios-bug-001)。

进入工作区后按[会话契约](managed-agent-mobile.md)处理创建与续接。前台恢复与后台系统通知分别参见[连接](connection.md)和[实时活动](live-activity.md)。
