# 连接和会话恢复

## 从回前台到会话追平

[连接控制](../app/lib/state/connection_state.dart)的 resolveHost 先调用 describeHost，返回 ID 不匹配时再查列表。单机请求抛错与返回错误 ID 是不同路径。统计重连期间所有调用，不能由入口推断总请求数。

[会话列表](../app/lib/state/sessions_state.dart)在同账号、同 Host 且有已确认列表时可先复用，再后台核对。`a16adec` 处理了前台恢复时阻塞重读。列表可见不代表正文已同步。另查[正文快照](../app/lib/state/session_snapshot_cache.dart)、[会话 API](../packages/dsh_client/lib/src/session_api.dart)和[恢复计时](../packages/dsh_client/lib/src/recovery_trace.dart)。

## 恢复矩阵

以回前台为起点，分别记录本地首屏、连接可用、主机最新消息可见的耗时。无缓存标为不适用。先在独立工作区准备一条会话，在离开手机后由电脑追加可辨认的测试消息。

| 操作 | 应观察到 |
| --- | --- |
| 打开切换器后立即返回 | 记录是否发起探测和重连，不因界面文案推断断线 |
| 锁屏后回前台 | 有缓存先显示，随后看到电脑新增消息，列表不重复 |
| Wi-Fi 切蜂窝并中断恢复 | 订阅可恢复，工具结果和审批不重复，草稿保留 |
| 冷启动与切换账号或主机 | 不显示其他账号或 Host 的缓存，不把旧请求结果覆盖到新会话 |
| 主机离线后恢复 | 显示真实状态；恢复后核对原会话，未知投递先查证 |

三种 Agent 分开记录。进入 app 后按改动选择 `flutter test test/state/session_list_cache_test.dart` 和 `flutter test test/state/session_snapshot_cache_test.dart`。真机结果填 [IOS-TASK-002](../TODO.md#ios-task-002)。
