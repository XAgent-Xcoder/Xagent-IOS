# iOS 真机 Release 第二阶段性能与发热优化方案（Phase 2）

- **日期**：2026-12-08
- **前置进展**：Phase 1（P0-1/2/3/4、P1-1/2/3a/4、P2-1 `_durableKeys`）已完成并验证：
  - **已彻底解决**：静态空闲 CPU `30+% → 1%`；对话中切到其他页面后立即回落到 `1%`。
- **当前真机 Release 实测残留问题**（iPhone 16 Pro Max 发热明显重于 iPhone 13 Pro）：
  1. 点开输入框不打字 CPU ~30%，打字 70+ ~ 107%；
  2. 对话完成弹窗出现时 CPU ~30%；
  3. 长对话上滑（未触发 800px 分页）发热与占用无明显下降；
  4. 流式输出期间（无论光标是否闪烁）持续 50+ ~ 70+%，真机发烫。

---

## 为什么 iPhone 16 Pro Max（Release）仍烫且比 13 Pro 更严重

1. **120Hz 全局解锁**（`app/ios/Runner/Info.plist:5-6` `CADisableMinimumFrameDurationOnPhone = true` + Impeller）：所有动画、光标平滑淡入淡出、旋转 X、跟底滚动、弹窗滑入均按 **120fps** 驱动渲染管线。
2. **16 Pro Max 像素多 ~28% + A18 Pro 硬顶 120fps**：1320×2868（379 万像素）vs 13 Pro 1170×2532（296 万像素），每帧离屏 `BackdropFilter`、`BackdropVeil` 与光栅化带宽更大；A18 Pro 算力更强会硬撑跑满 120fps（更高持续功耗），而 13 Pro 掉帧反而降低了实际每秒渲染次数。
3. **Phase 1 跳过的大头仍在跑**：上滑零跨挂载 Markdown 缓存 + 250px `cacheExtent`；流式每 32ms 全量 O(N) 扫描 + 全文 Markdown 重解析 + 120fps 逐帧跟底。

---

## Phase 2 改造清单（按收益与安全度排序，可直接落地）

### 模块 A：压低「点框 30% / 打字 70–107% / 弹窗 30%」

#### A1. `DraftStore.save` 去每键内存克隆与广播
- **目标文件**：`app/lib/state/draft_store.dart:76-91`
- **现状**：写盘已有 400ms 防抖，但每次按键仍克隆整个 `state.drafts` Map、排序全部草稿并发射新 `DraftState`（触发 `starPromptSceneProvider` 等下游重算）。
- **改法**：
  - 按键期间仅更新内部可变缓冲 `_pending[key]`（不改 `state`）；
  - 仅在 **空 ↔ 非空翻转 / `flush()`（400ms 防抖到期）/ `clear()` / `forget()` / 会话切换前同步读取** 时才更新 `state`；
  - 提供 `currentDraft(String key)` 供 `ChatScreen._switchDraft` 同步读取最新草稿。

#### A2. `_updatePalette` O(1) 前置短路 + 补齐外层 `RepaintBoundary`
- **目标文件**：
  - `app/lib/ui/chat/chat_screen.dart:278-290`（`_updatePalette`）
  - `app/lib/ui/chat/chat_screen.dart`（`_Slot.header`、`_Slot.composer`）
  - `app/lib/ui/notify/chat_alert_host.dart:113+`（`AlertBannerLayer` 弹窗）
- **改法**：
  1. `_updatePalette()` 顶部增加 O(1) 短路：若 `!_mentions.isOpen && !_input.text.contains('/')` 直接令 `next = null`，普通打字完全跳过 `PaletteContent.of(...)` 字符串切片与解析。
  2. 给 `_Slot.header`、`_Slot.composer`（或 `_ComposerGlass` 外层）及 `AlertBannerLayer` 弹窗卡片外层包 `RepaintBoundary`，防止光标淡入淡出或弹窗滑入动画污染其他图层（验证不破坏玻璃背景采样）。

#### A3. 键盘弹出/聚焦打字期暂降输入条实时模糊
- **目标文件**：`app/lib/ui/chat/composer.dart:588-610`（`_ComposerGlass`）、`app/lib/ui/theme/glass.dart:78-82`
- **现状**：`GlassSurface` 已内置 `settled` 参数（`0` = 不采样 `BackdropFilter`，改用磨砂不透明填充；`1` = 正常玻璃，切换不重建子树）。
- **改法**：当输入条获得焦点或键盘展开（`keyboardInset > 0`）时，将 `_ComposerGlass` 传给 `GlassSurface` 的 `settled` 置为 `0`，收起键盘后恢复 `1`，消除打字/120Hz 光标闪动期间输入栏玻璃的持续离屏采样。

---

### 模块 B：根治「长对话上滑发热」

#### B1. 增大 `ChatList` `cacheExtent`
- **目标文件**：`app/lib/ui/chat/chat_list.dart:914-956`
- **改法**：给 `CustomScrollView` 设置 `cacheExtent: 800`（原默认 250px），大幅减少手指小幅来回上滑时的行组件销毁与重建。

#### B2. 已完成（非流式）消息的 `MarkdownBody._prepare` 跨挂载 LRU 缓存
- **目标文件**：`app/lib/ui/chat/render/markdown_body.dart:526-592`
- **现状**：历史消息每次滚入视口都同步重跑 4 遍全文预处理（`fenceBareDshUiViews`、`normalizeMath`、`blankLineBeforeTables`、`boldTableHeaders`）。
- **改法**：
  - 仅对 `!widget.streaming` 的已完成消息启用进程级有界 LRU 缓存（上限 256 条 + 4MB 总字符预算，**注意命中重排时不重复扣减字符计数**）；
  - Key 为 `(widget.text, widget.reveal, widget.repairBareViews)`；流式消息不写入此缓存，避免 miss。

#### B3. 列表滚动期间利用 `GlassSurface.settled` 暂降顶栏与输入栏实时模糊
- **目标文件**：`app/lib/ui/chat/chat_screen.dart`、`app/lib/ui/chat/chat_header.dart`、`app/lib/ui/chat/chat_list.dart`
- **现状**：长对话上滑时，内容在顶栏 `BackdropGroup`、输入栏 `BackdropFilter`、Dock 背后以 120fps 移动，16 Pro Max 每帧重复采样模糊。
- **改法**：
  - 在 `ChatScreen` 维护 `ValueNotifier<bool> _listScrolling`（由 `ChatList` 的 `ScrollStartNotification` 置 `true`，`ScrollEndNotification` 后延迟 150ms 置 `false`）；
  - 滚动期间将 `ChatHeader` 与 `Composer` 的 `GlassSurface.settled` 设为 `0`（不透明磨砂回退，不触发 `BackdropFilter` 离屏采样），停稳后平滑恢复 `1`。

---

### 模块 C：根治「流式输出 50–70+% 与 16 Pro Max 发烫」

#### C1. 流式合并周期 32ms → 64ms + 120Hz 轻量指示器降帧至 30fps + 流式期降级跟底模糊
- **目标文件**：
  - `app/lib/state/chat_state.dart:1230-1236`（`_schedule`）
  - `app/lib/ui/chat/widgets/whale_tail.dart:126-134`（`_onTick`）
  - `app/lib/ui/chat/chat_list.dart:206-245`（`_glide`）
- **改法**：
  1. `_schedule()` 的流式合并窗口从 `Duration(milliseconds: 32)` 调整为 `Duration(milliseconds: 64)`（~15.6Hz），人类阅读观感依然连贯，但直接砍半流式期间所有状态发布、列表更新与 Markdown 重解析次数。
  2. `WhaleTail._onTick` 增加帧间隔节流：累计 `dt`，达到 `>= 1 / 30` 秒（30fps）时才递增 `_repaint.value++`，在 120Hz 真机上绘制次数降至 1/4，旋转依然平滑。
  3. 流式输出期间（`running == true`）：顶栏/输入栏 `GlassSurface.settled` 置 `0`；并将 `_glide` 节流至 30fps 或仅在内容高度实际增长时步进，避免 120fps 空转。

#### C2. 流式路径 O(1) 尾部增量（零破坏性改造 `durableVersion`，不改 `ChatTranscript.items` 返回契约）
- **目标文件**：
  - `packages/dsh_client/lib/src/transcript.dart`
  - `app/lib/state/chat_state.dart`
  - `app/lib/ui/chat/chat_rows_cache.dart:27-91`
  - `app/lib/ui/chat/chat_list.dart:555-645`
- **现状**：即使只在最后一条回复追加几个字，每帧仍在做 `listEquals`（6 个列表）、`_reuseTail` 从 0 扫到 N、`[...rows]` 拷贝、`_deriveRows` 遍历全部 `s.turns` / `s.items` / `_rows` 与 `_markFresh`。
- **改法（不改变 `ChatTranscript.items` 公开签名，零调用方波及）**：
  1. `ChatTranscript` 维护单调递增 `int durableVersion`（每次 `_durable = null` 或 `_traces = null` 时 `++`；纯 `AssistantChunkEvent` / draft 增量时**不变**），透传到 `ChatState.durableVersion`。
  2. `ChatRowsCache.update` 检测到：
     `previous != null && state.durableVersion == previous.durableVersion && foldTurns == _foldTurns && identical(artifacts, _artifacts) && state.running == previous.running && state.items.length == previous.items.length && identical(state.approvals, previous.approvals) && identical(state.questions, previous.questions) && identical(state.pending, previous.pending) && identical(state.autoAnswered, previous.autoAnswered) && identical(state.commands, previous.commands)`
     时，**跳过全量 `listEquals` 和从 0 开始的 `identical` 扫描**，直接从尾部倒数定位 draft 项（通常仅最后 1–2 项）替换对应行。
  3. `ChatList._deriveRows` 在 `_rowCache.onlyDraftChanged == true` 时走快速返回分支：**跳过 `s.turns` 遍历、`s.items.map`、`_rows.any`、`for (final row in _rows)` 和 `_markFresh` 全量扫描**（纯文本追加不产生新行、不改变 oldest seq、不改变 pending 或 settling）。

#### C3. 流式 `MarkdownBody` 分段冻结（O(L²) → O(L)）
- **目标文件**：`app/lib/ui/chat/render/markdown_body.dart:531-655`
- **现状**：长回复流式生成时，每追加几个字就对整条几千字正文重跑 4 遍全文正则/行切分与 `GptMarkdown` 全量 AST 解析。
- **改法**：
  - 在 `_MarkdownBodyState` 中，当 `widget.streaming == true` 且 `widget.text.length > 600` 时，按安全段落边界（不在未闭合围栏代码块 `` ``` ``/~~~、数学块 `\[...\]` 或表格行内的 `\n\n`）拆分为 `List<String> _frozenBlocks`（只增不改）+ `String _activeTail`（末尾活跃段）；
  - 每个已冻结块单独渲染一次并缓存在 `State`（或各自包 `RepaintBoundary` + `GptMarkdown`，不再随新 token 重建/重解析）；每次 64ms 流式更新只对 `_activeTail` 执行 `_prepare()` 与 `GptMarkdown`；
  - 流式结束（`widget.streaming` 变为 `false`）时切回整段渲染并复用 B2 缓存，保证最终排版与跨段引用 100% 一致。

---

## 推荐执行顺序

1. **第一批（极低风险、最快见效）**：A1 + A2 + A3 + B1 + B2 + C1
2. **第二批（O(1) 流式 + 滚动降糊）**：B3 + C2
3. **第三批（长回复流式 O(L) 分段冻结）**：C3

每批完成后跑对应模块单测（`app/test/chat/`、`app/test/state/`、`packages/dsh_client/test/`），最后直接上 **iPhone 16 Pro Max 真机 Release 构建**对比体感发热与打字/上滑/流式流畅度。
