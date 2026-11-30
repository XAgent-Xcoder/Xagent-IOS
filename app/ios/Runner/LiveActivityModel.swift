// Live Activity 的纯逻辑：ContentState、决策与映射。不 import ActivityKit，
// 以便在 macOS 的 SPM 测试包里被独立验证（ActivityAttributes 在 iOS-only 的
// LiveActivityAttributes.swift 里 conform，引用这里的 LiveContentState）。

/// 线上 7 态（协议 §1）。Widget 按此本地生成文案。
struct LiveContentState: Codable, Hashable {
  var state: String
  var revision: Int
  var occurredAt: Int
}

enum LiveActivityDecision { case none, create, update, end, discard }

struct LiveActivityPlan: Equatable {
  var decision: LiveActivityDecision
  var runRef: String?
  var host: String?
  var sessionId: String?
  var state: LiveContentState?
  /// 任务开始时间（Unix 毫秒），建卡时放进 ActivityAttributes，Widget 据此显示计时。
  var sinceMs: Int = 0
}

/// Dart kind → 线上 state。waiting 按 waitingKind 区分审批/问答，缺省审批；
/// 未知 kind 按 running 兜底。
func mapState(kind: String, waitingKind: String?) -> String {
  switch kind {
  case "running": return "running"
  case "waiting":
    switch waitingKind {
    case "question": return "waiting_input"
    case "approval", nil: return "waiting_approval"
    default: return "waiting_approval"
    }
  case "done": return "done"
  case "failed": return "failed"
  default: return "running"
}
}

private func isTerminal(_ state: String) -> Bool {
  state == "done" || state == "failed" || state == "stopped" || state == "ended"
}

/// 一轮任务的稳定标识：`host|sessionId|sinceMs`。sinceMs 缺省按 0。
func makeRunRef(host: String, sessionId: String, sinceMs: Int) -> String {
  "\(host)|\(sessionId)|\(sinceMs)"
}

/// 决策 + 映射全在这里；Manager 只负责执行。
///
/// - `push`：Dart `LivePush.toMap()` 的完整字典（`enabled` + `activity`）。
/// - `currentRunRef`：当前活动卡片的 runRef；nil 表示无活动。
/// - `isAppForeground`：App 是否在前台（后台不创建，决策 1）。
/// - `nextRevision`：本次更新要用的 revision（每轮从 1 递增）。
/// - `occurredAt`：这次状态变化的时间（Manager 传当前时间，毫秒）。
func planLiveActivity(
  push: [String: Any]?,
  currentRunRef: String?,
  isAppForeground: Bool,
  nextRevision: Int,
  occurredAt: Int,
) -> LiveActivityPlan {
  guard let push else { return LiveActivityPlan(decision: .none) }
  let enabled = (push["enabled"] as? Bool) ?? false
  guard enabled else {
    return currentRunRef == nil
      ? LiveActivityPlan(decision: .none)
      : LiveActivityPlan(decision: .end)
  }
  guard let activity = push["activity"] as? [String: Any] else {
    // 「暂时没有宠物状态」：不立即结束（决策 4），由回前台校正决定
    return LiveActivityPlan(decision: .none)
  }
  guard let host = activity["host"] as? String, !host.isEmpty,
        let sessionId = activity["sessionId"] as? String, !sessionId.isEmpty else {
    return LiveActivityPlan(decision: .none)  // 无法定位任务
  }
  let sinceMs = (activity["sinceMs"] as? Int) ?? 0
  let runRef = makeRunRef(host: host, sessionId: sessionId, sinceMs: sinceMs)
  let kind = mapState(kind: activity["kind"] as? String ?? "", waitingKind: activity["waitingKind"] as? String)

  // 每轮首帧 revision = 1，新轮重新从 1 开始（决策：本地不依赖计数判新旧）。
  // 同轮后续更新用 nextRevision 依次递增。
  func state(_ revision: Int) -> LiveContentState {
    LiveContentState(state: kind, revision: revision, occurredAt: occurredAt)
  }

  if currentRunRef == nil {
    let first = state(1)
    return isAppForeground
      ? LiveActivityPlan(decision: .create, runRef: runRef, host: host, sessionId: sessionId, state: first, sinceMs: sinceMs)
      : LiveActivityPlan(decision: .none, runRef: runRef, host: host, sessionId: sessionId, state: first, sinceMs: sinceMs)
  }
  if currentRunRef == runRef {
    // 同一轮（含 done/failed）：更新原卡
    return LiveActivityPlan(decision: .update, runRef: runRef, host: host, sessionId: sessionId, state: state(nextRevision), sinceMs: sinceMs)
  }
  // runRef 不同：终态事件 = 旧轮迟到，丢弃；非终态 = 新一轮，创建（首帧 revision = 1）
  return isTerminal(kind)
    ? LiveActivityPlan(decision: .discard)
    : LiveActivityPlan(decision: .create, runRef: runRef, host: host, sessionId: sessionId, state: state(1), sinceMs: sinceMs)
}
