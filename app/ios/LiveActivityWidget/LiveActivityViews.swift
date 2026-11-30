import ActivityKit
import WidgetKit
import SwiftUI

/// 灵动岛 + 锁屏活动卡片的视图。
/// state 是线上 7 态（协议 §1），Widget 按此本地生成文案。
/// 品牌标志 XAgentMark 是双色折带 X（原色保留青色，透明底，让岛面直接透出）；
/// 状态图案是 template 矢量，按 state 上色。iOS 16.1 兼容写法。
struct LiveActivityViews: View {
  let state: LiveActivityAttributes.ContentState
  let attributes: LiveActivityAttributes

  private var label: String {
    switch state.state {
    case "running": return "运行中"
    case "waiting_approval": return "待审批"
    case "waiting_input": return "待回答"
    case "done": return "已完成"
    case "failed": return "出错了"
    case "stopped": return "已停止"
    case "ended": return "已结束"
    default: return "运行中"
    }
  }

  /// 深色岛面 / 锁屏上用的高亮状态色，颜色集中在图案上，亮度优先给文字。
  private var statusColor: Color {
    switch state.state {
    case "running": return Color(red: 0.36, green: 0.75, blue: 1.00) // 亮蓝闪电
    case "waiting_approval": return Color(red: 1.00, green: 0.78, blue: 0.30) // 琥珀盾牌
    case "waiting_input": return Color(red: 0.78, green: 0.60, blue: 1.00) // 亮紫问号
    case "done": return Color(red: 0.36, green: 0.90, blue: 0.55) // 亮绿对勾
    case "failed": return Color(red: 1.00, green: 0.55, blue: 0.50) // 珊瑚红叉号
    case "stopped": return Color(white: 0.85) // 银白停止符
    case "ended": return Color(white: 0.60) // 浅灰方形停止符
    default: return Color(red: 0.36, green: 0.75, blue: 1.00)
    }
  }

  private var statusIconName: String {
    switch state.state {
    case "running": return "stateRunning"
    case "waiting_approval": return "stateApproval"
    case "waiting_input": return "stateQuestion"
    case "done": return "stateDone"
    case "failed": return "stateFailed"
    case "stopped": return "stateStopped"
    case "ended": return "stateEnded"
    default: return "stateRunning"
    }
  }

  private var accessibilityLabel: String { "Xagent，\(label)" }

  /// 状态图案：template 矢量，按 statusColor 上色。
  private var statusIcon: some View {
    Image(statusIconName)
      .renderingMode(.template)
      .resizable()
      .scaledToFit()
      .foregroundStyle(statusColor)
  }

  /// 品牌标志：双色折带 X，原色保留青色。
  private var brandMark: some View {
    Image("XAgentMark")
      .renderingMode(.original)
      .resizable()
      .scaledToFit()
  }

  var widgetURL: URL {
    let host = attributes.host.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
    let sid = attributes.sessionId.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
    if host.isEmpty || sid.isEmpty { return URL(string: "xagent://notify/open")! }
    return URL(string: "xagent://notify/open?host=\(host)&sessionId=\(sid)")!
  }

  var body: some View { compact }

  // 紧凑岛右侧（compactTrailing）：状态图案 + 单行短标签。品牌 X 在 compactLeading，
  // 中间留给摄像头。切换状态时图案和文字一起替换。
  var compact: some View {
    HStack(spacing: 4) {
      statusIcon
        .frame(width: 16, height: 16)
      Text(label)
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(.white)
        .minimumScaleFactor(0.7)
    }
    .widgetURL(widgetURL)
    .accessibilityLabel(accessibilityLabel)
  }

  // 长按展开（trailing）：首行青色 X 和「Xagent」说明来源，下一行放大状态图案和白色状态文字。
  var expanded: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 6) {
        brandMark
          .frame(height: 15)
        Text("Xagent")
          .font(.system(size: 13, weight: .semibold))
          .foregroundStyle(.white)
      }
      HStack(spacing: 8) {
        statusIcon
          .frame(width: 30, height: 30)
        Text(label)
          .font(.system(size: 19, weight: .semibold))
          .foregroundStyle(.white)
      }
    }
    .widgetURL(widgetURL)
    .accessibilityLabel(accessibilityLabel)
  }

  // 锁屏卡片：深色卡面。首行青色 X 和白色 Xagent；第二行彩色状态图案和更大的白色状态文字。
  // 任务来源缺失时首行只展示 Xagent（界面省略内部标识）。计时在 sinceMs 有效且未终态时显示。
  var lockScreen: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 6) {
        brandMark
          .frame(height: 18)
        Text("Xagent")
          .font(.system(size: 15, weight: .semibold))
          .foregroundStyle(.white)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      HStack(spacing: 8) {
        statusIcon
          .frame(width: 32, height: 32)
        Text(label)
          .font(.system(size: 21, weight: .semibold))
          .foregroundStyle(.white)
        if attributes.sinceMs > 0, !isTerminal {
          Text(Date(timeIntervalSince1970: TimeInterval(attributes.sinceMs) / 1000), style: .timer)
            .font(.system(size: 13))
            .foregroundStyle(.secondary)
            .monospacedDigit()
            .multilineTextAlignment(.trailing)
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, 16)
    .padding(.vertical, 12)
    .widgetURL(widgetURL)
    .accessibilityLabel(accessibilityLabel)
  }

  private var isTerminal: Bool {
    ["done", "failed", "stopped", "ended"].contains(state.state)
  }
}
