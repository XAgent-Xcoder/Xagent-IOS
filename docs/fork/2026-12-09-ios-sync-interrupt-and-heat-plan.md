# iOS 会话同步中断与同步期发烫诊断及修复方案

- **日期**：2026-12-09
- **适用工程**：`Xagent-IOS`（`packages/dsh_remote/`、`packages/dsh_client/`、`app/lib/state/`）
- **文档定位**：S1–S4 的问题定位、修改清单与验证标准。**四项已于 2026-12-09 在本仓库 main 分支落地**（见 §0 台账与各项 commit），本文保留作为实施记录与真机验收依据。
- **版本**：v3（12-09 外部 review 修正）。v2 → v3 的改动：① S1 修改方案重写——`_queueEvent` 保持统一发 mux error frame（保住现有 3 个 error frame 单测契约），只在 `RemoteRpcException.retryable == true` 与 `_readFrame` 自身超时时在 `details` 带 `'retryable': true`，补回每块独立超时（单块 20s + 总上限 180s）；② S3 改为在主线程先 `toJson()` 出纯 `Map` frame 再传 `Isolate.run`，不直接传 `SessionSnapshotEvent`（其 `followEpoch.generation` 静态类型为 `Object?`，类型契约不保证可跨 Isolate）；③ §4 纯 Dart 包改用 `dart test`。v2 的 `'RPC_TIMEOUT'` 修正、S2 影响面、S4 仅改远程分支全部保留。v1 的 4 项已保留编号 S1–S4。

---

## 0. 进度台账

| 日期 | 阶段 | 状态 |
|------|------|------|
| 12-08 | 诊断 | ✅ |
| 12-08 | Phase 1 计划 | ✅ |
| 12-08 | Phase 2 计划与执行 | ✅ |
| 12-08 | Phase 2 真机验收 | ✅ |
| 12-09 | 同步中断 + 发烫诊断与方案（v1） | ✅ |
| 12-09 | 方案文档优化（v2，本文） | ✅ |
| 12-09 | 外部 review 修正（v3：S1 设计矛盾/每块超时、S3 跨 Isolate、测试命令） | ✅ |
| 12-09 | S2 删 base64 重编码 | ✅ c6b15b1 |
| 12-09 | S1 超时/分块可重试化 | ✅ fa351de |
| 12-09 | S4 收紧远程首屏窗口 | ✅ e9b7998 |
| 12-09 | S3 解码/编码移出主线程 + 测试补强 | ✅ 19bed78, b317b35 |
| 12-09 | 每任务审查 + 全分支终审（0 Critical/Important） | ✅ |

---

## 1. 现象与核心结论

- **用户现象（iOS 真机 Release）**：拉取会话记录 / 同步对话时，偶发弹出「对话同步中断」（`streamLost: true`，由 `app/lib/state/chat_state.dart:1041, 1050` 设置），且同步过程手机明显发烫。
- **核心结论**：**不是多进程竞争**（iOS 只有一个进程，且未开后台 Isolate，反而是全堵在主 UI 线程）。根本原因两条，互相放大：
  1. **拉取中断**：`tunnel_carrier` 打开流超时仅 15s（`streamControlTimeout`，`tunnel_carrier.dart:223`），大快照分块串行共享 `callTimeout = 65s` 总死线（`tunnel_carrier.dart:222, 957-958`）。超时/单块异常后，错误经 `_readFrame()` 的 `catchError` 或 `open()` 的 `onError` 转成 mux error frame，其 `details` 里**不含 `retryable: true`**（`_queueEvent` 的 `catchError` 是 `details: const {}`，`open()` 只转发 `error.details` 而丢弃 `RemoteRpcException.retryable`）。`session_api._recover()`（`session_api.dart:1209-1222`）的可重试白名单不认这两个 code，也不带 `retryable` 标志，于是 **0 次重试直接判「对话同步中断」**。
  2. **同步发烫**：默认首屏拉取窗口过大（50 轮 / 500 条，`WatchOptions` 默认，`session_api.dart:69-70`；长代码/多工具调用会话可达数 MB），且同一份大快照在**主 UI 线程**连续经历 `base64Decode` → 多余的 `base64Encode` 重编码比对 → `utf8.decode` + `jsonDecode` → 落盘前再次 `toJson()` + `jsonEncode` + `utf8.encode`，既烧烫 CPU 又阻塞主线程诱发超时，形成恶性循环。

---

## 2. 已验证根因与修改清单（按优先级排序）

> 每项标注 **已验证** = 行号与错误码经重核属实。四项修复均已落地 main（见 §0 台账），本节保留实施时的验证依据与修改清单。

### S1. 修复 `tunnel_carrier` 超时与分块传输错误被判“不可重试”（根治「对话同步中断」）

- **目标文件**：
  - `packages/dsh_remote/lib/src/carrier/tunnel_carrier.dart`
  - `packages/dsh_remote/lib/src/channel/rpc_client.dart`（仅读，确认错误码）
  - `packages/dsh_client/lib/src/session_api.dart`（仅读，确认白名单）
- **已验证问题**：
  1. `open()`（`tunnel_carrier.dart:1028-1074`）使用 `_carrier.streamControlTimeout = 15s`。`RemoteRpcClient.call()` 的本地超时抛 `RemoteRpcException('RPC_TIMEOUT', ..., retryable: true, isLocal: true)`（`rpc_client.dart:98-103`），但 `open()` 的 `onError`（L1063-1071）把 mux error frame 的 `details` 设为 `error.details ?? const {}`，**把 `error.retryable` 标志丢弃**，导致 `DshRemoteException.fromJson()`（`mux.dart:621`）拿到的 details 里没有 `retryable`，`_recover()` 白名单（`session_api.dart:1219`）不认，0 次重试。
  2. `_readFrame()`（`tunnel_carrier.dart:933-990`）所有 512KB chunk **共享 1 个 `callTimeout = 65s` 总死线**（L957 `remainingTime = _carrier.callTimeout - watch.elapsed`）。超时后 L960 的 `await _rpc.call(..., timeout: remainingTime)` 同样抛 `RemoteRpcException('RPC_TIMEOUT', ..., retryable: true)`，但被 `_queueEvent` 的 `catchError`（L910-924）吞成 `details: const {}`，同样丢标志。
  3. 真正的协议畸形（非法 UUID、非法 descriptor、乱序块）抛的是 `DshProtocolException`（`errors.dart:75-77`），它**本身就是 `transient`**（`session_api.dart:1217`），但 `_queueEvent` 的 `catchError` 也把它们转成 mux error frame（code 用 `RemoteRpcException` 的 code 或 `'INVALID_MESSAGE'`），绕开了 `_recover()` 的 `DshProtocolException` 白名单，于是这类错误也 0 次重试。
- **修改方案**（v3 重写，按外部 review 修正）：
  1. **`_readFrame()` 改每块独立超时**（v2 漏掉的项，补回）：删除 L957 的共享总死线 `remainingTime = _carrier.callTimeout - watch.elapsed` 后按剩余时间递减的做法，改为每块独立 `timeout: const Duration(seconds: 20)`；另设总上限 `const Duration(seconds: 180)`（`watch.elapsed` 检查），超总限时抛 `RemoteRpcException('RPC_TIMEOUT', 'Remote stream transfer exceeded total budget', retryable: true, isLocal: true)`——**不抛 `DshProtocolException`**，这样 `_queueEvent` 的 `catchError` 会把它转成 code `'RPC_TIMEOUT'` + `retryable: true` 的 error frame（见第 3 条），而不是不可重试的 `'INVALID_MESSAGE'`。
  2. `open()` `onError`：把 `details` 从 `asMapOrEmpty(error.details)` 改为 `{'retryable': error is RemoteRpcException ? error.retryable : false, ...?asMapOrEmpty(error.details)}`，让本地 `RPC_TIMEOUT`（`streamControlTimeout = 15s` 超时）的 `retryable: true` 传到 mux error frame。`streamControlTimeout` 本身不放宽——重试化后 15s 单次失败不再是终结，放宽与否留给真机调参。
  3. `_queueEvent` `catchError`（L910-924）：**保持统一发 mux error frame 的现有契约不变**（`code` 选取逻辑 `error is RemoteRpcException ? error.code : 'INVALID_MESSAGE'` 不动），只把 `details` 从 `const {}` 改为 `error is RemoteRpcException ? {'retryable': error.retryable} : const {}`。真正的畸形块 / 超限 descriptor（`DshProtocolException`）继续发 `'INVALID_MESSAGE'` 且不带 `retryable`，保持不可重试——这类错误重试 6 次没有意义，且保住现有单测的 error frame 断言。
  4. `session_api.dart` 的 `_recover()`：`details['retryable'] == true` 的识别已有（L1219），是主通道；同时加一行 `error.code == 'RPC_TIMEOUT'` 归入 `transient` 作为防御——万一未来某条路径丢了 `retryable` 标志但 code 还在，watch 仍能退避而非 0 次重试。
- **预期测试影响**（v3 修正）：
  - 新增 `packages/dsh_remote/test/stream_transfer_timeout_retryable_test.dart`：① `open()` 15s 超时后 mux error frame 的 `code == 'RPC_TIMEOUT'` 且 `details['retryable'] == true`；② `_readFrame()` 单块 20s 超时后同样 `code == 'RPC_TIMEOUT'` + `retryable: true`；③ `_readFrame()` 总上限 180s 超时后同样可重试；④ 畸形块 / 超限 descriptor 仍发 `'INVALID_MESSAGE'` 且 `details` 无 `retryable`（保住现有契约）。
  - 回归 `packages/dsh_remote/test/stream_transfer_test.dart`：现有 7 个用例全部依赖 mux error frame 被发出（`a malformed chunk`、`oversized descriptor`、`invalid transferred frame` 均断言 `DshRemoteException`，其中后者显式断言 `code == 'INVALID_MESSAGE'`）。v3 的改法只动 `details` 与超时策略、不动 error frame 的发出与 code 选取，**7 个用例全部不受影响**。v2 的“`DshProtocolException` 透传不 emit error frame”设计会让前三个用例的 `items.drain<void>()` 永远等不到 error 而失败，已废弃。

---

### S2. 删掉每 512KB 分块的多余 `base64Encode` 重编码校验（立减同步 CPU）

- **目标文件**：
  - `packages/dsh_remote/lib/src/carrier/tunnel_carrier.dart:685`（RPC 分块路径）
  - `packages/dsh_remote/lib/src/carrier/tunnel_carrier.dart:969`（流分块路径）
- **已验证问题**：
  - L685 `if (bytes.length != expected || base64Encode(bytes) != data)` 与 L969 `if (decoded.length != expected || base64Encode(decoded) != text)` 两处，都在 `base64Decode` 之后紧接着把刚解码出的字节**完整重新编码回 Base64 字符串做全串比对**。下载 5MB 快照等于额外白编码 5MB + 分配 ~6.7MB 临时字符串，全在主 UI 线程。
- **修改方案**：
  - 删掉 `base64Encode(bytes) != data` 与 `base64Encode(decoded) != text`，保留 `bytes.length != expected` 长度校验（`base64Decode` 的 `FormatException` 捕获已保证格式合法，长度校验保证块数完整）。
- **预期测试影响**：
  - **仅一处受影响**：`packages/dsh_remote/test/workspace_upload_test.dart:513` 的 `expect(base64Encode(decoded), data)`。该用例覆盖 `uploadWorkspaceFile`（**上传**路径，用 `harness.remote.transfer.chunk` + `read`），**不是** `_readFrame()`（流分块下载）的 `base64Encode`。S2 只改下载路径的两处，上传路径不动。所以该用例**无需修改**。
  - 回归 `packages/dsh_remote/test/stream_transfer_test.dart`：`new Host chunked frame precedes...`（L36-49）只断言值正确与 `transfer.close` 被调用，不断言 `base64Encode`，不受影响。`a malformed chunk releases the transfer`（L74-84）故意把 `data` 改成 `'!'`，`base64Decode('!')` 仍会抛 `FormatException`，走 `DshProtocolException` 路径，不受影响。

---

### S3. 将大快照 JSON 解码与落盘序列化移出主 UI 线程（根治同步卡顿、发热与连带超时）

- **目标文件**：
  - `packages/dsh_remote/lib/src/carrier/tunnel_carrier.dart:974`（`jsonDecode(utf8.decode(out.takeBytes()))`，流分块路径）
  - `packages/dsh_remote/lib/src/carrier/tunnel_carrier.dart:690-691`（`utf8.decode(out.takeBytes())` + `tryDecodeJson(text)`，RPC 分块路径）
  - `app/lib/state/session_snapshot_cache.dart:77-92`（`write()` 的 `toJson()` + `jsonEncode` + `utf8.encode`）
- **已验证问题**：
  1. `tunnel_carrier.dart:974` 与 L690 的 `jsonDecode` / `utf8.decode` 在主 UI Isolate 同步执行，几 MB 快照直接卡死主线程事件循环数百毫秒至秒级。这是同步卡顿与发烫的最大单一贡献者。
  2. `session_snapshot_cache.dart:78-79` 的 `snapshot.toJson()` + `jsonEncode` + `utf8.encode` 也在主线程。但**受 `maxBytes = 2 * 1024 * 1024` 守卫**（L44、L81）：超过 2 MiB 的快照直接 `return`，不落盘。所以真正能走到 encode 的快照上限 2 MiB，主线程峰值 ~2 MiB encode。仍值得移到后台，但不是主要热点。
- **修改方案**：
  1. `tunnel_carrier.dart`：拼装字节数超过阈值（如 `>= 128 * 1024` 字节）时，用 `await Isolate.run(() => _decodeTransferJson(rawBytes))` 在后台 Isolate 完成 `utf8.decode` + `jsonDecode`。小包保持同步避免 Isolate 启动开销。`Isolate.run` 在 iOS 的 Dart SDK 2.19+ 可用，无需额外依赖。
  2. `session_snapshot_cache.dart:write()`：主线程先执行 `final frame = snapshot.toJson();`（轻的 Map 构造），再 `final bytes = await Isolate.run(() => utf8.encode(jsonEncode(frame)));` 拿回 `Uint8List` 后走现有 tmp + rename 落盘。**不要直接把 `SessionSnapshotEvent` 传进 `Isolate.run`**：它持有 `followEpoch`（`SessionFollowEpoch`），而 `followEpoch.generation` 的静态类型是 `Object?`（`models.dart:1244`，注释 "Kept opaque to avoid a model/transport cycle"）。当前实际赋值是 `MuxGeneration`（`mux.dart:47-56`，`int`/`String` 字段，今天可跨 Isolate），但类型契约不保证未来的赋值都可传——纯 `Map` frame 的入参则 100% 可传，且把真正耗时的 `jsonEncode` + `utf8.encode` 挪到后台。
- **预期测试影响**：
  - 新增 `packages/dsh_remote/test/stream_transfer_isolate_decode_test.dart`：① 大包（>128KB）走后台 Isolate 解码结果与同步路径一致；② 小包（<128KB）仍走同步路径。
  - 回归 `app/test/state/chat_snapshot_cache_warm_test.dart`：现有 **7** 个用例断言 `read()` 结果与 `write()` 落盘，不断言 encode 在主线程。`write` 改 `Isolate.run` 后 `read` 仍读到相同字节，用例不受影响。

---

### S4. 收紧远程客户端首屏拉取窗口（大幅降低单次同步数据量与首屏发热）

- **目标文件**：
  - `app/lib/state/chat_state.dart:913-926`（`_listen()` 里的 `WatchOptions`，**远程分支**）
  - `packages/dsh_client/lib/src/session_api.dart:69-70`（`WatchOptions` 默认值，**不动**）
- **已验证问题**：
  - `_listen()` 的 `WatchOptions`（L916-925）未传 `turnWindow` / `maxMessages`，用默认 `TurnWindow(50, 2)` + `maxMessages: 500`。远程 Host 下，50 轮往往包含数 MB 工具输出与 diff，首屏实际可见不到 2–3 轮，却每次切会话都要整包传输、解码、落盘、构建行索引。
  - `loadOlder()`（L2097-2137）用 `maxMessages: 500, turnWindow: const TurnWindow(50, 2)` 分页拉更早历史，**是上滑触发的按需分页，必须保持**——收紧首屏窗口后，`loadOlder()` 是用户上滑时的兜底。
- **修改方案**：
  - 在 `chat_state.dart:916` 的 `WatchOptions` 中，**仅当远程 Host**（`!isLocal`，需从 `client` 或 `host.kind` 推断）时显式收紧首屏窗口：`turnWindow: const TurnWindow(15, 2), maxMessages: 200`。本地 Host 保持默认（本地引擎无网络传输开销）。
  - `session_api.dart` 的默认值**不动**——`watch_window_test.dart:15-19` 的 `expect(options.maxMessages, 500)` 与 `expect(options.turnWindow?.toJson(), {'minMessages': 50, 'minTurns': 2})` 硬编码了默认值，改动会破坏该用例且影响 web 客户端共享的默认契约。
- **预期测试影响**：
  - 回归 `packages/dsh_client/test/watch_window_test.dart`：两个用例断言默认值与 `watch` 发送的默认值，**都不受影响**（S4 只在 `chat_state._listen` 远程分支显式传参，不改 `WatchOptions` 默认值）。
  - 新增 `app/test/state/chat_state_remote_window_test.dart`：① 远程 Host 下 `_listen` 的 `WatchOptions` 携带 `turnWindow(15,2)` + `maxMessages 200`；② 本地 Host 下不传，用默认。需构造远程 `DshClient` mock。

---

## 3. 实施顺序与依赖

```
S2 (删 base64Encode) ──┐
S1 (超时 retryable) ────┼──→ S3 (Isolate.run 解码) ──→ S4 (收紧首屏窗口)
                       │   (S2 先做，S3 的 Isolate.run
                       │    不需要再处理 base64Encode)
                       └──────────────────────────────────
```

- **S2 最先**：纯删除，无副作用，单测立刻通过。
- **S1 次之**：改错误传递路径，涉及 `_recover()` 白名单，需新增用例。
- **S3 第三**：依赖 S2（后台 Isolate 解码不再做多余 `base64Encode`）。
- **S4 最后**：只改 `chat_state` 远程分支，不影响前 3 项的包级单测。

---

## 4. 验证与回归清单

1. **单元测试（只跑改动相关文件，不跑全量。`dsh_remote` / `dsh_client` 是纯 Dart 包，用 `dart test`；`app/` 用 `flutter test`）**：
   - `cd packages/dsh_remote && dart test test/stream_transfer_test.dart`（S1/S2 回归）
   - `cd packages/dsh_remote && dart test test/stream_transfer_timeout_retryable_test.dart`（S1 新增）
   - `cd packages/dsh_remote && dart test test/stream_transfer_isolate_decode_test.dart`（S3 新增）
   - `cd packages/dsh_remote && dart test test/workspace_upload_test.dart`（S2 回归，确认上传路径未受影响）
   - `cd app && flutter test test/state/chat_snapshot_cache_warm_test.dart`（S3 回归）
   - `cd packages/dsh_client && dart test test/watch_window_test.dart`（S4 回归，确认默认值未动）
   - `cd app && flutter test test/state/chat_state_remote_window_test.dart`（S4 新增）
2. **真机 Release 验收（iPhone 16 Pro Max）**：
   - 连续切换 5–10 个长会话（含大量工具输出/代码块），确认：① 不再轻易弹出「对话同步中断」；② 切会话同步时不再卡顿；③ 机身温度明显不再迅速升高。
   - 若仍偶发「对话同步中断」，**直接查看 App 内 设置 → 诊断 中 `AppErrorSource.session` 的具体异常文本**（`chat_state.dart:1038` 已 `appErrorLog.record`），把 `DshRemoteException` 的 `code` 与 `details` 回传，确认 S1 是否漏了某个错误路径。
3. **兜底采集**：真机出现「对话同步中断」时，「设置 → 诊断」里的底层异常码是 S1 是否生效的最终判据。S1 实施前该码尚未采集（v1 文档已标明），实施后首次复现必须采集。

---

## 5. 未验证项

- S1 的 `_recover()` 白名单加 `RPC_TIMEOUT` 后，**实际退避次数上限**（`session_api.dart:1220` `++_failures >= 6`）是否足够覆盖弱网抖动，需在真机确认。6 次退避用 `mux.options.retryCaps` 的阶梯，若 `retryCaps` 未配置则用默认阶梯（`mux.dart` 的 `MuxOptions.retryCaps`）。
- S3 的 `Isolate.run` 阈值 128KB 是经验值，未在真机测量小包/大包的 Isolate 启动开销与同步 decode 的耗时拐点。实施后可在 `app/lib/state/` 加一个 `IsolateDecodeBench` 测量后调整。
- S4 的 `TurnWindow(15, 2)` + `maxMessages: 200` 是估算值，未在真机测量对首屏可渲染内容的影响。若 15 轮仍不够覆盖首屏，需放宽到 20–30。
