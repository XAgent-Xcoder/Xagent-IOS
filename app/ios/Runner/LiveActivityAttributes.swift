import ActivityKit

// 不可变 ActivityAttributes：runRef 是 Host 分配的 UUID（一期是 host|sid|sinceMs 拼接），
// host/sessionId 用来拼点击卡片的 widgetURL。ContentState 即纯逻辑的 LiveContentState
// （LiveActivityModel.swift），本文件不依赖 iOS-only 类型以外的 UIKit。
//
// 本文件被 Runner App 和 LiveActivityWidget 扩展共同编译：扩展里不能出现
// UIApplication（appex 不可用），所以 App 侧的 SystemActivityRunner / LiveActivityIOS
// 放在 Runner 专属的 SystemActivityRunner.swift，本文件只留结构体供 Widget 的
// ActivityConfiguration(for:) 与 LiveActivityViews 的 .ContentState 引用。
@available(iOS 16.1, *)
struct LiveActivityAttributes: ActivityAttributes {
  let runRef: String
  let host: String
  let sessionId: String
  /// 任务开始时间（Unix 毫秒，协议 §3.0 响应一次性交付，整轮不变）。
  /// Widget 据此显示"已运行 X 分 Y 秒"。一期本地卡不传，缺省 0。
  let sinceMs: Int

  /// ContentState 即纯逻辑的 LiveContentState（LiveActivityModel.swift）。
  typealias ContentState = LiveContentState
}
