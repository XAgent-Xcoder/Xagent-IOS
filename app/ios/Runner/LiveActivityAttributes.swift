import ActivityKit
import UIKit
import WidgetKit

/// iOS ActivityKit 包装：conform ActivityAttributes，ContentState 即 LiveContentState。
/// host/sessionId 不进 ContentState（决策 5），Widget 从这里拼 widgetURL。
struct LiveActivityAttributes: ActivityAttributes {
  let runRef: String
  let host: String
  let sessionId: String

  /// ContentState 即纯逻辑的 LiveContentState（LiveActivityModel.swift）。
  typealias ContentState = LiveContentState
}

/// 生产实现：真正调 ActivityKit，iOS 16.1+ 门控。
final class SystemActivityRunner: ActivityRunner {
  private weak var activity: Activity<LiveActivityAttributes>?

  func request(runRef: String, host: String, sessionId: String, content: LiveContentState) {
    guard #available(iOS 16.1, *) else { return }
    do {
      activity = Activity<LiveActivityAttributes>.request(
        attributes: LiveActivityAttributes(runRef: runRef, host: host, sessionId: sessionId),
        content: ActivityContentState(content: content),
        pushType: .token,
      )
      if let activity {
        // 第二阶段钩子：token 上报网关；现在只留痕
        Task {
          for await token in activity.pushTokenUpdates {
            debugPrint("LiveActivity pushToken rotated: \(token.prefix(8))…")
          }
        }
      }
    } catch {
      // 系统全局禁用 Live Activities 等：静默，不影响 App（Review Focus）
      debugPrint("LiveActivity request failed: \(error)")
    }
  }

  func update(content: LiveContentState) {
    guard #available(iOS 16.1, *), let activity else { return }
    activity.update(content: ActivityContentState(content: content))
  }

  func end() {
    guard #available(iOS 16.1, *), let activity else { return }
    activity.end(dismissalPolicy: .immediate)
    self.activity = nil
  }
}

/// Runner 共享单例：DshGoChannels 用它。前台状态由 UIApplication 通知驱动。
final class LiveActivityIOS: LiveActivityManager {
  static let shared = LiveActivityIOS()

  var isActivityAuthorized: Bool {
    guard #available(iOS 16.1, *) else { return false }
    return ActivityAreActivitiesEnabled()
  }

  init(runner: ActivityRunner = SystemActivityRunner()) {
    super.init(runner: runner)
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
