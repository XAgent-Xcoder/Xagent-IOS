# iOS 客户端 CPU 高占用与发热诊断及优化方案

- **日期**：2026-12-08
- **适用工程**：`Xagent-IOS`（Flutter iOS 宿主：`app/ios/Runner/`，业务与 UI：`app/lib/`、`packages/`）
- **文档定位**：供后续执行修复的 Agent / 开发者直接查阅的问题清单、实测证据与分阶段改动方案。

---

## 1. 现象与实测基线

### 1.1 用户观察到的现象（iOS 模拟器 / 真机）
- **空闲静置**：所有操作停下后，CPU 仍稳定在 **30+%**。
- **打字输入**：CPU 飙升至 **100+%**。
- **流式回复**：始终不低于 45%，稳定在 **50–80%**。
- **长对话上滑**：尚未触发 800px 分页加载就明显发热、高占用。
- **切换任务**：先尖峰飙升，随后稳定在 **30–40%**。

### 1.2 实测环境与数据（2026-12-08 已验证）
- **环境**：iPhone 17 Pro 模拟器（SDK Simulator - iOS 26.5），Xcode `Debug` 构建，`com.xcoder.agentport.ios`。
- **实验 1（`--dart-define=DSH_FRAME_PROBE=true`，第 6–12 统计窗口，每窗口 5s）**：
  - 静置窗口（第 6、7、10、11、12 窗口）：`begin / request / drawCompleted = 297–300 / 5s`（**57–60 FPS 持续空转**），`pendingTransient: 1`，`trackedPending: 1`。
  - **唯一持续打帧的 Ticker 源**：
    `_StatusDotState._sync <- _StatusDotState.didChangeDependencies`
    （`app/lib/ui/common/status_dot.dart:75:39 <- :64:5`，`tickerLike: true`，`callbackFired: 278~300 / 5s`，`pending: 1`）。
  - **每帧连带 Timer 震荡**：
    `RefreshRateService._onFrame`（`app/lib/performance/refresh_rate.dart:62:13`），每 5 秒创建并取消 **278–300 次** `Timer`（`timer: [278~300, 0, 0, 278~300, 1, 0]`）。
  - **交互窗口（第 8、9 窗口）**：出现 `request: 515`（`request.merged: 218`）、`callbackRegistration: 407`、`Ticker.scheduleTick: 101`、`_LayoutBuilderElement._scheduleRebuild`。
  - **已排除的空闲源**：`PetMoodController._arm`、`RelayTransport._startWatchdog` 无高频触发；iOS 原生 Swift 层（`AppDelegate` / `LiveActivityManager` 等）无 `CADisplayLink` 或轮询；关闭态抽屉已被 `Visibility(visible: false, maintainState: true)` 静音 `TickerMode`；宠物默认关闭（`defaultPetId = noPetId`）。
- **实验 2 & 3（清除 `DSH_FRAME_PROBE` 后，对比开/关毛玻璃）**：
  - 开/关毛玻璃效果 CPU 差值约 **5–10%**（属于次要叠加项，非空闲 30+% 或打字 100+% 的主要原因）。
- **其他日志**：
  - WebRTC（`connection.cc` / `p2p_transport_channel.cc`）在远程通道维护 ICE/STUN 保活；`[LA-DBG]` 为一次性 Live Activity 注册，无轮询。

---

## 2. 已验证根因与分阶段修改方案

按 **实测收益 / 改动风险比** 分为 P0、P1、P2 三批，建议严格按顺序落地，每批单独验证。

---

### P0：立即清零空闲 60fps 空转 + 压低打字 100+% + 消除切换冗余解析（高收益、低风险）

#### P0-1：修掉 `HeaderAgentsKey` 不可见时仍运行的 60fps `StatusDot`
- **问题定位 [已验证]**：
  - `app/lib/ui/agents/header_agents.dart:179-187`
    ```dart
    AnimatedOpacity(
      opacity: running ? 1 : 0,
      duration: AppMotion.of(context, AppMotion.quick),
      child: const StatusDot(tone: StatusTone.busy, size: 7),
    )
    ```
  - `AnimatedOpacity(opacity: 0)` **不会关闭 `TickerMode`**，导致 `app/lib/ui/common/status_dot.dart:75` 的 `_pulse.repeat(reverse: true)` 在任务已结束、圆点完全不可见时仍以 60fps 空转，且位于顶栏 `BackdropGroup` 内。
- **修改方案**：
  - 方案 A（推荐）：将 `StatusDot` 的 `tone` 改为 `running ? StatusTone.busy : StatusTone.idle`（或用 `TickerMode(enabled: running, child: const StatusDot(...))` / 仅在 `running` 时挂载 `StatusDot`，或 `AnimatedSwitcher` 淡入淡出）。
  - 同时全面排查仓库中其他 `StatusDot(tone: StatusTone.busy)` 调用点（如 `chat_header.dart:222`、`sessions_drawer.dart`），确认无类似被 `Opacity`/`AnimatedOpacity` 隐藏但未停 Ticker 的写法。
  - 给 `StatusDot.build`（`app/lib/ui/common/status_dot.dart:90-99`）外层补 `RepaintBoundary`，防止呼吸动画脏区扩散至外层 `GlassSurface` / `BackdropGroup`。

#### P0-2：iOS 端停用 `RefreshRateService` 的每帧 `Timer` 空转
- **问题定位 [已验证]**：
  - `app/lib/performance/refresh_rate.dart:39-66` 注册了全局 `addPersistentFrameCallback(_onFrame)`，每绘制一帧就 `_idle?.cancel(); _idle = Timer(idleAfter, _release);` 并调用 `dsh/app` 的 `setFrameActive`。
  - iOS 原生端 `app/ios/Runner/DshGoChannels.swift:180-190` 对 `dsh/app` 的刷新率方法返回 `FlutterMethodNotImplemented`，该服务在 iOS 上纯属无用开销（实测每 5 秒建/拆 300 次 Timer）。
- **修改方案**：
  - 在 `RefreshRateService.start()`（`app/lib/performance/refresh_rate.dart:39-46`）中，仅在 `Platform.isAndroid` 时注册 `addPersistentFrameCallback(_onFrame)`（或在 `_sendMode()` 捕获 `MissingPluginException` 后置 `_unsupported = true` 并在 `_onFrame` 顶部早退）。
  - 注意保留现有 `RefreshRateService` 单测兼容性（`_testing` 判断与 `resetForTest()`）。

#### P0-3：重构 `Composer` 监听粒度 + 补齐聊天页 `RepaintBoundary` 隔离
- **问题定位 [已验证]**：
  1. `app/lib/ui/chat/composer.dart:375-520`：`ListenableBuilder(listenable: Listenable.merge([widget.controller, ?voice]))` 直接监听整个 `TextEditingController` 且**未将 `TextField` 提到 `child`**，导致每次按键、移光标、拼音组合态都重建 `Focus` ×2、`TextField`、`SmoothSize`、左右按钮与发送键。
  2. `app/lib/ui/chat/chat_screen.dart:1976-2016`：`_Slot.palette` 的 `ListenableBuilder` 同样在每次按键/移光标时重建整个 `PetCover` + `AnimatedSwitcher`，即便未输入 `/` 或 `@`。
  3. `app/lib/ui/chat/composer.dart:371-377` 与 `app/lib/ui/chat/chat_screen.dart:1809-1814`：`TextField`、`_ComposerGlass` 及 `_ChatLayout` 的 5 个 `LayoutId` 槽位（`body` / `veil` / `header` / `palette` / `composer`）均无 `RepaintBoundary`。每次按键与光标闪烁触发 `RenderEditable.markNeedsPaint()`，重绘穿透触发全屏 `BackdropVeil`（`app/lib/ui/theme/backdrop.dart:214-229` 的 `canvas.saveLayer`）与玻璃层重绘。
- **修改方案**：
  1. **缩小 `Composer` 监听范围**：
     - 维护一个轻量的 `ValueNotifier<bool> _hasText`（或只比较 `text.trim().isNotEmpty`），在 `controller` listener 中仅当“空 ↔ 非空”翻转时通知外围按钮（发送键/麦克风/停止键）。
     - 将 `TextField`（连同外层 `Focus`）从按钮的 `ListenableBuilder` 中抽离出来，放到外层或 `child` 参数中，仅在 `voice` 听写状态（`readOnly` / `hint`）或外部 props 变化时重建。
  2. **收敛 `_Slot.palette` 监听**：
     - 用轻量 `ValueNotifier` 仅在激活态（斜杠命令候选结果或 mention 候选结果实际变化）时通知重建，普通打字不触发 `palette` rebuild。
  3. **补齐 `RepaintBoundary`**：
     - 给 `TextField`（或 `_ComposerGlass` 内部内容）、`_ChatLayout` 中的 `_Slot.body`、`_Slot.veil`、`_Slot.header`、`_Slot.composer` 各自包裹 `RepaintBoundary`（注意验证 `BackdropFilter` 采样行为不受 `RepaintBoundary` 阻断——`RepaintBoundary` 应包在 `TextField` 自身及 `_Slot.body` / `_Slot.veil` 外，而非截断 `BackdropGroup` 内部兄弟关系）。
  4. **降低 `DraftStore.save` 内存态广播频率**：
     - `app/lib/state/draft_store.dart:76-91` 写盘已有 400ms 防抖，但每次按键仍克隆并排序 `state.drafts` 并发射新 `DraftState`（触发 `starPromptSceneProvider` 重算）。可检查是否仅需在空/非空切换、切换会话或 400ms 防抖到期时更新 `state`。

#### P0-4：消除冷开远程会话时的快照二次解析与多余 UTF-8 编码
- **问题定位 [已验证]**：
  - `app/lib/state/session_snapshot_cache.dart:60-74`：
    - L61：`if (utf8.encode(text).length > maxBytes)` 对整份 JSON 字符串再编码一次 UTF-8（应改在 `readAsString` 之前用 `await file.length() > maxBytes` 判断）。
    - L71-73：调用 `parseFollowFrame(session, frame)` 做校验后丢弃结果，只返回原始 `Map` `frame`。
  - `app/lib/state/chat_state.dart:481-485`：拿到 `frame` 后再次调用 `parseFollowFrame(sessionId, frame)`，同一份快照在主线程完整解析两遍。
- **修改方案**：
  - `SessionSnapshotCache.read` 直接返回校验通过的 `SessionSnapshotEvent?`（或返回记录 `({Map<String, Object?> frame, SessionSnapshotEvent event})`），在 `ChatController._warmFromCache` 中直接复用已解析的 `SessionSnapshotEvent`。
  - 文件大小检查提前到 `await file.length() > maxBytes`。

---

### P1：根治长对话上滑发热 + 切走后台流叠加（中高收益、中等改动）

#### P1-1：消除 `ChatList._reply` 中的 `dshUiStateFor` O(N²) 线性扫描
- **问题定位 [已验证]**：
  - `app/lib/ui/chat/chat_list.dart:1176-1183`：只要消息正文包含 `dsh-ui` 或 `{`（绝大多数含代码/JSON/LaTeX 的回复均命中），就会调用 `app/lib/ui/chat/dsh_ui/dsh_ui_reply.dart:220-241` 的 `dshUiStateFor`。
  - `dshUiStateFor` 每次执行 `items.indexWhere(...)` 再向后线性扫描至 `items.length`。在长会话里滚动经过 K 条回复即 O(K·N)。
- **修改方案**：
  - 在 `_deriveRows` 或 `ChatRowsCache` 中单次 O(N) 预计算每个相关 `messageId` 的 `dshUiState`（或预存索引与后续状态映射），`_reply()` 中 O(1) 查表。

#### P1-2：收敛切走会话后的后台流保活（防止多任务后台叠加）
- **问题定位 [已验证]**：
  - `app/lib/state/chat_state.dart:645-659`：`ChatController.build()` 用 `ref.keepAlive()` 将切走的会话保活 60 秒；若 `_transcript.running || _pending.isNotEmpty || _autoApprove` 则无限续期。
  - `app/lib/state/chat_state.dart:720-748`：`_quiet`（关闭 `WatchOptions.assistantStream` token 流）仅在 App 退后台 30 秒后触发，**前台切换任务时不会静音旧会话的 token 流**，导致多个运行中任务的 `client.watch`、`RunPulse`（250ms 定时器）和 32ms `_publish()` 在后台持续叠加。
- **修改方案**：
  - 当会话不再是 `currentSessionProvider` 时（非当前活跃查看页），延迟较短时间（如 2–5 秒）将旧会话切入 `quiet`（关闭逐字 `assistantStream`，只保留轮次/状态级控制事件），切回时再恢复 `assistantStream`；仅对空闲会话缩短或及时释放 `keepAlive`。
  - 注意保留待审批/完成通知与宠物气泡依赖的状态更新不受影响。

#### P1-3：缓解长对话上滑反复销毁重建与语法高亮缓存抖动
- **问题定位 [已验证]**：
  - `app/lib/ui/chat/chat_list.dart:914-956`：`CustomScrollView` 未设置 `cacheExtent`（默认仅 250px），且无行组件使用 `KeepAlive`，滚出 250px 即销毁 `State`。
  - `app/lib/ui/chat/render/code_block.dart:252-270`：全局语法高亮 LRU `_chunkSpans` 上限仅 **64 条**，长对话中多代码块场景频繁 miss，在 `CodeBlock.build` 内同步跑 `re_highlight`。
- **修改方案**：
  - 适当增大 `_chunkSpans` LRU 上限（例如 256–512，带字符总预算防止内存膨胀）。
  - 为 `CustomScrollView` 设置合理的 `cacheExtent`（如 600–1000px，需结合内存实测权衡），减少小幅度来回滑动时的销毁/重建。

#### P1-4：精简 `PetLayer._poll` 在无宠物时的每帧开销
- **问题定位 [已验证]**：
  - `app/lib/ui/pets/pet_stage.dart:424-491`：`PetStage` 始终包在 `ChatScreen` 外层，即使未启用宠物，`PetLayer._poll` 仍在每一帧后执行并重新注册 `addPostFrameCallback`。
- **修改方案**：
  - 当未配置/未启用宠物时，不启动 `_poll` 循环（或早退并不再重注册），仅在启用宠物时激活。

---

### P2：长会话流式 O(1) 增量路径 + Markdown 跨挂载缓存（架构级提效）

#### P2-1：流式 32ms 路径去 O(N) 拷贝与全量扫描
- **问题定位 [已验证]**：
  - `packages/dsh_client/lib/src/transcript.dart:290-302`：`_transcript.items` 在有 draft 时每次分配 O(N) `Set<String>` 并拷贝整份 durable 列表。
  - `app/lib/ui/chat/chat_rows_cache.dart:66-91`：`_reuseTail` 从索引 0 开始线性 `identical` 比对至尾部，并复制整份 `_rows` 列表。
  - `app/lib/ui/chat/chat_list.dart:560-630`：`_deriveRows` 在每次 32ms 发布时遍历全部 `s.turns`（L560）和全部 `_rows`（L608 `any`、L619 `for`、L630 `_markFresh`）。
- **修改方案**：
  - `ChatTranscript` 缓存 `durable` 列表与键集合，仅在 durable 真正变化时失效；draft 变化时只更新尾部引用/版本号。
  - `ChatRowsCache` 与 `ChatList._deriveRows` 对纯 draft 文本追加走 O(1) 快速通道：仅替换尾行 `AssistantRow`，跳过 `turns` 与全量 `_rows` 遍历。

#### P2-2：`MarkdownBody` 预处理与 `GptMarkdown` 跨挂载缓存
- **问题定位 [已验证]**：
  - `app/lib/ui/chat/render/markdown_body.dart:531-541, 611-619`：历史消息每次重新挂载、或流式回复每 32ms 更新时，都对全文同步重跑 4 遍正则/行切分（`fenceBareDshUiViews` / `normalizeMath` / `blankLineBeforeTables` / `boldTableHeaders`），且 `GptMarkdown` 的 AST/Span 仅存在 `State` 实例中，无跨挂载 LRU 缓存。
- **修改方案**：
  - 为已完成（非 streaming）消息的 `_prepare()` 结果增加按 `(textHash, length, flags)` 索引的有界 LRU 缓存。
  - 评估在流式阶段仅对末尾未封口段落做增量准备，已稳定段落复用缓存结果。

#### P2-3（可选，实测收益 5–10%）：iOS 毛玻璃性能分级
- **问题定位 [已验证]**：
  - `app/ios/Runner/DshGoChannels.swift:140-141` 未实现 `dsh/performance`，iOS 默认开启 `GlassTier.chrome`（`sigma=18` + 饱和度矩阵）。
- **修改方案**：
  - 实测占比仅 5–10%，排在最后按需处理（如在 `ChatList` 快速滚动/流式期间复用 `GlassSurface.settled` 降级机制，或在低电量/发热态关闭模糊）。

---

## 3. 验证与回归清单

每批修改完成后，按以下清单在 iOS 模拟器（并建议在 `Profile` 模式复核一次）验证：

1. **空闲 60fps 验收（P0 核心验收）**：
   - 运行 `flutter build ios --simulator --config-only --dart-define=DSH_FRAME_PROBE=true`，Xcode Run 后进入已完成任务、收起键盘静置 15 秒。
   - **目标**：`DSH_FRAME_PROBE` 中静置窗口的 `drawCompleted` 降至 **0**（或接近 0），`RefreshRateService._onFrame` 与 `_StatusDotState._sync` 从 Top 栈彻底消失，空闲 CPU 从 **30+%** 降至 **<5%（Profile 下 <1%）**。
2. **打字验收（P0）**：
   - 连续输入英文及中文拼音组合态，观察 Xcode CPU 读数及 `DSH_FRAME_PROBE` 的 `request` / `callbackRegistration` 是否大幅下降。
3. **长对话上滑验收（P1/P2）**：
   - 在含多代码块、JSON/LaTeX 的长会话中，于未触发 800px 分页的区域反复上下滑动（区分 <250px 与 >1 屏），确认无明显掉帧与持续高温。
4. **多任务切换与流式验收（P0/P1/P2）**：
   - 切走运行中任务后，确认后台旧任务不再持续推高前台 CPU；长会话流式回复 CPU 显著低于改前 50–80%。
5. **单元测试（按 `AGENTS.md` 只跑改动相关测试文件）**：
   - 例如：`app/test/chat/composer_*_test.dart`、`app/test/performance/`、`app/test/state/`、`app/test/chat/` 中对应修改模块的测试文件。

---

## 4. 执行台账（2026-12-08 修复 Agent 落盘）

### 4.1 结论
P0-1 → P0-4、P1-1 → P1-4 全部落地；P2 只做了零风险的 transcript durable-key-set 缓存；P2-1（items 契约）、P2-2（Markdown 流式增量）、P2-3（毛玻璃分级）按回归风险未动，待单独立项。

### 4.2 已落地改动
| 条目 | 文件 | 做法 | 状态 |
|------|------|------|------|
| P0-1 | `app/lib/ui/agents/header_agents.dart:182-190`、`app/lib/ui/common/status_dot.dart:89-103` | `AnimatedOpacity(0)` 下的 `StatusDot` 按 `running` 切 `busy/idle`，ticker 随不可见停止；`build` 外层补 `RepaintBoundary` 隔离呼吸重绘。其他 `busy` 点（`bot_avatar`、`account_widgets`）排查确认不是隐藏仍打帧写法 | 落地 |
| P0-2 | `app/lib/performance/refresh_rate.dart:39-52` | 帧回调只在 `Platform.isAndroid` 注册；iOS 的 `setFrameActive` 原生返回 Not-Implemented，空转 Timer 消除 | 落地 |
| P0-3 | `app/lib/ui/chat/composer.dart`、`app/lib/ui/chat/chat_screen.dart` | Composer 改听 `_hasText`（空↔非空才翻转，附件不进 notifier）；palette 改听 `_paletteContent`（面板开关/内容变才通知，含 `_samePalette` 深比较）；`TextField` 包 `RepaintBoundary`；`_Slot.body`/`_Slot.veil` 各加一层，两者是兄弟层不破坏 veil 采样真背景 | 落地 |
| P0-4 | `app/lib/state/session_snapshot_cache.dart`、`app/lib/state/chat_state.dart:480-487` | 文件大小判据提前到 `file.length()`；`read` 直接返回校验后的 `SessionSnapshotEvent`，冷开不再二次 parse | 落地 |
| P1-1 | `app/lib/ui/chat/dsh_ui/dsh_ui_reply.dart`、`app/lib/ui/chat/chat_list.dart` | `dshUiStatesFor` 一次反向扫出全部回复状态，`_reply` 查表 O(1)；`_deriveRows` 在 `onlyDraftChanged` 帧跳过重算，候选只收含 `dsh-ui`/`{` 的回复 | 落地 |
| P1-2 | `app/lib/state/chat_state.dart:693-704,745-776` | `_onViewed` 与退后台 `_onScreen` 两条正交原因合流进 `_reconsiderQuiet`，切走会话 `switchQuietAfter`（3s）后关 `assistantStream`，切回恢复 | 落地 |
| P1-3a | `app/lib/ui/chat/render/code_block.dart:251-290` | LRU 上限 64→256 条 + 2MB 字符总预算双上限，命中分支不做字符计数（LRU 重排不扣减） | 落地 |
| P1-3b | `app/lib/ui/chat/chat_list.dart` | `SliverList.cacheExtent` 在当前 Flutter 构建不存在，未落；滚动行的保活要另做，与 4.3 的 cacheExtent 结论一致 | 未落 |
| P1-4 | `app/lib/ui/pets/pet_stage.dart:424-440` | 无宠物（`_pack == null`）时 `_poll` 早退并把四个 provider 重置为 off，帧循环停掉；`build()` 无条件 `_schedulePoll()`，宠物出现时重新拉起 | 落地 |
| P2-1（部分） | `packages/dsh_client/lib/src/transcript.dart:170-171,294-306,378-387` | durable key set 缓存进 `_durableKeys`，32ms 流式帧不再每帧重算 | 落地 |

### 4.3 未做项（附原因）
- **P1-3b / cacheExtent**：当前 Flutter 构建的 `SliverList` 没有 `cacheExtent` 命名参数（编译报错验证），`CustomScrollView.cacheExtent` 同样缺失；需要升到支持版本或改用 `KeepAlive`/`Extent` 包装，另行处理。
- **P2-1（剩余）**：`ChatTranscript.items` 从"扁平合并列表"改成"durable+draft 分离"是架构级契约改动，会波及十几个调用方与 `chat_rows_cache._reuseTail` 的 `identical` 快路径，单独立项。
- **P2-2**：流式 `_prepareSource` 每帧 hash 必 miss，全文 LRU 缓存收益为零；真收益在"只对末尾未封口段落增量 prepare"，那是 Markdown 解析器层面的改动，风险高，未动。
- **P2-3**：实测 5–10%，按需处理，未动。

### 4.4 证据（测试）
- 跑过的文件（全过）：`chat/dsh_ui/dsh_ui_reply_test.dart`、`chat/code_block_gesture_test.dart`、`chat/chat_rows_cache_test.dart`、`chat/chat_rows_test.dart`、`performance/refresh_rate_test.dart`、`state/chat_snapshot_cache_warm_test.dart`（修过一例断言：read 现在返回 `SessionSnapshotEvent` 而非原始 `Map`）、`chat/session_switch_quiet_test.dart`（新增，覆盖 P1-2 切走/切回静音）、`dsh_client` 的 `transcript_test.dart`、`transcript_reuse_test.dart`、`transcript_projection_cache_test.dart`。
- 唯一失败：`state/chat_snapshot_cache_warm_test.dart` 的 `logout clears...` 是 `hosts_state.dart` 预存的 `CircularDependencyError`，`git stash` 基线（修复前）同样失败，与本次改动无关。
- `dsh_client/transcript_incremental_test.dart` 在 AOT 测试器加载失败，原因是它 `import 'dart:mirrors'`（平台不支持），预存问题，非本次引入。

### 4.5 代码 review 修正（2026-12-08 第二轮）
外部 review 指出的 5 处全部落实：
1. `code_block.dart` 命中分支不再 `_chunkChars -= code.length`（LRU 重排不扣计数）。
2. `chat_screen.dart` 的 `addPostFrameCallback` 补 `if (mounted)`。
3. `composer.dart` 的 `_hasText` 不再追踪 `hasAttachments`；`didUpdateWidget` 里的同步写改为 post-frame `_syncHasText()`，附件变化由父级 `setState` 重建 builder 兜底。
4. `chat_list.dart` 的 `_dshUiStates` 在 `_rowCache.onlyDraftChanged` 帧跳过重算；候选只收含 `dsh-ui`/`{` 的 `AssistantRow`（为空 `const {}`）。
5. `chat_state.dart` 约 946 行 `if (_awayLong && ...)` 补 `|| _viewedAway`。

### 4.6 未验证项
- 真机 CPU 曲线、`DSH_FRAME_PROBE` 复测、长对话上滑、多任务切换的验收（§3 清单 1–4）全部需要 Xcode 模拟器/真机配合，本轮未跑。
- P1-3b 的 cacheExtent 在当前构建不落地，§3 第 3 项的"未触发 800px 分页区域反复滑动"没有对应改动可验。
