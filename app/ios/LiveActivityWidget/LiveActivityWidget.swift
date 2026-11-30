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
        XagentMark(size: 14)
      } compactTrailing: {
        views.compact
      } minimal: {
        // 最小岛：首选单个清晰的青色 X。系统给活动的空间恢复后，再完整展示状态。
        XagentMark(size: 18).widgetURL(views.widgetURL)
      }
    }
  }
}

/// 品牌标志：双色折带 X，原色保留青色，透明底让岛面直接透出。
private struct XagentMark: View {
  var size: CGFloat
  var body: some View {
    Image("XAgentMark")
      .renderingMode(.original)
      .resizable()
      .scaledToFit()
      .frame(height: size)
  }
}
