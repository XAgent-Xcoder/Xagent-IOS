<p align="center">
  <img src="Xagent-Logo/02_PNG/app-icon/rounded-preview-256w.png" width="80" alt="Xagent 图标">
</p>

<h1 align="center">Xagent for iOS</h1>

<p align="center"><strong>任务在电脑继续跑，需要你时手机会提醒。</strong></p>

<p align="center">
  电脑、iPhone 和 Android 打开同一条 Agent 会话，离开电脑也能接着做。<br>
  待审批、待回答或任务完成时，手机会主动提醒。iPhone 的锁屏和灵动岛还能显示进行中的任务。
</p>

<p align="center">
  <a href="#安装-ios">安装 iOS</a> ·
  <a href="#快速开始">连接电脑</a> ·
  <a href="https://github.com/XAgent-Xcoder/Xagent">Xagent 桌面插件</a> ·
  <a href="https://github.com/XAgent-Xcoder/Xagent-Android">Android 客户端</a> ·
  <a href="#从源码运行">从源码运行</a>
</p>

<p align="center">
  <a href="docs/assets/readme/session.jpg"><img src="docs/assets/readme/session.jpg" width="30%" alt="继续电脑上的 Codex 会话"></a>
  <a href="docs/assets/readme/agents.jpg"><img src="docs/assets/readme/agents.jpg" width="30%" alt="选择 DSH、Codex 或 Claude Code"></a>
  <a href="docs/assets/readme/diff.jpg"><img src="docs/assets/readme/diff.jpg" width="30%" alt="逐行查看 Agent 的代码改动"></a>
</p>

<p align="center"><sub>继续电脑会话 · 选择 Agent · 查看代码差异</sub></p>

## 从发起任务到检查结果

### 电脑、iPhone 和 Android 继续同一条会话

电脑上用 Codex 或 Claude Code 跑着任务时，可以在手机里打开同一个工作区和同一条会话，查看历史、继续追问或回答 Agent 的提问。要从手机发起新任务，选好电脑、工作区和 Agent 即可。任务仍在电脑上执行。

| Agent | 会话来源 |
| --- | --- |
| **DeepSeek Harness（DSH）** | 电脑上的原生 DSH 工作区和会话 |
| **Claude Code** · **Codex** | Xagent 桌面插件托管的会话，电脑需安装并配置对应 Agent |

模型列表由当前主机返回。模型切换、推理强度和会话操作按主机实际提供的能力显示。

### 需要处理时，手机会提醒

开启通知并完成主机与服务端配置后，任务待审批、待回答或完成时可收到系统提醒。点通知即可回到原会话，查看请求、继续回答或检查结果。

### 从锁屏和灵动岛看进度

Live Activity 可在锁屏和支持灵动岛的 iPhone 上显示运行中、待审批、待回答等任务状态。活动创建后，后台状态更新通过 APNs 投递。

<p align="center">
  <a href="docs/assets/readme/live-activity-island-compact.jpg"><img src="docs/assets/readme/live-activity-island-compact.jpg" width="30%" alt="主屏幕上的紧凑灵动岛显示 Xagent 待回答"></a>
  <a href="docs/assets/readme/live-activity-island-expanded.jpg"><img src="docs/assets/readme/live-activity-island-expanded.jpg" width="30%" alt="长按展开的灵动岛显示 Xagent 待回答"></a>
  <a href="docs/assets/readme/live-activity-lock-screen.jpg"><img src="docs/assets/readme/live-activity-lock-screen.jpg" width="30%" alt="锁屏上的 Xagent 实时活动卡片显示待回答"></a>
</p>

<p align="center"><sub>同一条任务的「待回答」状态 · 紧凑灵动岛 / 展开灵动岛 / 锁屏实时活动 · iPhone 17 Pro 模拟器实拍</sub></p>

### 回到会话处理审批和检查交付

在对话里点执行状态，展开本轮工具调用和耗时。Agent 请求权限时，可以先查看待执行的操作，再决定是否允许。任务结束后，打开改动的文件列表检查代码差异，或预览 Agent 交付的 Markdown、图片等文件。可用操作取决于主机提供的能力。

<p align="center">
  <a href="docs/assets/readme/trajectory.jpg"><img src="docs/assets/readme/trajectory.jpg" width="30%" alt="在对话内展开本轮执行轨迹"></a>
  <a href="docs/assets/readme/approval.jpg"><img src="docs/assets/readme/approval.jpg" width="30%" alt="在对话内查看待执行的操作并处理审批"></a>
  <a href="docs/assets/readme/delivery.jpg"><img src="docs/assets/readme/delivery.jpg" width="30%" alt="在手机上打开 Agent 交付的 Markdown 文件"></a>
</p>

<p align="center"><sub>执行轨迹 · 权限审批 · 交付文件预览</sub></p>

## 目录

- [安装 iOS](#安装-ios) · [连接电脑](#快速开始)
- [系统架构](#系统架构) · [核心技术设计](#核心技术设计) · [开发者从哪里读代码](#开发者从哪里读代码)
- [从源码运行](#从源码运行) · [工程验证](#工程验证) · [上游、许可与反馈](#上游许可与反馈)

## 安装 iOS

| 安装方式 | 怎么开始 |
| --- | --- |
| **申请内测** | 联系 [XAgent-Xcoder](https://github.com/XAgent-Xcoder) 获取内测包和本批次的安装说明。 |
| **从源码安装** | 在 Mac 上下载或克隆本仓库，先选模拟器或真机方案，再按[从源码运行](#从源码运行)配置。 |

## 快速开始

1. **电脑**：在 DeepSeek Harness 的插件管理中输入 `https://github.com/XAgent-Xcoder/Xagent.git`，安装 Xagent 插件后重启 DSH。
2. **插件**：打开 Xagent 插件页，选择「使用 Xcodex 账号登录」。使用 Claude Code 或 Codex 前，先在电脑上安装并配置相应 Agent。
3. **手机**：安装并打开 Xagent，用同一个账号登录，选择电脑和工作区。打开一条已有会话，或者新建会话并选择 Agent。

指定桌面插件版本可在 [插件 Releases](https://github.com/XAgent-Xcoder/Xagent/releases) 获取。电脑未出现在手机列表时，先检查插件是否在线以及两端的登录账号。

### 通过 SSH 直连 DSH

如果电脑或服务器已提供 SSH，在「管理远程主机」添加 SSH 主机并核对主机指纹。托管启动会在远端启动 `dsh web`，只连接模式复用现有 DSH 实例。Claude Code 和 Codex 的插件托管会话通过上面的 Xcodex 远程路径发现和创建。 [SSH 连接实现](app/lib/remote/ssh/ssh_link.dart)

## 系统架构

本仓库交付 iPhone / iPad 客户端。Flutter 管理界面、会话状态与本地缓存，Swift 负责系统通知和 Live Activity。工作区及 Agent 进程由电脑端持有，桌面插件与远程服务位于 [Xagent 仓库](https://github.com/XAgent-Xcoder/Xagent)。

```mermaid
flowchart TB
    app["iOS · Flutter 客户端"]
    native["iOS · Swift 与 Widget"]
    service["Xagent 远程服务"]
    host["工作电脑 · DSH 与 Xagent 插件"]
    apns["Apple 推送服务"]
    app <-->|平台通道| native
    app <-->|设备发现与信令| service
    service <-->|主机上线与信令| host
    app <-->|Noise 会话隧道或 SSH| host
    host -->|任务状态| service
    service -->|通知与活动更新| apns
    apns -->|系统投递| native
```

## 核心技术设计

### 会话与审批怎样同步

原生 DSH 使用 `session/create`。Claude Code 和 Codex 由插件托管，通过 `managedAgent/create` 返回主机会话 ID。创建草稿以操作 ID 关联同一次请求，切换到手机时按主机已有会话继续。

```mermaid
sequenceDiagram
    participant UI as Flutter 会话
    participant SDK as DshClient / DshMux
    participant Host as DSH / Xagent 插件
    UI->>SDK: 打开已有会话
    SDK->>Host: session/follow
    Host-->>SDK: 快照和后续增量
    SDK-->>UI: 更新对话
    Host-->>SDK: $events 下发审批或提问
    SDK-->>UI: 显示待处理请求
    UI->>SDK: 允许、拒绝或回答
    SDK->>Host: $events/result（eventId 与当前 clientId）
```

- **重连就绪**。每次连接重新打开 `$events`，收到 `ready` 后建立新的连接世代。审批结果绑定当前世代的 `clientId`。 [Mux 实现](packages/dsh_client/lib/src/mux.dart)
- **历史和增量**。`session/follow` 以快照开始。持久事件按 `seq` 去重，缺口通过 `session/page` 补齐或触发重同步。流式输出的 revision 跳变也会触发重同步。 [会话流实现](packages/dsh_client/lib/src/session_api.dart)
- **首屏恢复**。有缓存时先展示已保存的会话快照，再用主机快照和事件追平。排查时分别观察内容首屏、连接就绪与最新消息到达。 [快照缓存](app/lib/state/session_snapshot_cache.dart)

### 连接路径与信任

Xcodex 远程连接通过服务端发现主机与交换信令。客户端按网络和主机能力协商 LAN / WebRTC P2P、TURN 或 WebSocket 中继。会话使用 `Noise_IK_25519_ChaChaPoly_SHA256`。客户端固定主机身份公钥，密钥不匹配时终止连接。SSH 是独立入口，通过 SSH 隧道接入 DSH。 [远程账户与选路](packages/dsh_remote/lib/src/account/remote_account.dart)

### 前台会话与后台状态

会话流用于 App 连接主机时同步聊天和审批。后台通知由服务端经 APNs 发送。普通通知使用 **设备 token**。Live Activity 在手机端创建，按 Host 的 `runRef` 关联本轮任务并登记独立的 **活动 token**，由 Widget Extension 展示锁屏和灵动岛状态。两条链路需要分别验收。 [活动跟踪](app/lib/state/host_live_activity_state.dart) · [联调记录](docs/fork/xagent-ios-live-activity-handoff.md)

### 开发者从哪里读代码

| 链路 | 入口与职责 |
| --- | --- |
| **启动和设备** | [main.dart](app/lib/main.dart) 装配 Flutter / Riverpod。[hosts_state.dart](app/lib/state/hosts_state.dart) 管理远程账号和设备。[connection_state.dart](app/lib/state/connection_state.dart) 根据选中的主机绑定连接，网络变化或回前台时触发检查。 |
| **传输和协议** | [relay_backend.dart](app/lib/remote/relay/relay_backend.dart) 管理连接生命周期。[RemoteAccount](packages/dsh_remote/lib/src/account/remote_account.dart) 选择数据通道并建立 Noise 会话。[RemoteTunnelCarrier](packages/dsh_remote/lib/src/carrier/tunnel_carrier.dart) 管理隧道可用性和重连。[DshMux](packages/dsh_client/lib/src/mux.dart) 在链路上复用 RPC 和事件流，并等待 `$events` 就绪。 |
| **创建和同步会话** | 托管 Agent 经 [managed_agents_state.dart](app/lib/state/managed_agents_state.dart) 调用 `managedAgent/create`，使用工作区、Agent ID 和操作 ID。原生 DSH 使用 `session/create`。[session_activation.dart](packages/dsh_client/lib/src/session_activation.dart) 打开 `session/follow`，[chat_state.dart](app/lib/state/chat_state.dart) 应用事件，[session_snapshot_cache.dart](app/lib/state/session_snapshot_cache.dart) 持久化快照。 |
| **普通推送与实时活动** | [apns_registration_state.dart](app/lib/state/apns_registration_state.dart) 处理普通通知注册。[host_live_activity_state.dart](app/lib/state/host_live_activity_state.dart) 按 Host 的 `runRef` 跟踪活动并登记独立的活动 token。[SystemActivityRunner.swift](app/ios/Runner/SystemActivityRunner.swift) 负责 ActivityKit 的创建和更新，[LiveActivityWidget](app/ios/LiveActivityWidget/) 负责锁屏和灵动岛的呈现。 |

改动会话协议时，同时核对 [iOS 托管 Agent 协议说明](docs/managed-agent-mobile.md)和桌面插件的网关。排查回前台慢时，可从[会话恢复实施记录](docs/fork/2026-12-01-ios-remote-session-recovery.md)区分本地缓存首屏、传输恢复和主机数据追平。排查锁屏状态时，沿[活动订阅与 APNs 交接说明](docs/fork/xagent-ios-live-activity-handoff.md)追踪设备 token、活动 token 和状态上报。

## 从源码运行

### 准备构建环境

需要 macOS、Xcode，以及内置 Dart SDK 满足 [`app/pubspec.yaml`](app/pubspec.yaml) 中 `^3.13.5` 约束的 Flutter SDK。先用 `flutter doctor -v` 检查工具链。本项目的 Xcode 工程引用 Flutter 生成的 Swift Package，按现有 workspace 构建。

```bash
git clone https://github.com/XAgent-Xcoder/Xagent-IOS.git
cd Xagent-IOS/app
flutter pub get
```

### 选用哪种 Apple 开发者账号

| 目标 | 账号与限制 |
| --- | --- |
| **在模拟器运行** | 不需要加入付费计划，也无需为模拟器配置真机 provisioning profile。适合验证连接、会话和 UI。 |
| **在自己的 iPhone / iPad 调试** | 可用免费的 Apple Account，在 Xcode 中选择 **Personal Team**。Apple 当前限制为 10 个 App ID、3 台设备、每台最多安装 3 个此类 App。描述文件 7 天到期，需重新签名安装。没有 Push Notifications 能力，因此这个签名方案不用于 APNs 和后台 Live Activity 更新联调。 |
| **验证 APNs 或对外分发** | 使用有权限的 **Apple Developer Program** 团队。美国年费为 99 美元，实际价格以注册地区为准。有权限的团队可配置 Push Notifications，使用 TestFlight、App Store 或已登记设备的分发方式。加入已有团队的开发者使用该团队授权。 |

Apple 官方说明：[Personal Team 限制](https://developer.apple.com/help/account/basics/about-your-developer-account/) · [iOS 能力支持](https://developer.apple.com/help/account/reference/supported-capabilities-ios/) · [开发者计划与费用](https://developer.apple.com/programs/)。

### 模拟器

启动 iOS Simulator，进入 `app/` 执行以下命令，把 `SIMULATOR_ID` 换成 `flutter devices` 输出中的模拟器 ID。

```bash
flutter devices
flutter run -d SIMULATOR_ID
```

### 真机签名

1. 在 `app/` 下先执行 `flutter build ios --simulator` 生成 Flutter 的 iOS 构建文件，然后打开 `ios/Runner.xcworkspace`。
2. 在 **Signing & Capabilities** 为 `Runner` 和 `LiveActivityWidget` 都选择自己的 Team，启用自动签名，并替换仓库里的 Bundle ID。扩展 ID 以主应用 ID 为前缀，例如主应用用 `com.example.xagent`，扩展用 `com.example.xagent.LiveActivityWidget`。当前工程的 Widget Debug 和 Release 使用 iOS 17.0 部署目标，带扩展的首次联调请选 iOS 17 或更新系统。
3. **Personal Team** 在自己的本地 Debug 配置中移除 `Runner` 的 Push Notifications 能力，确保该配置引用的 entitlement 不含 `aps-environment`。调整只用于本地调试，发布配置继续使用推送能力。
4. 在 Xcode 中选择连接的真机和 `Runner` scheme。按设备提示信任 Mac、启用 **Developer Mode**，再点 **Run**。安装方式见 [Apple 的 Developer Mode 指南](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device)。

### APNs 联调与打包

- **APNs 联调**：付费团队在主应用 Bundle ID 上启用 Push Notifications。当前 `RunnerDebug.entitlements` 使用 `development`，`RunnerRelease.entitlements` 使用 `production`。以签名后 App 的实际 entitlement 为准，再让自己部署的 Xagent 服务端 `DSH_APNS_ENVIRONMENT`、`DSH_APNS_BUNDLE_ID` 和签发推送密钥的团队与这份构建匹配。只换成本地 Bundle ID 后，官方服务端的推送配置不会跟着变。APNs 私钥留在服务端。
- **给已登记的设备**：用付费团队登记测试设备，归档后用 Xcode Organizer 选择对应的设备分发方式。IPA 的签名和描述文件决定哪些设备能安装。 [Apple 注册设备分发指南](https://developer.apple.com/documentation/xcode/distributing-apps-to-your-development-devices)
- **发布到 TestFlight / App Store**：在 App Store Connect 创建与主应用 Bundle ID 对应的 App 记录，检查构建号和当前上传 SDK 要求。在 Xcode 选择 `Runner`，执行 **Product → Archive**，再从 Organizer 上传。Apple 处理构建后，在 App Store Connect 分配内测或提交审核。 [Apple 上传构建说明](https://developer.apple.com/help/app-store-connect/manage-builds/upload-builds/)

## 工程验证

业务层往 UI 层的依赖由 [导入方向测试](app/test/arch/import_direction_test.dart) 守卫。Flutter 测试覆盖托管 Agent 创建、快照缓存和活动状态。远程包还单独覆盖 [Relay 数据通道](packages/dsh_remote/test/relay_attach_test.dart) 和 [APNs 注册协议](packages/dsh_remote/test/ios_apns_register_test.dart)。

在 `app/` 下按改动选择测试，目录中的用例不依赖真实 APNs 凭据。后台投递仍需用匹配的签名、服务端和真机完成锁屏联调。

```bash
flutter test test/chat/managed_agent_creation_test.dart
flutter test test/state/session_snapshot_cache_test.dart
flutter test test/notify/host_live_activity_test.dart
```

## 上游、许可与反馈

Xagent for iOS 由 [XAgent-Xcoder](https://github.com/XAgent-Xcoder) 维护，源于 [ccch1mneyyy](https://github.com/ccch1mneyyy) 的 [dsh-go](https://github.com/ccch1mneyyy/dsh-go)，是独立维护的社区 iOS 衍生版本。

- 代码采用 [AGPL-3.0](LICENSE)，派生代码保留上游版权与许可声明。第三方代码、字体和素材见 [第三方声明](THIRD_PARTY_NOTICES.md)。上游鱼尾标识、Deepy、鲸娘等品牌和美术素材适用各自的权利条款。
- 公开发布衍生版本前，请按上游 fork 条款联系原作者，并在仓库说明、应用「关于」页和发布页保留主仓库与作者署名。
- 匿名使用统计默认关闭。自定义构建可通过 `--dart-define=DSH_USAGE_ENDPOINT=<URL>` 显式启用。
- 欢迎提交 Pull Request，文档、翻译、测试、修复和功能改进都欢迎。想讨论想法或反馈问题，也可以先开 Issue。 [Pull Requests](https://github.com/XAgent-Xcoder/Xagent-IOS/pulls) · [Issues](https://github.com/XAgent-Xcoder/Xagent-IOS/issues)
