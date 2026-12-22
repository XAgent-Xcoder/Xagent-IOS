# iOS 任务详情

[返回索引](../TODO.md) · [关闭记录](../DONE.md)

原清单基于 ce88121，优先级为初排，待认领。参考[主仓历史任务](https://github.com/XAgent-Xcoder/Xagent/blob/591c18a/docs/tasks.md)：登录与恢复对应 TASK-008，实时活动对应 FEAT-005、BUG-006，托管会话对应 TASK-007。

| 编号 | 模块 | 开发 | 测试 | 验收 | 发布 | 上线验证 |
| --- | --- | --- | --- | --- | --- | --- |
| [IOS-BUG-001](#ios-bug-001) | P1 登录 | 有修复 | 待核 | 真机待验 | 未核实 | 待核 |
| [IOS-TASK-002](#ios-task-002) | P1 恢复与缓存 | 有修复 | 待核 | 跨网待验 | 未核实 | 待核 |
| [IOS-TASK-003](#ios-task-003) | P1 实时活动 | 已接入 | 待核 | 锁屏待验 | 未核实 | 待核 |
| [IOS-TASK-004](#ios-task-004) | P1 性能与同步 | 分阶段 | 待核 | 真机待测 | 未核实 | 待核 |
| [IOS-TASK-005](#ios-task-005) | P2 托管会话 | 已接入 | 历史部分通过 | 跨端待验 | 未核实 | 待核 |
| [IOS-TASK-006](#ios-task-006) | P2 旧资料交接 | 已补录，待核对 | 待核 | 待维护者确认 | 不适用 | 不适用 |
| [IOS-BUG-007](#ios-bug-007) | P2 伙伴小屋残留入口 | 完成 | 通过 | 待验收 | 待发布 | 待验证 |
| [IOS-FEAT-008](#ios-feat-008) | P1 本地 SQLite 持久化与增量落盘 | 完成 | 通过 | 真机待验 | 待发布 | 待验证 |

## IOS-BUG-001

登录与身份恢复。`b3c4fbf` 调整设备身份重建和授权回调。分别验证退出重登、被撤销后主动重新授权、取消再试。应回到首页，主机可发现，取消不残留等待。按[架构](architecture.md)区分授权页关闭和兑换失败。

- 2026-12-15 代码补录（`c6272c3`，由 `48d8253` 合入 `main`）：`packages/dsh_remote/lib/src/account/remote_account.dart` 与 `server_api.dart` 新增 `abandonDeviceLogin`，处理取消登录与兑换响应竞态下的未提交凭据回收，并补充了分区登录（`StorefrontGroup`）、配套授权及相关单测（`device_login_exchange_test.dart`、`relay_login_submit_test.dart`）。真机复验仍待执行。

## IOS-TASK-002

`a16adec` 调整同 Host 列表恢复。按[恢复矩阵](connection.md)测锁屏、切网和切账号。应无跨账号旧内容，缓存可读后主机新增消息可追平。记录 C2 是否复现，分别给出首屏与最新数据耗时。

- 2026-12-15 代码补录（`c6272c3`，由 `48d8253` 合入 `main`）：`app/lib/state/hosts_state.dart` 的 `_clearCacheForCurrentAccount` 改为登出前先捕获 `sessionSnapshotCacheProvider` 与 `sessionListCacheProvider` 并并行清理，修复登出切换作用域时的跨账号缓存清理竞态。真机恢复矩阵仍待实测（2026-12-20 底层已随 [IOS-FEAT-008](#ios-feat-008) 升级为按账号分库的 SQLite 持久化，真机可一并验收）。

## IOS-TASK-003

关联主仓通知与原生任务跟踪。按[实时活动](live-activity.md)验证 L6–L11、N4、N5，发布前查 L14 临时探针及 B 类工程配置。记录 iOS、Host、Server 版本。横幅与活动分开给结果。

- 2026-12-15 代码补录：
  - `c0e4d77`：修正 `app/lib/state/host_live_activity_state.dart` 的相对导入路径，解决完整 iOS 构建失败。
  - `8a789b8`：`app/ios/Runner/Info.plist` 补齐 `UIBackgroundModes: remote-notification`（B 类后台推送配置）。
  - `c6272c3`（由 `48d8253` 合入 `main`）：`app/ios/Runner/DshGoChannels.swift` 新增 `NotificationTapInbox`（冷启动或重订阅时暂存最近一次点击载荷并按通知 ID 与时间戳去重），配合 `app/lib/links/notify_links.dart` 及单测补齐 N4/N5 冷启动点击通知跳转路径。
  - 现状核查：L14 临时屏蔽（`cf228d6`，位于 `app/lib/state/live_activity_state.dart` 的 `TEMPORARY` early-return）仍在代码中，发版前仍需决策移除或保留；真实 APNs 推送与锁屏/灵动岛验收仍待真机执行。

## IOS-TASK-004

当前范围仅 iOS 性能测量。若实测发现其他仓库需要修复，保留本编号并按证据关联。

按[性能记录](performance.md)复测长对话、输入、流式输出与弱网恢复。确认同步是否中断，记录 CPU、卡顿与恢复耗时，对照同设备基线。未测阈值不作为通过标准。

## IOS-TASK-005

按[托管会话](managed-agent-mobile.md)检查三种 Agent 的模型目录、首条消息和重试。手机及电脑打开同一会话，应无重复首条消息、错误工作区或审批串线。

## IOS-TASK-006

旧开源和账号卡片计划存在本地新增记录。维护者核对后把 README 拍摄结论和登录诊断分别收口，保留未验证项。未核对前不清除原稿。

- 2026-12-15 补录（`735f30f`）：已新增 README 拍摄方案（`docs/assets/readme/capture-plan.md`），并在 `docs/superpowers/plans/2026-11-16-ios-开源前置.md` 与 `docs/superpowers/plans/2026-11-19-relay-account-card.md` 补录 2026-12-10 三次 README 改版结论与 Google 登录报错排查记录（定位到 `ASWebAuthenticationSession` 的 `callbackURLScheme` 疑点）。原稿暂留，待维护者核对后最终收口。

## IOS-BUG-007

- P2 · iOS 界面开发 · 2026-12-14 · 基线 `7854a40`。
- 打开侧边栏，点击切换主机，仍可见「伙伴小屋」。已定位 `app/lib/ui/remote/host_switcher.dart` 中的 `companionTitle` 和 `CompanionPage` 跳转。移除该菜单项及失效引用，核查侧边栏有无独立入口。保留已有数据。
- 验收在 iPhone 和 iPad 查看侧边栏及主机切换面板，均无该入口、空白行或多余分隔线。切换主机后列表与选中状态正常，重新打开面板及重启后入口不再出现。记录设备、版本和界面复验结果。
- 开发/测试：删除该 `SettingsTile`（`AppIcons.pet`、`companionTitle`、`companionEntrySubtitle` 及跳 `CompanionPage` 的 `onTap`）并移除同文件 `../companion/companion_page.dart` 导入；`unawaited`、`MaterialPageRoute` 他处仍用，未动。侧边栏 `sessions_drawer.dart` 仅打开同一面板、无独立入口，未改。伙伴模块、翻译资源、`companionPageLink` 深链均保留。在 `remote_widgets_test.dart` 新增无主机（连接电脑或服务器）与多主机（管理远程主机）两用例，断言找不到伙伴入口且连接/管理按钮仍可点。`flutter analyze` 无新增问题（`orca_host_config.dart` 未用导入为基线遗留，不在本任务范围）。`remote_widgets_test.dart` 18/18 通过；`ios_hide_local_entries_test.dart` 通过。`local_optional_test.dart` 的 5 个失败（`runtime-option-remote` 未找到）在基线 `7854a40` 下原样复现，属本任务遗留、非本改动引入。`remote_golden_test.dart` 与 `local_optional_golden_test.dart` 的全部 golden 在本机像素不匹配（`host_sheet` 基线即 28% 差异，与改动无关），因字体/抗锯齿环境差异无法在本机作为有效证据，须在与 golden 同环境的机器上复核。
- 模拟器复验（iPhone 17 Pro，iOS 26.x，`D0B38D1A`）：2026-12-14 用临时探针启动 App 并自动打开切换主机面板，截图确认——面板仅「主机列表」分组（Mac-Local，带选中标记）与底部「管理远程主机」按钮，无「伙伴小屋」入口、无空白行或多余分隔线，主机行与选中显示正常。此轮为当前约定的 iPhone 17 Pro 机型。更早一轮在 iPhone 16 Pro Max（iOS 26.5，`37EEF79D`）跑过同样的探针，有主机（含「家里的 Mac」）与无主机（仅「本机」与「连接电脑或服务器」）两场景结果一致，可作旁证。探针文件用后即删、进程与模拟器已关闭，模拟器证据与真机验收分开记录，不替代 iPhone/iPad 真机验收。
- 验收/发布/上线验证：待用户在 iPhone、iPad 真机查看侧边栏与切换主机面板确认无该入口、无空白行或多余分隔线，切换后列表与选中正常；发布与上线验证待执行。
- 未验证：`host_sheet` 等 golden 的像素比对未在本机取得有效结论（基线即失败，环境字体差异），需与 golden 同环境复核或用户在真机上以截图复验。

### 修改步骤

1. 从侧边栏打开「切换主机」，确认复现。编辑 `app/lib/ui/remote/host_switcher.dart`，在包含「连接电脑 / 管理主机」的 SheetGroup 中定位 `title: l10n.companionTitle`。
2. 删除这一个完整的 SettingsTile，包括 AppIcons.pet、companionEntrySubtitle 和跳转到 CompanionPage 的 onTap。保留同组后面的管理主机按钮、外层 SheetGroup、主机列表和切换提示。
3. 移除该文件的 `../companion/companion_page.dart` 导入。unawaited 和 MaterialPageRoute 在别处仍有使用。搜索侧边栏及主机菜单中的 companionTitle、companionEntrySubtitle、CompanionPage，若侧边栏仅打开同一面板，无需再改。不要删除伙伴模块、翻译资源、历史数据或 Android 代码。
4. 在已有主机切换组件测试中覆盖无主机和多主机，断言找不到伙伴入口、连接或管理按钮各场景仍可点击。对修改文件执行 flutter analyze，再做上面的界面验收。

## IOS-FEAT-008

- P1 · iOS 持久层与状态同步 · 2026-12-20 · 基线 `48d8253` · 决策记录：[IOS-ADR-002](decisions/IOS-ADR-002.md)。
- 范围：仅 iOS（`app/lib/state/`），不改 Host 协议；后续跨仓真增量协议（`afterSeq` / 列表增量游标）留待 Xagent 主仓规划后另行联动。
- 目标与验收条件：
  - 将远程会话正文与侧边栏列表的本地持久化从整文件 JSON 升级为按账号分库的 SQLite（系统 `libsqlite3` + `dart:ffi`，零新增三方依赖），登出/切账号彻底清理对应账号库文件（含 WAL/SHM 及遗留 JSON 目录）。
  - 在线收到 `SessionLogEvent`、翻页加载旧历史（`loadOlder`）时按 `(host_id, session_id, seq)` 增量写入 SQLite，不重写整会话；后续收到新窗口快照时与已存旧历史合并而不擦除；侧边栏 `$events` 变更按行增量 `upsert`。
  - 验收：真机冷启动与杀进程重进后，已聊新消息和已翻阅的旧历史均立即可见；切账号/登出无跨账号残留；数据库损坏时自动清库自愈不崩溃。
- 实现入口：
  - 新增 `app/lib/state/local_sqlite.dart`（系统 `libsqlite3` 轻量 FFI 封装，WAL 模式）与 `app/lib/state/local_session_store.dart`（`session_meta` / `session_events` / `session_summaries` 表，按账号分库、LRU 淘汰与字节裁剪、损坏自愈）。
  - `app/lib/state/session_snapshot_cache.dart` 与 `app/lib/state/session_list_cache.dart` 切换为 SQLite 后端，保留兼容接口并新增 `appendEvents` / `deleteSession` / `upsert` / `remove`；解除 `sessionListCacheProvider` 对 `relayAccountProvider` 的循环依赖，并在 `app/lib/state/hosts_state.dart` 登出清理中隔离两路缓存异常。
  - `app/lib/state/chat_state.dart` 接入在线事件防抖批量增量落盘（400ms / `turn/end` 立即落盘）、`loadOlder` 翻页增量落盘与 `session/not-found` 清理；`app/lib/state/sessions_state.dart` 在 `_applyInPlace` 接入单行增量 `upsert`。
- 测试证据：`flutter analyze --no-pub`（9 个改动文件）0 问题；`DSH_TEST_FONT_DIR=.../.dsh-test-fonts flutter test --no-pub --concurrency=1` 定向运行 `session_snapshot_cache_test.dart`、`session_list_cache_test.dart`、`chat_snapshot_cache_warm_test.dart`、`chat_state_remote_window_test.dart`、`session_list_cold_start_test.dart`、`relay_logout_owner_test.dart`，共 **36/36 通过**（单核并发，符合资源预算约定）。
- 模拟器复验（iPhone 17 Pro，`D0B38D1A`）：2026-12-20 通过临时探针在真实 iOS 模拟器沙盒（`getApplicationSupportDirectory()` + 系统 `/usr/lib/libsqlite3.dylib` WAL 模式）完成端到端实测——Xcode 编译通过（31.9s），验证了初始快照写入（`seq 4..5`）→ 在线增量追加（`seq 6`）→ 旧历史翻页追加（`seq 1..3`，`hasMore=false`）→ 新窄窗口合入（`seq 6..7`）→ 关闭句柄重新打开后完整恢复 `seqs:[1..7]`、`cursor:7`、`hasMore:false`，以及列表 `upsert`/`remove` 跨重开恢复和 `clearAccount` 彻底清理（输出 `SQLITE_SIM_PROBE_PASS`）。探针文件用后即删，进程与模拟器均已关闭；模拟器证据与真机验收分开记录，不替代 iPhone/iPad 真机验收。
- 增量拉取补齐（2026-12-20，基线 `e762ca9`）：
  - `packages/dsh_client/lib/src/session_api.dart` 在 `WatchOptions` 新增 `afterSeq`（本地已落盘游标）与 `sendAfterSeq`（默认 `false` 兼容旧 Host）；`_SessionWatch` 按 `afterSeq` 初始化 `_lastSeq`，对 `cursor >= afterSeq` 的首帧按增量 resync 合并并仅补齐 `[afterSeq+1, firstSeq)` 缺口，对 `cursor < afterSeq` 的分叉/重置自动回退全量替换。
  - `app/lib/state/chat_state.dart` 在 SQLite 预热命中时向远程 Host 请求最小尾窗（`TurnWindow(1, 1)`、`maxMessages: 20`，较无缓存 200 条大幅缩减重连载荷）并传入 `afterSeq`；`_persistSnapshot` 同时支持将 resync 增量快照合入 SQLite；`app/lib/state/local_session_store.dart` 的 `writeSummaries` 改为按行 diff 增量落盘。
  - 增量拉取测试证据：`packages/dsh_client` 定向运行 `watch_after_seq_test.dart`、`snapshot_first_test.dart`、`watch_window_test.dart` 共 **9/9 通过**；`app` 静态分析 0 问题，定向运行 `chat_state_remote_window_test.dart`、`chat_snapshot_cache_warm_test.dart`、`session_snapshot_cache_test.dart`、`session_list_cache_test.dart`、`session_list_cold_start_test.dart` 共 **31/31 通过**（合计 **40/40 通过**）。
  - 图片字节本地缓存（2026-12-20，基线 `cbc7a59`，对照安卓 `AND-FEAT-009`）：新增 `app/lib/state/session_media_cache.dart`（按账号/主机/会话目录隔离、单图 20 MB / 单账号 256 MB 淘汰、不安全 ID 哈希防穿越），接入 `app/lib/state/attachments.dart` 的 `sessionImageProvider`（先读本地后请求 Host，离线可渲染已看图片）、`chat_state.dart` 的 `session/not-found` 清理及 `hosts_state.dart` 登出清理；`flutter analyze --no-pub` 0 问题，`session_media_cache_test.dart`、`chat_snapshot_cache_warm_test.dart`、`relay_logout_owner_test.dart` 共 **18/18 通过**。
  - 空闲后台同步（2026-12-20，基线 `b3f1c4c`，对照安卓 `AND-FEAT-009`）：新增 `app/lib/state/idle_sync.dart`（`idleSyncTargets` 门禁、`IdleSyncPass` 串行增量拉取与 8s 单会话预算、`IdleSyncController` 每 5 分钟最多同步 10 个最近会话并支持即时让路），挂载到 `app/lib/ui/shell/home_shell.dart`；`flutter analyze --no-pub` 0 问题，`idle_sync_test.dart` **4/4 通过**。
  - 短板补齐（2026-12-22，基线 `192a22d`，对照安卓 `AND-FEAT-009` / `AND-BUG-008`）：
    - 尾窗异步读库与本地优先翻页：`LocalSessionStore` / `SessionSnapshotCache` 的 `read` 改为经 `Isolate.run` 离主线程只读最近 `<=1500` 条 / `<=2 MiB` 尾窗，新增 `pageBefore` 本地分页；`chat_state.dart` 的 `loadOlder()` 优先查本地 SQLite（零 RPC、离线可翻），翻到库首再请求 `session/page`。
    - 落盘凭据脱敏与连续性防缺口：新增 `app/lib/state/credential_mask.dart`（PEM 私钥、`sk-ant-`、`sk-`、`Bearer`、`gh[pousr]_`、`AKIA`），在 `LocalSessionStore` 写入会话事件、元数据与列表摘要前统一脱敏；对高于已存 `MAX(seq) + 1` 的非连续快照/事件先暂存内存、不推进持久化 `cursor`，待缺口补齐后同事务连续落盘。
    - 扩展至 SSH 主机与提高留存上限：新增 `app/lib/state/persistence_scope.dart` 将 `HostKind.ssh` 纳入 SQLite 持久化、最小尾窗续连、图片缓存与空闲后台同步（固定 `'ssh'` 命名空间，删 SSH 主机时联动清理 `deleteHost`）；`SessionSnapshotCache` 默认上限提升至 256 会话 / 单会话 64 MiB。
    - 同步修复 `packages/dsh_remote/lib/src/account/remote_account.dart` 中 `HARNESS_VERSION_INCOMPATIBLE`（v1）旧文案误报 `pre-0.1.5` 的问题。
    - 测试证据：`app` 定向 `flutter analyze --no-pub`（14 文件）0 问题，`DSH_TEST_FONT_DIR=.../.dsh-test-fonts flutter test --no-pub --concurrency=1` 运行 `credential_mask_test.dart`、`session_snapshot_cache_test.dart`、`persistence_scope_test.dart`、`chat_snapshot_cache_warm_test.dart`、`chat_state_remote_window_test.dart`、`session_list_cache_test.dart`、`session_media_cache_test.dart`、`idle_sync_test.dart`、`session_list_cold_start_test.dart`、`relay_logout_owner_test.dart` 共 **60/60 通过**；`packages/dsh_remote` 运行 `dart analyze` 0 问题、`dart test --concurrency=1 test/remote_client_test.dart` 共 **35/35 通过**（合计 **95/95 通过**）。
- 未验证：iPhone / iPad 真机冷启动、杀进程重进、超长会话本地翻页、SSH 主机持久化与空闲同步、切账号隔离与长期使用存储占用复验；跨端 Host `session/follow(afterSeq)` 零载荷差量与 `session/list(sinceUpdatedAt)` 需在 Xagent 主仓扩展协议后再按能力协商开启 `sendAfterSeq`。
