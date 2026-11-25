import ActivityKit
import WidgetKit

/// iOS ActivityKit 包装：conform ActivityAttributes，ContentState 即 LiveContentState。
/// host/sessionId 不进 ContentState（决策 5），Widget 从这里拼 widgetURL。
struct LiveActivityAttributes: ActivityAttributes {
  let runRef: String
  let host: String
  let sessionId: String

  struct ContentState: Codable, Hashable {
    var state: String
    var revision: Int
    var occurredAt: Int
  }
}
