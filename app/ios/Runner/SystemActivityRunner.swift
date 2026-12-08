import ActivityKit
import UIKit
import WidgetKit

// Runner App 专属的 ActivityKit 驱动（SystemActivityRunner + LiveActivityIOS）。
// 与 LiveActivityAttributes.swift 分开，因为 LiveActivityAttributes 被 Widget 扩展
// 共同编译（appex 里 UIApplication 不可用），而本文件用了 UIApplication.shared /
// didBecomeActiveNotification，只能进 Runner App。

@available(iOS 16.2, *)
final class SystemActivityRunner: ActivityRunner {
  private var activity: Activity<LiveActivityAttributes>?
  /// 每张卡的 token 流独立 Task；换卡时取消旧的，旧卡迟到的 token 不会落到新卡的
  /// runRef 上（闭包捕获的是各自建卡时的 activityId）。
  private var _tokenTask: Task<Void, Never>?

  /// Manager 在建 Host 快照卡前接好：系统在 pushTokenUpdates 交付 token 时，
  /// 回调 (activityId, token) 给 Dart 向 Server 注册 / 轮换订阅。
  var onToken: ((String, String) -> Void)?

  /// 当前卡的真实状态（系统侧）；无卡或卡已被划走时 nil。
  var currentState: String? { activity?.contentState.state }
  /// 当前卡所属的会话（系统侧 attributes.sessionId）；无卡时 nil。
  /// 卡的 attributes 是建卡时冻结的，卡还在系统里这个值就在——不依赖 Dart 跟踪表，
  /// 后者在任务终态后 reconcile 报 TURN_NOT_ACTIVE 时被清成 nil，导致「点岛进来看着
  /// 已完成会话」的 dismiss 条件（当前跟踪会话 == 正在看的会话）永远不成立。
  var currentSessionId: String? { activity?.attributes.sessionId }

  /// 接管现存的同 runRef 活跃卡：遍历系统仍在的 Activity 集合（同步属性，不是流），
  /// 找到 runRef 匹配的就返回。活动只有一张时集合只含它；找不到返回 nil，调用方走新建。
  private static func adoptActiveActivity(runRef: String) -> Activity<LiveActivityAttributes>? {
    for activity in Activity<LiveActivityAttributes>.activities {
      if activity.attributes.runRef == runRef { return activity }
    }
    return nil
  }

  /// 给一张卡接上 token 流：取消旧任务，监听 pushTokenUpdates，token 交付时回调
  /// (activityId, hex)。[callback] 是建卡时捕获的 onToken，换卡后旧 task 的迟到 token
  /// 不会落到新卡上。
  private func attachTokenStream(activity: Activity<LiveActivityAttributes>, callback: ((String, String) -> Void)?) {
    // activity.id 在 SDK 26.5 是 String（UUID 字符串），不是 UUID，直接取。
    let activityId = activity.id
    _tokenTask?.cancel()
    guard let callback else { return }
    _tokenTask = Task { @MainActor in
      var lastToken: Data?
      func deliver(_ token: Data) {
        guard !Task.isCancelled, lastToken != token else { return }
        lastToken = token
        callback(activityId, token.map { String(format: "%02x", $0) }.joined())
      }
      let updates = activity.pushTokenUpdates
      if let token = activity.pushToken { deliver(token) }
      for await token in updates { deliver(token) }
    }
  }

  func request(runRef: String, host: String, sessionId: String, sinceMs: Int, content: LiveContentState) -> Bool {
    #if XAGENT_LIVE_TRACE
    // Remove with the device-confirmed Live Activity fix. Local identifiers include host details.
    let diagnosticRun = UUID(uuidString: runRef) == nil ? "local" : runRef
    #endif
    // App 没被杀、进程里持有这张卡（runRef 相同且活跃）：不新建，更新原卡，重接 token 流。
    // 冷启动后 self.activity 是 nil（进程死了，weak 引用失效），但卡还在锁屏上
    // （系统托管），走下面的异步接管路径。
    if let existing = activity, existing.attributes.runRef == runRef, existing.activityState == .active {
      #if XAGENT_LIVE_TRACE
      print("[LA-DBG] card.reuse run=\(diagnosticRun) activity=\(existing.id)")
      #endif
      update(content: content)
      return true
    }
    // 换卡 / 冷启动：先取消旧 token 流。捕获建卡时 Manager 接好的 onToken——token 循环用
    // 它，不读可变的 self?.onToken。换卡后 Manager 把 onToken 重赋给新卡 runRef，旧卡
    // task 即便没取消干净，迟到的 token 也只会走本卡捕获的回调（旧 runRef），不落到新卡上。
    _tokenTask?.cancel()
    let tokenCallback = onToken
    if let existing = Self.adoptActiveActivity(runRef: runRef) {
      #if XAGENT_LIVE_TRACE
      print("[LA-DBG] card.adopt run=\(diagnosticRun) activity=\(existing.id)")
      #endif
      self.activity = existing
      update(content: content)
      self.attachTokenStream(activity: existing, callback: tokenCallback)
      return true
    }
    // 没有现成的 → 同步新建（Activity.request 是 try 而非 try await）。
    do {
      let attrs = LiveActivityAttributes(runRef: runRef, host: host, sessionId: sessionId, sinceMs: sinceMs)
      let activity = try Activity<LiveActivityAttributes>.request(
        attributes: attrs, contentState: content, pushType: .token)
      #if XAGENT_LIVE_TRACE
      print("[LA-DBG] card.created run=\(diagnosticRun) activity=\(activity.id)")
      #endif
      self.activity = activity
      self.attachTokenStream(activity: activity, callback: tokenCallback)
      return true
    } catch {
      #if XAGENT_LIVE_TRACE
      print("[LA-DBG] card.failed run=\(diagnosticRun) error=\((error as NSError).code)")
      #endif
      debugPrint("LiveActivity request failed: \(error)")
      return false
    }
  }

  func update(content: LiveContentState) {
    guard let activity else { return }
    Task { await activity.update(using: content) }
  }

  func end() {
    _tokenTask?.cancel()
    guard let activity else { return }
    Task { await activity.end(using: nil, dismissalPolicy: .immediate) }
    self.activity = nil
  }
}

@available(iOS 16.2, *)
final class LiveActivityIOS: LiveActivityManager {
  static let shared = LiveActivityIOS()

  var isActivityAuthorized: Bool {
    ActivityAuthorizationInfo().areActivitiesEnabled
  }

  override init(runner: ActivityRunner = SystemActivityRunner()) {
    super.init(runner: runner)
    // 先读当下的前台状态，再监听后续变化（决策 3）。单例可能在 App 已激活后才
    // 初始化；此时 isAppForeground 默认 false 会让第一条前台事件被当后台暂存，
    // 卡片要等下一次前后台切换才出现。按 applicationState 校正一次。
    if UIApplication.shared.applicationState == .active {
      setForeground(true)
    }
    NotificationCenter.default.addObserver(
      self, selector: #selector(didBecomeActive),
      name: UIApplication.didBecomeActiveNotification, object: nil)
    NotificationCenter.default.addObserver(
      self, selector: #selector(willResignActive),
      name: UIApplication.willResignActiveNotification, object: nil)
  }

  @objc private func didBecomeActive() { setForeground(true) }
  @objc private func willResignActive() { setForeground(false) }
}
