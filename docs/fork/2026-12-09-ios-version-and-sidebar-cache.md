# iOS 版本管理统一与侧边栏连接期历史缓存修复

- **日期**：2026-12-09
- **适用工程**：`Xagent-IOS`（`app/ios/Runner/`、`app/ios/Runner.xcodeproj/`、`app/lib/state/`）
- **状态**：代码已全部落地（按用户要求：写文档记录 → 只改代码，暂不跑测试）

---

## 0. 进度台账

| 编号 | 工作项 | 状态 | 改动文件 |
|------|--------|------|----------|
| V1 | iOS 原生 `dsh/update` 实现 `info` 方法直读 `Bundle.main` 版本号 | ✅ 已改代码（待测） | `app/ios/Runner/DshGoChannels.swift` |
| V2 | 同步 `AppInfo.version` 编译期兜底值与 `pubspec.yaml` 一致（已升至 `1.0.16+1`） | ✅ 已改代码（待测） | `app/pubspec.yaml`、`app/lib/state/app_info.dart` |
| V3 | 对齐 `LiveActivityWidget` 与 `RunnerTests` 的 `CURRENT_PROJECT_VERSION` 为 `$(FLUTTER_BUILD_NUMBER)` | ✅ 已改代码（待测） | `app/ios/Runner.xcodeproj/project.pbxproj` |
| C1 | 修复侧边栏在连接服务器 / 等待 `session/list` 期间不显示磁盘历史缓存 | ✅ 已改代码（待测） | `app/lib/state/sessions_state.dart` |
| H1 | 修复建联后侧边栏主机列表为空 & 设置「远程主机」卡在「没能获取主机列表」 | ✅ 已改代码（待测） | `app/lib/state/hosts_state.dart`、`app/lib/state/connection_state.dart`、`app/lib/ui/remote/host_switcher.dart`、`app/lib/ui/remote/remote_screen.dart` |
| U1 | 服务端新增公开 `GET /ios/latest.json` 热读磁盘 JSON（免重启发版） | ✅ 已改代码（待测） | `../Xagent/apps/server/src/server.ts`、`../Xagent/apps/server/src/main.ts` |
| U2 | iOS 客户端实现 `IosUpdateChecker` / `iosUpdateProvider` + 接入全部触发点（启动弹窗、设置「有新版本」徽标、关于页「检查更新」与 App Store 弹窗） | ✅ 已改代码（待测） | `app/lib/update/ios_checker.dart`、`app/lib/state/ios_update_state.dart`、`app/lib/ui/update/update_sheet.dart`、`update_launch_check.dart`、`update_tiles.dart`、`app/lib/ui/settings/settings_screen.dart`、`about_page.dart` |
| U3 | 将「关于 AgentPort」/「AgentPort 原作者」统一改为「关于 Xagent」/「Xagent 原作者」（中英双语） | ✅ 已改代码（待测） | `app/lib/l10n/{parts/hub_,app_,gen/app_localizations_}*.{arb,dart}` |

---

## 1. iOS 版本管理统一（V1–V3）

### 1.1 问题背景（已验证）
- **App Store / TestFlight** 读取 `Info.plist` 中的 `CFBundleShortVersionString`（`$(FLUTTER_BUILD_NAME)`）与 `CFBundleVersion`（`$(FLUTTER_BUILD_NUMBER)`），源自 `app/pubspec.yaml`（`1.0.15+1`）。
- **App 内（「设置 → 关于」与更新对比）** 读取 `appUpdateProvider.current`，由 `ChannelUpdateInstaller.installedApp()` 调用 `dsh/update` 通道的 `info` 方法获取。iOS 端此前将 `dsh/update` 整条通道放进 `stubChannelNames` 返回 `FlutterMethodNotImplemented`，导致 Dart 永远回退到 `AppInfo.version` 里硬编码的 `defaultValue: '1.0.2+1'`，从而出现 App Store 与 App 内版本号不一致。
- `app/ios/Runner.xcodeproj/project.pbxproj` 中 `LiveActivityWidget`（Debug/Release）与 `RunnerTests`（Debug/Release/Profile）共有 5 处硬编码 `CURRENT_PROJECT_VERSION = 1;`，递增 Build 号后会导致主 App 与扩展版本号不一致，触发 App Store Connect 校验警告或拒审。

### 1.2 设计与修改方案
1. **单一真相源**：全仓唯一版本号入口为 `app/pubspec.yaml` 的 `version: <major>.<minor>.<patch>+<build>`；禁止在 Xcode UI 手动改版本号。
2. **V1（运行时直读原生 Bundle）**：在 `app/ios/Runner/DshGoChannels.swift` 将 `"dsh/update"` 移出 `stubChannelNames`，注册 `updateChannel` 处理 `info` 方法，直接返回 `Bundle.main.infoDictionary` 的 `CFBundleShortVersionString`（`versionName`）与 `CFBundleVersion`（`versionCode` 整型）；该通道其余 Android 专属方法仍返回 `FlutterMethodNotImplemented`。
3. **V2（编译期兜底对齐）**：将 `app/lib/state/app_info.dart:9` 的 `defaultValue` 从 `'1.0.2+1'` 更新为 `'1.0.15+1'`（与 `pubspec.yaml` 一致）。
4. **V3（主 App 与扩展构建号联动）**：将 `app/ios/Runner.xcodeproj/project.pbxproj` 中 5 处硬编码 `CURRENT_PROJECT_VERSION = 1;` 统一改为 `CURRENT_PROJECT_VERSION = "$(FLUTTER_BUILD_NUMBER)";`。

### 1.3 发版标准流程
1. 修改 `app/pubspec.yaml` 中的 `version: X.Y.Z+B`（如 `1.0.16+2`），同步更新 `AppInfo.version` 兜底值并打 Git tag（如 `ios-v1.0.16+2`）。
2. 执行 `cd app && flutter build ios --release --config-only`（或 `flutter build ipa --release`），自动刷新 `Generated.xcconfig` 并同步主 App 与 `LiveActivityWidget`。
3. 在 Xcode Archive / Transporter 上传 TestFlight / App Store；上架后同步更新 `https://agent.xcodex.vip/ios/latest.json`。

---

## 2. 侧边栏连接服务器期间展示磁盘历史记录修复（C1）

### 2.1 问题背景（已验证）
- `f691e23` 仅在 `SessionsController.build()` 的 `conn == null` 分支读取磁盘缓存 `_cachedSessionList`。
- 真机冷启动或重连时，在 `relayAccountProvider` 尚未就绪前 `conn == null` 读到空列表 `[]`；随后连接开始建立（`readListLiveConnectionProvider != null`，但远程 `session/list` 仍在路上）：
  1. `ref.listen(relayAccountProvider)` 里的 `_warmSessionList()` 看到 `readListLiveConnectionProvider != null` 直接 `return`；
  2. `conn != null` 主分支从不读磁盘缓存，直接 `await client.listSessions()`；
  3. `_warmSessionList()` 读完磁盘后检查 `if (state.hasValue && !state.isLoading)`，在 `isLoading` 期间直接丢弃结果。
- 结果：`drawerScopeProvider` 拿到空列表返回 `null`，侧边栏在连接服务器的整个窗口里只显示 `_SkeletonList()` 骨架屏。

### 2.2 修改方案（`app/lib/state/sessions_state.dart`）
1. 在 `SessionsController.build()` 的 `conn != null` 分支，若当前还没有权威在线列表（`_origin == null && host.kind == HostKind.relay`），在等待 `_load(...)` 返回前并行启动 `_warmWhileLoading(r, host, seq)`：
   - 读取 `_cachedSessionList(r, host)`；
   - 若结果非空、仍 mounted、`seq == _loadSeq` 且权威列表尚未落地（`_origin == null`），则发布 `state = AsyncData(r.read(readListCacheProvider).stamp(cached, null, Object()))`；
   - 因未盖 `(identity, conn.client)` 印章，`drawerScopeProvider` 走 `validSource == false` 离线只读兜底分支立刻渲染历史列表；待 `_load(...)` 返回后自动替换为权威在线列表。
2. 修复 `ref.listen(relayAccountProvider)` 与 `_warmSessionList()`：
   - 去掉 `readListLiveConnectionProvider != null` 的过早拦截和 `!state.isLoading` 的丢弃条件，统一以 `_origin != null`（是否已拿到本主机权威在线列表）作为唯一护栏；未拿到在线列表前均允许把磁盘缓存发布为只读占位。

---

## 3. 待验证项（本次按要求只改代码不做测试）

- 编译与单测：`flutter test app/test/state/session_list_cache_test.dart` 及 Xcode 真机/模拟器编译尚未运行。
- 真机验收：
  1. 改 `pubspec.yaml` 版本号并运行 `flutter build ios --release --config-only` 后，确认 Xcode Archive 中主 App 与 `LiveActivityWidget` 版本号一致，且 App 内「设置 → 关于」实时显示相同版本与构建号；
  2. 杀掉 App 冷启动或切后台重连，确认侧边栏在连接服务器期间立即可见上次缓存的历史会话列表。
