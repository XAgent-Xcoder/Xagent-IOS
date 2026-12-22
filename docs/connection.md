# 连接和会话恢复

## 从回前台到会话追平

[连接控制](../app/lib/state/connection_state.dart)的 resolveHost 先调用 describeHost，返回 ID 不匹配时再查列表。单机请求抛错与返回错误 ID 是不同路径。统计重连期间所有调用，不能由入口推断总请求数。

[会话列表](../app/lib/state/sessions_state.dart)在同账号、同 Host 且有已确认列表时可先复用，再后台核对。`a16adec` 处理了前台恢复时阻塞重读。列表可见不代表正文已同步。另查[本地 SQLite 存储](../app/lib/state/local_session_store.dart)、[正文快照缓存](../app/lib/state/session_snapshot_cache.dart)、[列表缓存](../app/lib/state/session_list_cache.dart)、[会话 API](../packages/dsh_client/lib/src/session_api.dart)和[恢复计时](../packages/dsh_client/lib/src/recovery_trace.dart)。

## 本地 SQLite 持久化与增量落盘

依据 [IOS-ADR-002](decisions/IOS-ADR-002.md)，远程主机（`relay` 与 `ssh`，作用域由 [persistence_scope.dart](../app/lib/state/persistence_scope.dart) 统一解析：`relay` 按账号 ID 分库，`ssh` 归入独立 `ssh.db` 并按 `host.id` 隔离）的会话正文与侧边栏列表通过系统 `libsqlite3`（[local_sqlite.dart](../app/lib/state/local_sqlite.dart)，WAL 模式）持久化为 `<root>/<account>.db`（单主机默认上限 256 会话、单会话 64 MiB）：

- **尾窗异步读库与本地优先翻页**：冷启动预热通过 `Isolate.run` 在后台 Isolate 只读取最新 `≤1500` 条 / `≤2 MiB` 尾窗，库内仍有更早记录时自动标记 `hasMore = true`；向上翻阅旧历史（`loadOlder`）先走 SQLite `pageBefore` 本地分页（零 RPC、离线可翻），翻到库首后再请求主机 `session/page`。
- **增量拉取、合并与连续性防缺口**：冷启动预热已有历史后，`ChatController` 会把已落盘游标 `afterSeq` 传给 `DshClient.watch`（[session_api.dart](../packages/dsh_client/lib/src/session_api.dart)），并将远程（`relay`/`ssh`）重连首窗收紧为最小尾窗（1 轮 / 最多 20 条，替代无缓存时的 2 轮 / 200 条）。收到 `cursor >= afterSeq` 的快照时以增量 resync 合并，保留内存与磁盘中的旧历史；若中间存在 `seq` 缺口（例如 `snapshotFirst` 尾窗先到），高于已存 `MAX(seq)+1` 的非连续事件先暂存内存、不推进持久化 `cursor`，待 `session/page` 补齐 `[afterSeq+1, firstSeq)` 后同事务连续落盘；若 `cursor < afterSeq`（会话重建/分叉）则自动清旧重建。侧边栏刷新在 SQLite 内按行 diff 仅写入变更/删除行。
- **落盘凭据脱敏**：所有写入 SQLite 的会话事件、元数据与列表摘要均经 [credential_mask.dart](../app/lib/state/credential_mask.dart) 对常见凭据（PEM 私钥、`sk-ant-`、`sk-`、`Bearer`、`gh[pousr]_`、`AKIA`）打码后再落盘。
- **空闲后台增量同步**：[idle_sync.dart](../app/lib/state/idle_sync.dart)（挂载于 [home_shell.dart](../app/lib/ui/shell/home_shell.dart)）在远程连接（`relay` 或 `ssh`）就绪、App 前台且无运行中轮次/待审批时，每 5 分钟最多串行预热最近 10 个非当前会话到本地 SQLite；以本地 `cursor` 作为 `afterSeq` 被动拉取，主机未更新则零写盘，用户切进该会话或主机开始运行即刻让路。
- **图片字节缓存**：[session_media_cache.dart](../app/lib/state/session_media_cache.dart) 按 `<root>/<account>/<host>/<session>/<id>.bin` 缓存 `session/attachment` 图片字节（单图上限 20 MB、单账号总预算 256 MB、按 mtime 淘汰）。[attachments.dart](../app/lib/state/attachments.dart) 的 `sessionImageProvider` 先读本地再请求 Host，离线重进可直接显示已看过的图片；删除会话、删除 SSH 主机或登出账号时同步清理。
- **隔离与自愈**：切账号切换独立 `.db` 文件，登出时并行关闭并删除账号库（含 WAL/SHM 及遗留 JSON 目录）；删除 SSH 主机时按 `host.id` 联动清理会话、列表与图片缓存；库文件损坏或 schema 变更时自动清库重同步，不丢失 Host 端原始数据。
- **跨端边界**：`WatchOptions` 已预留 `sendAfterSeq` 开关（默认 `false` 兼容现有 Host）；待 Xagent 主仓 Host 支持 `session/follow(afterSeq)` 零载荷差量与 `session/list(sinceUpdatedAt)` 列表增量后再按能力协商开启。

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
