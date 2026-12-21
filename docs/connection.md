# 连接和会话恢复

## 从回前台到会话追平

[连接控制](../app/lib/state/connection_state.dart)的 resolveHost 先调用 describeHost，返回 ID 不匹配时再查列表。单机请求抛错与返回错误 ID 是不同路径。统计重连期间所有调用，不能由入口推断总请求数。

[会话列表](../app/lib/state/sessions_state.dart)在同账号、同 Host 且有已确认列表时可先复用，再后台核对。`a16adec` 处理了前台恢复时阻塞重读。列表可见不代表正文已同步。另查[本地 SQLite 存储](../app/lib/state/local_session_store.dart)、[正文快照缓存](../app/lib/state/session_snapshot_cache.dart)、[列表缓存](../app/lib/state/session_list_cache.dart)、[会话 API](../packages/dsh_client/lib/src/session_api.dart)和[恢复计时](../packages/dsh_client/lib/src/recovery_trace.dart)。

## 本地 SQLite 持久化与增量落盘

依据 [IOS-ADR-002](decisions/IOS-ADR-002.md)，远程主机（`relay`）的会话正文与侧边栏列表通过系统 `libsqlite3`（[local_sqlite.dart](../app/lib/state/local_sqlite.dart)，WAL 模式）按账号分库持久化为 `<root>/<account>.db`：

- **增量落盘与合并**：聊天页在线收到的 `SessionLogEvent`（防抖 400ms、`turn/end` 立即落盘）及 `loadOlder` 加载的旧历史均按 `(host_id, session_id, seq)` 增量写入；后续重连拿到新窗口快照时与已存旧历史合并，不擦除先前翻阅的记录。侧边栏 `$events` 变更按行增量 `upsert`。
- **隔离与自愈**：切账号切换独立 `.db` 文件，登出时并行关闭并删除账号库（含 WAL/SHM 及遗留 JSON 目录）；库文件损坏或 schema 变更时自动清库重同步，不丢失 Host 端原始数据。
- **当前边界**：既有 Host 协议 `session/follow` 与 `session/list` 暂不支持传 `afterSeq` 或列表游标，冷启动重连仍会拉取近窗快照与完整列表后再合并进本地库；网络层真增量留待 Xagent 主仓扩展协议后联动。

## 恢复矩阵

以回前台为起点，分别记录本地首屏、连接可用、主机最新消息可见的耗时。无缓存标为不适用。先在独立工作区准备一条会话，在离开手机后由电脑追加可辨认的测试消息。

| 操作 | 应观察到 |
| --- | --- |
| 打开切换器后立即返回 | 记录是否发起探测和重连，不因界面文案推断断线 |
| 锁屏后回前台 | 有缓存先显示，随后看到电脑新增消息，列表不重复 |
| Wi-Fi 切蜂窝并中断恢复 | 订阅可恢复，工具结果和审批不重复，草稿保留 |
| 冷启动与切换账号或主机 | 不显示其他账号或 Host 的缓存，不把旧请求结果覆盖到新会话 |
| 主机离线后恢复 | 显示真实状态；恢复后核对原会话，未知投递先查证 |

三种 Agent 分开记录。进入 app 后按改动选择 `flutter test --no-pub --concurrency=1 test/state/session_list_cache_test.dart test/state/session_snapshot_cache_test.dart test/state/chat_snapshot_cache_warm_test.dart test/state/session_list_cold_start_test.dart`。真机结果分别回填 [IOS-TASK-002](tasks.md#ios-task-002) 与 [IOS-FEAT-008](tasks.md#ios-feat-008)。
