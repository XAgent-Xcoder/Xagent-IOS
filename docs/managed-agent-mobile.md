# iOS 托管 Agent 会话

[系统边界](architecture.md) · [联调任务](../TODO.md#ios-task-005)

区分 DSH 原生会话、Xagent 托管会话和旧 Orca 直连。这里只描述前两者。新建与续接必须使用当前账号、主机和工作区的真实能力。

## 协议契约

- `managedAgent/agents` 返回 `items`，每项含 `id/name/icon/agentId/registered/availability/capabilities`；旧 `available` 只表示已注册，不能解释成 CLI 已安装或鉴权成功。`availability: unverified` 表示实际可运行性在启动时确认。
- `managedAgent/create` 传 `workspaceId/agentId/operationId`。工作区必须来自当前 Host；同一创建请求重试复用 operationId，避免断线重复创建。
- 原生 DSH 新建仍调用 `session/create`。旧插件不支持发现时应保留 DSH 功能，不把网络错误伪装为空 Agent 列表。
- 会话身份只认 `projections.values.managedAgent.agentId`，不能根据模型名字或标题猜测。列表和 follow 快照都应携带该投影。
- 托管会话读取自己的 `session/modelCatalog`；模型和推理强度取电脑实际返回目录，不硬编码模型名。监听 `llm/models-updated` 清理缓存；不改变原生 DSH 全局目录语义。
- 聊天、审批、历史、标题事件沿用 `session/*` 与 `$events`；模型摘要标题由插件生成，手机显示和同步。
- 重命名、归档和恢复按会话能力使用现有接口。归档可恢复，不是永久删除。

## 能力边界与界面

能力字段按插件实际实现读取：`textPrompts/imagePrompts/fileAttachments/steering/queueWhileBusy/modelSelection/reasoningEffort/rename/archive/unarchive/pin/move/fork/rewind/compact/threadGoal/contextUsage`。
未声明的高级能力不启用；能力字段缺失的旧插件只使用已确认的兼容基础流程。

排队、附件和模型选择分别检查 Host 声明及 iOS 实际入口。未声明或不兼容时明确提示，不能静默吞掉输入。

## iOS 新对话首页与 Agent 选择

侧栏、侧栏文件夹和聊天页右上角的「新对话」都进入同一张空白首页。首页的 Agent 按钮打开选择面板，DSH 与主机已注册的托管 Agent 使用相同的选项样式。工作区在首页选择，文件夹入口继续保留首条消息的本地文件夹归属。

选择 Claude Code 或 Codex 后，手机按当前主机、工作区和 Agent 调用 `managedAgent/create` 准备空会话。界面仍停在首页，右上角通过该会话的 `session/modelCatalog` 读取主机实际支持的模型与推理强度。切换工作区或 Agent 后使用新选择对应的目录。连接恢复或重试同一创建请求沿用 operationId。

首条消息复用准备好的 sessionId。用户显式选择模型时，先等待 `session/selectModel` 成功，再发送消息；失败时保留输入。主机按是否已有用户消息标记 blank，手机历史列表沿用已有过滤规则。原生 DSH 继续使用自己的目录和新建流程。

## 回归检查

在 app 下执行 `flutter test test/chat/managed_agent_creation_test.dart`，再进行手机与电脑的同会话验证。历史实现记录见[原文索引](archive.md)。
