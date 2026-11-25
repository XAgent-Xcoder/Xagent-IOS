import ActivityKit
import WidgetKit
import SwiftUI

/// 灵动岛 + 锁屏活动卡片的视图。
/// state 是线上 7 态（协议 §1），Widget 本地生成文案。
/// iOS 16.1 兼容写法（不用 iOS 17+ 的 DynamicIslandStatusCompact 等专用类型）。
struct LiveActivityViews: View {
  let state: LiveActivityAttributes.ContentState
  let attributes: LiveActivityAttributes

  private var label: String {
    switch state.state {
    case "running": return "运行中"
    case "waiting_approval": return "待审批"
    case "waiting_input": return "待回答"
    case "done": return "完成"
    case "failed": return "出错"
    case "stopped", "ended": return "已结束"
    default: return "运行中"
    }
  }

  var widgetURL: URL {
    let host = attributes.host.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
    let sid = attributes.sessionId.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
    if host.isEmpty || sid.isEmpty { return URL(string: "xagent://notify/open")! }
    return URL(string: "xagent://notify/open?host=\(host)&sessionId=\(sid)")!
  }

  var body: some View {
    compact
  }

  var compact: some View {
    HStack(spacing: 4) {
      Circle().fill(.gray).frame(width: 6)
      Text(label).font(.system(size: 10)).minimumScaleFactor(0.6)
    }
    .widgetURL(widgetURL)
  }

  var expanded: some View {
    VStack(spacing: 4) {
      Text(label).font(.headline)
    }
    .widgetURL(widgetURL)
  }

  var lockScreen: some View {
    HStack(spacing: 8) {
      Circle().fill(.gray).frame(width: 10)
      Text(label).font(.subheadline)
      Text(String(attributes.runRef.prefix(4))).font(.caption2).foregroundStyle(.secondary)
    }
    .widgetURL(widgetURL)
  }
}
