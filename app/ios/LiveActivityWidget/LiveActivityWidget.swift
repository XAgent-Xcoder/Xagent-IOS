import ActivityKit
import WidgetKit
import SwiftUI

@main
struct LiveActivityWidgetBundle: WidgetBundle {
  var body: some Widget {
    XagentLiveActivityWidget()
  }
}

struct XagentLiveActivityWidget: Widget {
  let kind: String = "XagentLiveActivity"

  var body: some WidgetConfiguration {
    ActivityConfiguration(for: LiveActivityAttributes.self) { session in
      LiveActivityViews(state: session.state, attributes: session.attributes).lockScreen
    } dynamicIsland: { session in
      let views = LiveActivityViews(state: session.state, attributes: session.attributes)
      return DynamicIsland {
        DynamicIslandExpandedRegion(.trailing) { views.expanded }
      } compactLeading: {
        Circle().fill(.gray).frame(width: 6)
      } compactTrailing: {
        views.compact
      } minimal: {
        views.compact
      }
    }
  }
}
