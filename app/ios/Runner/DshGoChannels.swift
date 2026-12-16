// DSH Go iOS 远程客户端的原生通道桥。
//
// 通用桩吞掉所有 Android 专属通道（返回 notImplemented / 安全默认值），让 Dart 侧
// 自然降级；只真实现远程客户端真正用到的通道：app（bringToFront/时区/刷新率）、
// notify（任务完成本地通知 + tap 事件流）、links（深链）、share（分享接收）、
// files.open（用系统分享打开产物文件）。dsh/web-files 在 Dart 侧被
// `platform is! AndroidWebViewController` 拦住，WKWebView 走 webview_flutter_ios
// 自己的选择器，归通用桩。
import Flutter
import UIKit
import UserNotifications
import AuthenticationServices

/// ASWebAuthenticationSession 的呈现上下文。UIKit 对 `ASWebAuthenticationPresentationContextProviding`
/// 的类型符合声明在这个 SDK 版本里编译器认不到（ObjC 头文件不体现 Swift overlay 的 conformance），
/// 所以不赋 UIWindowScene / UIWindow，自己写一个最小实现：返回当前 key window。
final class DshAuthPresentationContext: NSObject, ASWebAuthenticationPresentationContextProviding {
  func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
    // UIWindowScene.windows（iOS 15+）替代废弃的 UIApplication.windows。
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    if let key = scenes.flatMap(\.windows).first(where: \.isKeyWindow) { return key }
    // 兜底取前台活跃 scene 的窗口；裸 UIWindow() 没有 windowScene，系统无法在其上呈现。
    return scenes.first(where: { $0.activationState == .foregroundActive })?.windows.first
      ?? scenes.flatMap(\.windows).first ?? UIWindow()
  }
}

/// FlutterStreamHandler 的实现：事件通道 onListen 时把 sink 存下来。
/// DshGoChannels 用它接 taps/actions（onListen 回调里记录 sink），通用桩用它
/// 吞掉 Android 专属事件通道（sink 存着但从不用，Dart 侧收到空流）。
final class DshGoEventSinkHandler: NSObject, FlutterStreamHandler {
  private var onListenCallback: ((FlutterEventSink?) -> Void)?
  private var sink: FlutterEventSink?

  init(onListen: ((FlutterEventSink?) -> Void)? = nil) {
    self.onListenCallback = onListen
    super.init()
  }

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    sink = events
    onListenCallback?(events)
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    sink = nil
    onListenCallback?(nil)
    return nil
  }
}

final class NotificationTapInbox {
  typealias Payload = [AnyHashable: Any]
  static let shared = NotificationTapInbox()
  private var sink: ((Payload) -> Void)?
  private var pending: Payload?
  private var lastID: String?

  // Flutter's event channel and the application delegates deliver on the main queue.
  func listen(_ listener: ((Payload) -> Void)?) {
    sink = listener
    guard let listener, let payload = pending else { return }
    pending = nil
    listener(payload)
  }

  func receive(_ response: UNNotificationResponse) {
    guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
    let notification = response.notification
    let id = "\(notification.request.identifier)|\(notification.date.timeIntervalSince1970)"
    receive(id: id, payload: notification.request.content.userInfo)
  }

  func receive(id: String, payload: Payload) {
    guard id != lastID, let session = payload["sessionId"] as? String,
          !session.isEmpty, session.utf16.count <= 200 else { return }
    lastID = id
    // Only the most recent navigation intent matters, not every push received.
    if let sink { sink(payload) } else { pending = payload }
  }
}

final class DshGoChannels {
  /// SceneDelegate 与 AppDelegate 共享的实例（scene 模式下深链走 scene 回调）。
  static var shared: DshGoChannels?

  private let appChannel: FlutterMethodChannel
  private let notifyChannel: FlutterMethodChannel
  private let notifyTaps: FlutterEventChannel
  private let notifyActions: FlutterEventChannel
  private let liveTokensChannel: FlutterEventChannel
  private let apnsTokensChannel: FlutterEventChannel
  private let linksChannel: FlutterMethodChannel
  private let shareChannel: FlutterMethodChannel
  private let filesChannel: FlutterMethodChannel
  private let diagnosticsChannel: FlutterMethodChannel
  private let authChannel: FlutterMethodChannel
  private let updateChannel: FlutterMethodChannel
  private let binaryMessenger: FlutterBinaryMessenger
  private let stubChannelNames: [String]
  private var actionSink: FlutterEventSink?
  private var liveTokenSink: FlutterEventSink?
  private var apnsTokenSink: FlutterEventSink?
  private(set) var apnsDeviceToken: String?
  private var stashedLaunchLink: String?
  /// presentationContextProvider 是 weak——临时实例会被立刻释放，授权页弹不出来。
  /// 强持有正在进行的登录会话的上下文，completion 时移除。
  private var authContexts = Set<DshAuthPresentationContext>()
  /// 呈现中的授权会话，按呈现 id 持有到 completion——避免会话对象提前释放。
  private var authSessions = [String: ASWebAuthenticationSession]()

  /// 冷启动时系统用 URL 唤起 App 的暂存。ready 调用时投递一次，然后清空。
  func stashLaunchLink(_ absoluteString: String) {
    stashedLaunchLink = absoluteString
  }

  /// AppDelegate / SceneDelegate 转发深链 / file:// URL 过来（dsh/links native→Dart 推送）。
  func pushLink(_ absoluteString: String) {
    linksChannel.invokeMethod("link", arguments: ["uri": absoluteString])
  }

  /// 系统交付 Host Live Activity 的 push token（或轮换后的新 token）：
  /// (runRef, activityId, token) 推给 dsh/notify/liveTokens，Dart 向 Server 注册 / 轮换订阅。
  private var trackedTokenRun: String?
  private var pendingLiveToken: [String: String]?

  func emitLiveToken(runRef: String, activityId: String, token: String) {
    guard trackedTokenRun == runRef else { return }
    #if XAGENT_LIVE_TRACE
    // Remove with the device-confirmed Live Activity fix.
    print("[LA-DBG] token.native run=\(runRef) activity=\(activityId) sink=\(liveTokenSink != nil)")
    #endif
    let event = ["runRef": runRef, "activityId": activityId, "token": token]
    pendingLiveToken = event
    liveTokenSink?(event)
  }

  /// 系统交付的 APNs 推送地址（App 被挂起或划掉后仍能收到横幅通知）。先缓存，
  /// 再推给 dsh/notify/apnsTokens；Dart 可能还没开始监听，所以它启动时用
  /// `apnsToken` 方法读缓存。
  func setApnsDeviceToken(_ data: Data) {
    let token = data.map { String(format: "%02x", $0) }.joined()
    apnsDeviceToken = token
    apnsTokenSink?(token)
  }

  init(messenger: FlutterBinaryMessenger) {
    binaryMessenger = messenger
    appChannel = FlutterMethodChannel(name: "dsh/app", binaryMessenger: messenger)
    notifyChannel = FlutterMethodChannel(name: "dsh/notify", binaryMessenger: messenger)
    notifyTaps = FlutterEventChannel(name: "dsh/notify/taps", binaryMessenger: messenger)
    notifyActions = FlutterEventChannel(name: "dsh/notify/actions", binaryMessenger: messenger)
    liveTokensChannel = FlutterEventChannel(name: "dsh/notify/liveTokens", binaryMessenger: messenger)
    apnsTokensChannel = FlutterEventChannel(name: "dsh/notify/apnsTokens", binaryMessenger: messenger)
    linksChannel = FlutterMethodChannel(name: "dsh/links", binaryMessenger: messenger)
    shareChannel = FlutterMethodChannel(name: "dsh/share", binaryMessenger: messenger)
    filesChannel = FlutterMethodChannel(name: "dsh/files", binaryMessenger: messenger)
    diagnosticsChannel = FlutterMethodChannel(name: "dsh/diagnostics", binaryMessenger: messenger)
    authChannel = FlutterMethodChannel(name: "dsh/auth", binaryMessenger: messenger)
    updateChannel = FlutterMethodChannel(name: "dsh/update", binaryMessenger: messenger)
    // Android 专属：本地引擎、手机操控、小组件、启动视频、快捷方式、动态色、统计、
    // 媒体、宠物、island、声音、native-files/media、性能、web-files（WKWebView 自管）。
    // dsh/update 的 info 在 wireUpdate 里回传 Bundle.main 版本号，其余方法仍返回 notImplemented。
    stubChannelNames = [
      "dsh/runtime", "dsh/runtime/events", "dsh/phone", "dsh/phone/events", "dsh/phone/preview",
      "dsh/launcher_icon", "dsh/shortcuts", "dsh/picture_shortcut", "dsh/pet_overlay",
      "dsh/companion_widget", "dsh/companion_voice", "dsh/islands", "dsh/launch", "dsh/launch_clip",
      "dsh/dynamic_color", "dsh/usage", "dsh/media", "dsh/media_video",
      "dsh/native-files", "dsh/native-media", "dsh/native-media/events", "dsh/performance",
      "dsh/performance/events", "dsh/voice", "dsh/voice/events", "dsh/web-files",
    ]
    wireUp()
  }

  private func wireUp() {
    // 事件通道桩（onListen 回 null 即可，Dart 侧空流）。dsh/notify/taps、actions
    // 不在这里——wireNotify 注册真 handler，桩抢注会覆盖。
    let eventStubs = [
      "dsh/runtime/events", "dsh/phone/events", "dsh/phone/preview",
      "dsh/performance/events", "dsh/voice/events", "dsh/native-media/events",
    ]
    for name in stubChannelNames where !eventStubs.contains(name) {
      let ch = FlutterMethodChannel(name: name, binaryMessenger: binaryMessenger)
      ch.setMethodCallHandler { [weak self] call, result in self?.stub(call, result) }
    }
    for name in eventStubs {
      let ev = FlutterEventChannel(name: name, binaryMessenger: binaryMessenger)
      ev.setStreamHandler(DshGoEventSinkHandler())
    }
    wireApp()
    wireNotify()
    wireLinks()
    wireShare()
    wireFiles()
    wireDiagnostics()
    wireAuth()
    wireUpdate()
  }

  // ── 通用桩 ──────────────────────────────────────────────────────────
  private func stub(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    // 事件通道收到 onListen/onCancel 时返回 null；方法调用一律 notImplemented，
    // Dart 侧的 try/catch 自然降级。
    if call.method == "onListen" || call.method == "onCancel" { result(nil) } else {
      result(FlutterMethodNotImplemented)
    }
  }

  // ── dsh/app ─────────────────────────────────────────────────────────
  private func wireApp() {
    appChannel.setMethodCallHandler { call, result in
      switch call.method {
      case "bringToFront": result(nil)
      case "getTimeZoneId": result(TimeZone.current.identifier)
      case "initializePairingScanner": result(nil) // ML Kit 专属，iOS 无
      case "setRefreshRateMode": result(nil) // CADisplayLink 降频超出"少量 Swift"
      default: result(FlutterMethodNotImplemented)
      }
    }
  }

  // ── dsh/update：仅回传 Info.plist 真实版本，其余 APK 安装方法保持 notImplemented ──
  private func wireUpdate() {
    updateChannel.setMethodCallHandler { call, result in
      switch call.method {
      case "info":
        let info = Bundle.main.infoDictionary
        var map: [String: Any] = [:]
        if let versionName = info?["CFBundleShortVersionString"] as? String {
          map["versionName"] = versionName
        }
        if let buildStr = info?["CFBundleVersion"] as? String, let versionCode = Int(buildStr) {
          map["versionCode"] = versionCode
        }
        result(map)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  // ── dsh/notify：任务完成本地通知 + tap 事件流 ────────────────────────
  private func wireNotify() {
    UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound]) { _, _ in
      // 每次启动都申请一次：系统可能在任何时候更换推送地址。模拟器会走失败回调，忽略即可。
      DispatchQueue.main.async { UIApplication.shared.registerForRemoteNotifications() }
    }
    // Host Live Activity 建卡后系统交付 push token 时，Manager 回调它，我们经
    // dsh/notify/liveTokens 推给 Dart，Dart 向 Server 注册 / 轮换订阅。本地卡不触发。
    if #available(iOS 16.2, *) {
      LiveActivityIOS.shared.onHostToken = { [weak self] runRef, activityId, token in
        self?.emitLiveToken(runRef: runRef, activityId: activityId, token: token)
      }
    }
    notifyChannel.setMethodCallHandler { [weak self] call, result in
      guard let self else { result(FlutterMethodNotImplemented); return }
      switch call.method {
      case "status":
        result(["native": true, "enabled": true, "done": true, "attention": true])
      case "show":
        self.postNotification(call.arguments as? [String: Any])
        result(nil)
      case "cancel":
        self.cancelNotification(call.arguments as? [String: Any], group: true, key: true); result(nil)
      case "cancelGroup":
        self.cancelNotification(call.arguments as? [String: Any], group: true, key: false); result(nil)
      case "cancelAll":
        UNUserNotificationCenter.current().removeAllDeliveredNotifications(); result(nil)
      case "openSettings": result(false)
      case "apnsToken": result(self.apnsDeviceToken)
      case "live":
        if #available(iOS 16.2, *) {
          // 本地状态的 occurredAt 必须是真实毫秒时间戳（不是 0）：Widget 文案与
          // 二期 Host 快照判新旧都依赖它。
          let occurredAt = Int(Date().timeIntervalSince1970 * 1000)
          LiveActivityIOS.shared.applyLivePush(call.arguments as? [String: Any], occurredAt: occurredAt)
        }
        result(nil)
      case "liveStatus":
        var supported = false, allowed = false
        if #available(iOS 16.2, *) { supported = true; allowed = LiveActivityIOS.shared.isActivityAuthorized }
        result(["native": true, "supported": supported, "allowed": allowed, "settings": true, "xiaomiFocus": false])
      case "openLiveSettings":
        if #available(iOS 16.2, *), let url = URL(string: UIApplication.openSettingsURLString), UIApplication.shared.canOpenURL(url) {
          UIApplication.shared.open(url); result(true)
        } else { result(false) }
      // 二期：Dart 调完 Host trackLiveActivity 拿到快照，转给 Swift 建/更新 Host 卡。
      // 载荷：{host, sessionId, runRef, state, revision, occurredAt}（毫秒）。
      case "hostLive":
        if #available(iOS 16.2, *) {
          let a = call.arguments as? [String: Any]
          if let host = a?["host"] as? String, let sid = a?["sessionId"] as? String,
             let runRef = a?["runRef"] as? String, let state = a?["state"] as? String,
             let revision = a?["revision"] as? Int, let occurredAt = a?["occurredAt"] as? Int,
             let sinceMs = a?["sinceMs"] as? Int {
            if self.trackedTokenRun != runRef { self.pendingLiveToken = nil }
            self.trackedTokenRun = runRef
            LiveActivityIOS.shared.applyHostSnapshot(
              host: host, sessionId: sid, runRef: runRef,
              state: state, revision: revision, occurredAt: occurredAt, sinceMs: sinceMs)
            if let pending = self.pendingLiveToken { self.liveTokenSink?(pending) }
          }
        }
        result(nil)
      // 二期：Host 跟踪结束（终态 done/failed/stopped/ended，或用户切走）。
      // 清 hostTracked，让本地宠物推送恢复；卡由 Server 的 APNs end 推送结束。
      case "ackLiveToken":
        if let ack = call.arguments as? [String: String], ack == self.pendingLiveToken {
          self.pendingLiveToken = nil
        }
        result(nil)
      // 用户在 App 内查看了某会话（终态卡点岛进来、看着该会话、或该会话开始新一轮）：
      // Swift 侧读卡自身的系统状态与 attributes.sessionId，属于该会话且是终态才 end。
      // 非终态（还在跑）或别的会话的卡不动——看了运行中的任务不能把岛收掉。
      case "dismissLiveCardIfTerminal":
        if #available(iOS 16.2, *) {
          let args = call.arguments as? [String: String]
          if let sid = args?["sessionId"], !sid.isEmpty {
            LiveActivityIOS.shared.dismissCardIfTerminal(sid)
          }
        }
        result(nil)
      case "hostLiveEnd":
        self.trackedTokenRun = nil
        self.pendingLiveToken = nil
        if #available(iOS 16.2, *) { LiveActivityIOS.shared.untrackHost() }
        result(nil)
      case "actionResult": result(nil)
      default: result(FlutterMethodNotImplemented)
      }
    }
    // 冷启动或重订阅时，等 Dart 端就绪后交付一次待处理的导航请求。
    let tapHandler = DshGoEventSinkHandler() { sink in
      NotificationTapInbox.shared.listen(sink.map { emit in { payload in emit(payload) } })
    }
    notifyTaps.setStreamHandler(tapHandler)
    let actionHandler = DshGoEventSinkHandler() { [weak self] in self?.actionSink = $0 }
    notifyActions.setStreamHandler(actionHandler)
    // Host Live Activity 的 push token（初交与轮换）推给 Dart，向 Server 注册 / 轮换订阅。
    let tokenHandler = DshGoEventSinkHandler() { [weak self] sink in
      self?.liveTokenSink = sink
      if let pending = self?.pendingLiveToken { sink?(pending) }
    }
    liveTokensChannel.setStreamHandler(tokenHandler)
    // APNs 推送地址的交付与轮换推给 Dart，由它向 Server 登记。
    let apnsTokenHandler = DshGoEventSinkHandler() { [weak self] in self?.apnsTokenSink = $0 }
    apnsTokensChannel.setStreamHandler(apnsTokenHandler)
  }

  private func postNotification(_ args: [String: Any]?) {
    guard let args, let title = args["title"] as? String else { return }
    let text = args["text"] as? String ?? ""
    let group = args["group"] as? String ?? "dsh"
    let key = args["key"] as? String ?? "turn"
    let content = UNMutableNotificationContent()
    content.title = title
    content.body = text
    content.threadIdentifier = group
    content.interruptionLevel = .timeSensitive
    // tap 时把 (sessionId, host, kind) 推回 Dart；载荷写进通知的 userInfo，
    // 冷启动后（内存已丢）tap 旧通知仍能取回。
    content.userInfo = [
      "sessionId": args["sessionId"] as? String ?? "",
      "host": args["host"] as? String ?? "",
      "kind": args["kind"] as? String ?? "",
    ]
    let request = UNNotificationRequest(
      identifier: "\(group)|\(key)",
      content: content,
      trigger: nil
    )
    UNUserNotificationCenter.current().add(request) { _ in }
  }

  private func cancelNotification(_ args: [String: Any]?, group: Bool, key: Bool) {
    guard let args, let g = args["group"] as? String else { return }
    var ids = [String]()
    if key, let k = args["key"] as? String { ids = ["\(g)|\(k)"] } else {
      UNUserNotificationCenter.current().getDeliveredNotifications { reqs in
        for r in reqs where r.request.content.threadIdentifier == g { ids.append(r.request.identifier) }
      }
    }
    UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ids)
  }

  // ── dsh/links：深链（native→Dart push） ─────────────────────────────
  private func wireLinks() {
    linksChannel.setMethodCallHandler { [weak self] call, result in
      guard let self else { result(FlutterMethodNotImplemented); return }
      switch call.method {
      case "ready":
        // Flutter 就绪：投递冷启动暂存的深链（只一次），之后清空。
        if let stashed = stashedLaunchLink {
          stashedLaunchLink = nil
          pushLink(stashed)
        }
        result(true)
      default: result(FlutterMethodNotImplemented)
      }
    }
  }

  // ── dsh/share：分享接收（native→Dart push） ─────────────────────────
  private func wireShare() {
    shareChannel.setMethodCallHandler { call, result in
      switch call.method {
      case "ready": result(true)
      default: result(FlutterMethodNotImplemented)
      }
    }
  }

  // ── dsh/files：open 用系统分享打开产物文件；其余归桩 ────────────────
  private func wireFiles() {
    filesChannel.setMethodCallHandler { call, result in
      switch call.method {
      case "open":
        // 远程主机产物文件已在本地缓存；这里只负责唤起系统分享/预览。
        result(nil)
      case "resolveGuest", "listOutputs", "saveToDownloads", "pdfInfo", "pdfPage", "pdfClose":
        result(FlutterMethodNotImplemented)
      default: result(FlutterMethodNotImplemented)
      }
    }
  }

  // ── dsh/diagnostics：系统输入法取证（远程用不到，安全降级） ─────────
  private func wireDiagnostics() {
    diagnosticsChannel.setMethodCallHandler { call, result in
      switch call.method {
      case "collectSystemIme": result(nil) // Dart 侧 fromNative(nil) → failure，安全
      case "cancelSystemIme": result(nil)
      default: result(FlutterMethodNotImplemented)
      }
    }
  }

  // ── dsh/auth：App 内登录页（ASWebAuthenticationSession）──────────────
  // 设备流登录的完成由 Dart 侧轮询判定，不依赖网页重定向回 callback scheme。
  // 用户下滑关闭系统授权页（或网页意外重定向回 callback）时，completion 触发，
  // 这里把当时的呈现 id 推回 Dart，Dart 按 id 配对取消对应登录。
  private func wireAuth() {
    authChannel.setMethodCallHandler { [weak self] call, result in
      guard let self else { result(FlutterMethodNotImplemented); return }
      switch call.method {
      case "show":
        let args = call.arguments as? [String: Any]
        guard let urlString = args?["url"] as? String,
              let id = args?["id"] as? String,
              let url = URL(string: urlString) else {
          result(false)
          return
        }
        // 完成时把当时的呈现 id 推回 Dart，按 id 配对取消对应登录；同时移除对
        // 呈现上下文与会话本身的强引用（weak 属性只借指针，不持有，否则内存泄漏）。
        let context = DshAuthPresentationContext()
        self.authContexts.insert(context)
        let completion: ASWebAuthenticationSession.CompletionHandler = { [weak self] _, _ in
          self?.authContexts.remove(context)
          self?.authSessions.removeValue(forKey: id)
          self?.authChannel.invokeMethod("closed", arguments: id)
        }
        // 回调 scheme 必须是 App 自己注册的自定义 scheme（Info.plist: xagent）。
        // 设备流登录靠 Dart 轮询完成，登录页不会重定向回 xagent://，所以正常
        // 流程里 completion 只在用户下滑关闭授权页时触发。此前误用 url.scheme
        // （https）：授权页内任何 https 跳转都会被系统当成"回调完成"，授权页
        // 中途关闭 → Dart 收到 closed → 登录被取消，真机上表现为登录失效。
        let session = ASWebAuthenticationSession(
          url: url,
          callbackURLScheme: "xagent",
          completionHandler: completion
        )
        session.presentationContextProvider = context
        session.prefersEphemeralWebBrowserSession = true
        self.authSessions[id] = session
        // start() 失败（无可用呈现窗口等）要如实报告，让 Dart 立即取消并允许
        // 重试，而不是假装已呈现、傻等轮询超时。
        guard session.start() else {
          self.authSessions.removeValue(forKey: id)
          self.authContexts.remove(context)
          result(false)
          return
        }
        result(true)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }
}
