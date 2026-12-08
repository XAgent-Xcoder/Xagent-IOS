// Live Activity 的管理器与其执行抽象。不 import ActivityKit，macOS 可测。
// SystemActivityRunner（真正调 ActivityKit）在 iOS-only 的 LiveActivityAttributes.swift
// 里；本文件只含协议、管理器状态机，供 SPM 包测试。

/// 抽象 ActivityKit 调用以便测试。request 传三个字段而非 ActivityAttributes，
/// 使本文件不依赖 iOS-only 类型。request 返回本次是否真正建成（失败时 Manager
/// 不记 currentRunRef，后续状态或回前台可重试）。onToken 在系统交付 push token
/// 时回调（参数依次为 activityId、token；一期本地建卡不设置，二期 Host 快照建卡时设置）。
protocol ActivityRunner: AnyObject {
  var onToken: ((String, String) -> Void)? { get set }
  /// 当前卡的真实状态（ContentState.state）；无卡时 nil。终态判断以系统侧为准，
  /// 不依赖 Dart 侧可能被后台挂起弄过期的标志。
  var currentState: String? { get }
  /// 当前卡所属会话（attributes.sessionId）；无卡时 nil。见 currentState 的注释。
  var currentSessionId: String? { get }
  @discardableResult
  func request(runRef: String, host: String, sessionId: String, sinceMs: Int, content: LiveContentState) -> Bool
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
  /// 二期：当前正被 Host 跟踪的 (host, sessionId)。非 nil 时，针对同一会话的本地
  /// 宠物状态推送由 Host 经 APNs 驱动（见 applyLivePush 的拦截），不再走本地建卡，
  /// 避免本地 runRef 与 Host runRef 互踩、把 Host 卡换回本地卡。
  private(set) var hostTracked: (host: String, sessionId: String)?
  /// 二期：Host 快照建卡后系统交付 push token 的回调（参数依次为 runRef、activityId、token）。
  /// 由 App 胶水（DshGoChannels）接到 Dart，向 Server 注册 / 轮换 / 结束订阅。本地卡不设置。
  var onHostToken: ((String, String, String) -> Void)?
  /// 二期：Host 卡的 revision（Host 维护，乱序保护）。
  private var hostRevision = 0
  /// 二期：本 App 会话内见过的 Host runRef 集合。Host 一轮结束才开下一轮，轮次严格
  /// 先后，所以一个 runRef 第一次出现就是最新轮次；已经见过、现在又不是当前卡的
  /// runRef，是上一轮迟到的重放，丢弃。不用 occurredAt 判跨轮新旧——迟到的旧轮终态
  /// 其 occurredAt 可能比新轮还晚（重发/补报），时间戳挡不住；用轮次归属才挡得住。
  private var seenRunRefs = Set<String>()
  /// 二期：后台收到但没建成的 Host 快照，回前台再建（决策 1）。
  private var pendingHostSnapshot: (host: String, sessionId: String, runRef: String, state: String, revision: Int, occurredAt: Int, sinceMs: Int)?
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
      // 不 return：卡刚结束，但若后台漏了一条 Host 快照，仍要补建。落到末尾。
    }
    if let p = pending {
      guard let runRef = p.runRef, let host = p.host,
            let sessionId = p.sessionId, let state = p.state else { pending = nil; return }
      // 换卡：有活动则 end 旧卡
      if currentRunRef != nil { runner.end() }
      runner.onToken = nil
      guard runner.request(runRef: runRef, host: host, sessionId: sessionId, sinceMs: p.sinceMs, content: state) else {
        return   // 失败：保持 pending，下一次 push 或回前台再试
      }
      currentRunRef = runRef
      revisionCounter = state.revision
      pending = nil
      noPetState = false
    }
    // 二期：本地校正做完后，若后台漏了一条 Host 快照且当前没有卡，补建。
    reconcileHostSnapshotOnForeground()
  }

  func applyLivePush(_ push: [String: Any]?, occurredAt: Int = 0) {
    // 二期拦截：这个会话正由 Host 经 APNs 驱动。本地宠物状态不再走建卡路径，
    // 否则本地 runRef 会用 host|sid|sinceMs 把 Host 卡（Host runRef）换掉，订阅许可作废。
    // 等 Host 跟踪结束（untrackHost）或回前台校正后，本地推送才恢复。
    if let tracked = hostTracked, let activity = push?["activity"] as? [String: Any],
       (activity["host"] as? String) == tracked.host,
       (activity["sessionId"] as? String) == tracked.sessionId {
      return
    }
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
      runner.onToken = nil
      guard runner.request(runRef: runRef, host: host, sessionId: sessionId, sinceMs: plan.sinceMs, content: state) else {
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

  // ── 二期：Host 快照主链路 ───────────────────────────────────────────────
  // 收到 Dart 转来的 Host `managedAgent/trackLiveActivity` 快照（协议 §3.0）。
  // runRef 是 Host 分配的 UUID，与本地 host|sid|sinceMs 拼法不同。收到时：
  // 同一轮更新同一张卡（同 runRef，按 revision 判新旧）；换轮后上一轮迟到的终态
  // 不会改写新卡（token 归属 + 乱序保护）。本类只负责取快照与清理，卡的实际结束由
  // Server 的 APNs 终态/延迟 end 推送驱动（协议 §4），不在本地 end。
  //
  // 注意 revision 是**每轮从 1 开始**，不是全局单调。所以必须先判 runRef：
  // 同一轮（currentRunRef == runRef）才用 revision 做乱序保护；换轮（新 runRef）
  // 直接 end 旧卡 + create 新卡，首帧 revision 从 Host 值记并重置 hostRevision。
  // 不能先比 revision 再判 runRef，否则「A 轮到 4，B 轮从 1 开始」会把 B 当旧事件丢弃。
  func applyHostSnapshot(host: String, sessionId: String, runRef: String, state: String, revision: Int, occurredAt: Int, sinceMs: Int = 0) {
    hostTracked = (host, sessionId)
    let content = LiveContentState(state: state, revision: revision, occurredAt: occurredAt)
    if currentRunRef == runRef {
      // 同一轮：乱序 / 重发保护。Host revision 在同一轮内单调递增，回退或相等
      // 说明是旧事件或重复上报，丢弃。
      guard revision > hostRevision else { return }
      runner.update(content: content)
      hostRevision = revision
      return
    }
    // 换轮：当前卡是另一轮（或无卡）。用轮次归属判新旧——Host 一轮结束才开下一轮，
    // 轮次在时间上严格先后。一个 runRef 第一次出现就是最新轮次，直接 end 旧卡 + create
    // 新卡；已经见过（seenRunRefs 里）的 runRef 又回到面前，是上一轮迟到的重放/重发，
    // 丢弃，不能 end 当前卡。不用 revision（每轮从 1 开始，跨轮不可比），也不用
    // occurredAt（迟到的旧轮终态其 occurredAt 可能比新轮还晚，时间戳挡不住）。
    if currentRunRef != nil, seenRunRefs.contains(runRef) { return }
    // 换轮或首建：前台才建卡；后台存 pending。首帧即终态同样要建（展示结果，Server
    // 的延迟 end 推送再结束它），并注册它的 token——否则 Server 拿不到这张卡的地址。
    guard isAppForeground else {
      pendingHostSnapshot = (host, sessionId, runRef, state, revision, occurredAt, sinceMs)
      return
    }
    if currentRunRef != nil { runner.end() }
    // 建卡前先接好 push-token 回调，避免 Activity.request 之后异步交付的 token
    // 早于本赋值落下被错过。runner.onToken 在 token 交付时回调 (activityId, token)，
    // 带上 runRef 交给 Dart 向 Server 注册 / 轮换订阅。
    runner.onToken = { [weak self] activityId, token in
      self?.onHostToken?(runRef, activityId, token)
    }
    let ok = runner.request(runRef: runRef, host: host, sessionId: sessionId, sinceMs: sinceMs, content: content)
    guard ok else {
      pendingHostSnapshot = (host, sessionId, runRef, state, revision, occurredAt, sinceMs)
      return
    }
    currentRunRef = runRef
    hostRevision = revision
    seenRunRefs.insert(runRef)
    pendingHostSnapshot = nil
  }

  /// Host 跟踪结束（终态 done/failed/stopped/ended，或用户切走、Host 掉线后补报完成）。
  /// 清 hostTracked，让本地推送恢复；不主动 end 卡——卡由 Server 的终态 update 显示结果，
  /// 再经 Server 的 APNs end 推送（带 stale-date）自动结束（协议 §4 展示窗口）。
  func untrackHost() {
    hostTracked = nil
    pendingHostSnapshot = nil
    hostRevision = 0
    seenRunRefs = []
  }

  /// 用户在 App 内查看了某会话的终态（点灵动岛深链进来、点横幅进来、看着该会话，或该会话
  /// 开始新一轮）：若当前卡属于 [sessionId] 且是终态，就地 end 它。判断用的是卡自身的
  /// 系统侧状态与 attributes.sessionId（卡还在系统里它们就在），不是 Dart 跟踪表——后者在
  /// 任务终态后 reconcile 报 TURN_NOT_ACTIVE 时被清成 nil，会让「点岛进来」的 dismiss 条件
  /// 永远不成立、卡一直挂着。终态判断也以此为准（任务后台完成时 Dart 的标志是过期的）。
  /// 非终态（还在跑）或别的会话的卡不动——看了运行中的任务不能把岛收掉。
  func dismissCardIfTerminal(_ sessionId: String) {
    guard currentRunRef != nil else { return }
    if runner.currentSessionId != sessionId { return }
    let state = runner.currentState
    if state != "done" && state != "failed" && state != "stopped" && state != "ended" { return }
    runner.end()
    currentRunRef = nil
    noPetState = false
    revisionCounter = 0
    pending = nil
    untrackHost()
  }

  /// 回前台补建后台漏掉的 Host 快照（决策 1 的 Host 版）。
  /// 在 reconcileOnForeground 之后调用：本地 pending 优先，没有才补 Host 快照。
  /// 当前若已有「一期本地卡」（currentRunRef 非 nil 且不是 Host 卡），用 Host 快照
  /// 换掉它（end 旧卡 + create 新卡）；Host 卡本身已是 current 时不重复建。
  func reconcileHostSnapshotOnForeground() {
    guard let snap = pendingHostSnapshot else { return }
    guard isAppForeground else { return }
    // 本地卡存在但不是 Host 卡（一期宠物卡，runRef 为 host|sid|sinceMs）→ 换卡。
    if currentRunRef != nil && currentRunRef != snap.runRef {
      runner.end()
    }
    let content = LiveContentState(state: snap.state, revision: snap.revision, occurredAt: snap.occurredAt)
    runner.onToken = { [weak self] activityId, token in
      self?.onHostToken?(snap.runRef, activityId, token)
    }
    let ok = runner.request(runRef: snap.runRef, host: snap.host, sessionId: snap.sessionId, sinceMs: snap.sinceMs, content: content)
    guard ok else { return }
    currentRunRef = snap.runRef
    hostRevision = snap.revision
    seenRunRefs.insert(snap.runRef)
    hostTracked = (snap.host, snap.sessionId)
    pendingHostSnapshot = nil
  }
}
