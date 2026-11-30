import ActivityKit
import UIKit
import WidgetKit

@available(iOS 16.1, *)
struct LiveActivityAttributes: ActivityAttributes {
  let runRef: String
  let host: String
  let sessionId: String

  /// ContentState 即纯逻辑的 LiveContentState（LiveActivityModel.swift）。
  typealias ContentState = LiveContentState
}

@available(iOS 16.2, *)
final class SystemActivityRunner: ActivityRunner {
  private weak var activity: Activity<LiveActivityAttributes>?

  func request(runRef: String, host: String, sessionId: String, content: LiveContentState) -> Bool {
    do {
      activity = try Activity<LiveActivityAttributes>.request(
        attributes: LiveActivityAttributes(runRef: runRef, host: host, sessionId: sessionId),
        content: ActivityContent(state: content, staleDate: nil),
        pushType: .token,
      )
      if let activity {
        Task {
          for await token in activity.pushTokenUpdates {
            debugPrint("LiveActivity pushToken rotated: \(token.prefix(8))…")
          }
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
    Task { await activity.update(ActivityContent(state: content, staleDate: nil)) }
  }

  func end() {
    guard let activity else { return }
    Task { await activity.end(nil, dismissalPolicy: .immediate) }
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
