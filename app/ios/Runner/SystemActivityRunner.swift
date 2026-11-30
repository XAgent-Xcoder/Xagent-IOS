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

  func request(runRef: String, host: String, sessionId: String, content: LiveContentState) -> Bool {
    do {
      let attrs = LiveActivityAttributes(runRef: runRef, host: host, sessionId: sessionId)
      let activity = try Activity<LiveActivityAttributes>.request(
        attributes: attrs,
        contentState: content,
        pushType: .token,
      )
      // 换卡：先取消旧卡的 token 流，避免其迟到 token 被标成新 runRef。
      _tokenTask?.cancel()
      self.activity = activity
      // activity.id 在 SDK 26.5 是 String（UUID 字符串），不是 UUID，直接取。
      let activityId = activity.id
      _tokenTask = Task { [weak self, weak activity] in
        guard let activity else { return }
        for await token in activity.pushTokenUpdates {
          // token 是 32 字节原始 Data；Server 的 APNs /3/device/{pushToken} 路径要
          // 十六进制字符串，转小写 hex（APNs device token 的惯例编码）。
          let hex = token.map { String(format: "%02x", $0) }.joined()
          self?.onToken?(activityId, hex)
        }
      }
      return true
    } catch {
      debugPrint("LiveActivity request failed: \(error)")
      return false
    }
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
