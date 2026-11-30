import ActivityKit
import UIKit
import WidgetKit

// Runner App 专属的 ActivityKit 驱动（SystemActivityRunner + LiveActivityIOS）。
// 与 LiveActivityAttributes.swift 分开，因为 LiveActivityAttributes 被 Widget 扩展
// 共同编译（appex 里 UIApplication 不可用），而本文件用了 UIApplication.shared /
// didBecomeActiveNotification，只能进 Runner App。

@available(iOS 16.2, *)
final class SystemActivityRunner: ActivityRunner {
  private weak var activity: Activity<LiveActivityAttributes>?
  /// 每张卡的 token 流独立 Task；换卡时取消旧的，旧卡迟到的 token 不会落到新卡的
  /// runRef 上（闭包捕获的是各自建卡时的 activityId）。
  private var _tokenTask: Task<Void, Never>?

  /// Manager 在建 Host 快照卡前接好：系统在 pushTokenUpdates 交付 token 时，
  /// 回调 (activityId, token) 给 Dart 向 Server 注册 / 轮换订阅。
  var onToken: ((String, String) -> Void)?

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
    _tokenTask = Task { [weak activity] in
      guard let activity else { return }
      for await token in activity.pushTokenUpdates {
        // token 是 32 字节原始 Data；Server 的 APNs /3/device/{pushToken} 路径要
        // 十六进制字符串，转小写 hex（APNs device token 的惯例编码）。
        let hex = token.map { String(format: "%02x", $0) }.joined()
        callback?(activityId, hex)
      }
    }
  }

  func request(runRef: String, host: String, sessionId: String, sinceMs: Int, content: LiveContentState) -> Bool {
    // App 没被杀、进程里持有这张卡（runRef 相同且活跃）：不新建，更新原卡，重接 token 流。
    // 冷启动后 self.activity 是 nil（进程死了，weak 引用失效），但卡还在锁屏上
    // （系统托管），走下面的异步接管路径。
    if let existing = activity, existing.attributes.runRef == runRef, existing.activityState == .active {
      update(content: content)
      return true
    }
    // 换卡 / 冷启动：先取消旧 token 流。捕获建卡时 Manager 接好的 onToken——token 循环用
    // 它，不读可变的 self?.onToken。换卡后 Manager 把 onToken 重赋给新卡 runRef，旧卡
    // task 即便没取消干净，迟到的 token 也只会走本卡捕获的回调（旧 runRef），不落到新卡上。
    _tokenTask?.cancel()
    let tokenCallback = onToken
    Task { [weak self] in
      guard let self else { return }
      // 冷启动恢复：先枚举系统仍在的 Activity，找到同 runRef 的就接管——不新建，
      // 避免两张同 runRef 的卡互踩。接管后重接 token 流，pushTokenUpdates 重发当前
      // token，Dart 据此向 Server 幂等补登记，APNs 继续推这张卡。
      if let existing = Self.adoptActiveActivity(runRef: runRef) {
        self.activity = existing
        await existing.update(using: content)
        self.attachTokenStream(activity: existing, callback: tokenCallback)
        return
      }
      // 没有现成的 → 同步新建（Activity.request 是 try 而非 try await）。
      do {
        let attrs = LiveActivityAttributes(runRef: runRef, host: host, sessionId: sessionId, sinceMs: sinceMs)
        let activity = try Activity<LiveActivityAttributes>.request(
          attributes: attrs, contentState: content, pushType: .token)
        self.activity = activity
        self.attachTokenStream(activity: activity, callback: tokenCallback)
      } catch {
        debugPrint("LiveActivity request failed: \(error)")
      }
    }
    // 返回「建成」：接管或新建都会让这张 runRef 有卡显示。Manager 据此记 currentRunRef，
    // 后续同轮快照走 update 不再新建。冷启动接管是唯一异步路径，不影响状态机。
    return true
  }

  func update(content: LiveContentState) {
    guard let activity else { return }
    Task { await activity.update(using: content) }
  }

  func end() {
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
