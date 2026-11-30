// Live Activity 的管理器与其执行抽象。不 import ActivityKit，macOS 可测。
// SystemActivityRunner（真正调 ActivityKit）在 iOS-only 的 LiveActivityAttributes.swift
// 里；本文件只含协议、管理器状态机，供 SPM 包测试。

/// 抽象 ActivityKit 调用以便测试。request 传三个字段而非 ActivityAttributes，
/// 使本文件不依赖 iOS-only 类型。request 返回本次是否真正建成（失败时 Manager
/// 不记 currentRunRef，后续状态或回前台可重试）。
protocol ActivityRunner: AnyObject {
  @discardableResult
  func request(runRef: String, host: String, sessionId: String, content: LiveContentState) -> Bool
  func update(content: LiveContentState)
  func end()
}

/// Runner 侧的活动生命周期管理：执行 planLiveActivity 的决策 + 维护状态机。
/// 决策正确性由 planLiveActivity 的测试覆盖；本类是状态机编排层。
class LiveActivityManager {
  private(set) var currentRunRef: String?
  private(set) var isAppForeground = false
  private var revisionCounter = 0
  private var noPetState = false
  /// 后台收到但没创建的有效状态（决策 1：后台不创建）。回前台时若无活动，用它创建。
  private var pending: LiveActivityPlan?
  let runner: ActivityRunner

  init(runner: ActivityRunner) {
    self.runner = runner
  }

  /// App 前后台变化（iOS 胶水里由前台通知驱动；测试直接设值）。
  func setForeground(_ foreground: Bool) {
    isAppForeground = foreground
    if foreground { reconcileOnForeground() }
  }

  /// App 回前台时显式校正（fireImmediately 不重触发，见设计稿决策 7）：
  /// 「暂时没有宠物状态」且有活动 → 结束；无活动但有后台漏掉的 pending → 创建；
  /// 有活动且有后台换轮的 pending → end 旧卡 + create 新卡。
  /// pending 的 runRef 恒异于 currentRunRef（只在换轮/无活动时暂存），无需同轮分支。
  func reconcileOnForeground() {
    if noPetState, currentRunRef != nil {
      runner.end()
      currentRunRef = nil
      noPetState = false
      revisionCounter = 0
      return
    }
    if let p = pending {
      guard let runRef = p.runRef, let host = p.host,
            let sessionId = p.sessionId, let state = p.state else { pending = nil; return }
      // 换卡：有活动则 end 旧卡
      if currentRunRef != nil { runner.end() }
      guard runner.request(runRef: runRef, host: host, sessionId: sessionId, content: state) else {
        return   // 失败：保持 pending，下一次 push 或回前台再试
      }
      currentRunRef = runRef
      revisionCounter = state.revision
      pending = nil
      noPetState = false
    }
  }

  func applyLivePush(_ push: [String: Any]?, occurredAt: Int = 0) {
    let plan = planLiveActivity(
      push: push, currentRunRef: currentRunRef,
      isAppForeground: isAppForeground,
      nextRevision: revisionCounter + 1, occurredAt: occurredAt)
    switch plan.decision {
    case .none:
      if push?["activity"] == nil {
        noPetState = true
        pending = nil            // 没有有效状态了，pending 作废
      } else if currentRunRef == nil && !isAppForeground {
        pending = plan           // 后台有效状态：记住，回前台再创建
      }
    case .create:
      // 后台换轮（决策 1）：旧卡不动，新状态存 pending，回前台再换。
      if !isAppForeground, currentRunRef != nil {
        pending = plan
        return
      }
      // 建卡失败后的重试：前台收到同一有效状态但没卡（request 曾失败），
      // 重新走 create。
      if currentRunRef != nil { runner.end() }
      revisionCounter = 0
      guard let runRef = plan.runRef, let host = plan.host,
            let sessionId = plan.sessionId, let state = plan.state else { return }
      guard runner.request(runRef: runRef, host: host, sessionId: sessionId, content: state) else {
        pending = plan           // 失败：记住，回前台再试
        return
      }
      currentRunRef = runRef
      noPetState = false
      pending = nil
    case .update:
      // 同一轮（planLiveActivity 保证 currentRunRef == runRef，非 nil）。
      guard let state = plan.state else { return }
      runner.update(content: state)
      noPetState = false
    case .end:
      runner.end()
      currentRunRef = nil
      noPetState = false
      revisionCounter = 0
      pending = nil
    case .discard:
      break
    }
    if plan.decision == .create || plan.decision == .update {
      revisionCounter += 1
    }
  }
}
