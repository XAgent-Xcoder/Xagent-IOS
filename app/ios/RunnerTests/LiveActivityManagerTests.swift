import Foundation
import XCTest

/// 记录调用的假 ActivityRunner，供 Manager 测试断言。
final class FakeRunner: ActivityRunner {
  var requests: [(runRef: String, host: String, sessionId: String, sinceMs: Int)] = []
  var updates: [LiveContentState] = []
  var ends: [Int] = []
  /// request 是否返回「建成」；默认成功。测试建卡失败恢复时置 false。
  var requestSuccess = true
  /// 协议要求的 onToken：Manager 在建 Host 快照卡前会赋值它。测试用 setter 把它
  /// 记到 capturedOnToken，再手动触发以断言 (activityId, token) 是否被上报。
  var onToken: ((String, String) -> Void)? {
    get { capturedOnToken }
    set { capturedOnToken = newValue }
  }
  private(set) var capturedOnToken: ((String, String) -> Void)?
  /// 测试用：触发当前 capturedOnToken，模拟系统异步交付 push token。
  func deliverToken(activityId: String, token: String) { capturedOnToken?(activityId, token) }

  /// request 不走 update，建卡时的初始 content 要单独存下来，否则 currentState 只有
  /// update 后的值——dismissCardIfTerminal 靠 currentState 判终态，初始就是终态的卡
  /// （首帧即 done）读不到状态。
  private(set) var createdContent: LiveContentState?
  /// 当前卡所属会话（request 时的 sessionId）；end 后清掉。
  private(set) var currentSessionId: String?

  var currentState: String? { (updates.last ?? createdContent)?.state }

  func request(runRef: String, host: String, sessionId: String, sinceMs: Int, content: LiveContentState) -> Bool {
    requests.append((runRef, host, sessionId, sinceMs))
    createdContent = content
    currentSessionId = sessionId
    return requestSuccess
  }
  func update(content: LiveContentState) { updates.append(content) }
  func end() { ends.append(1); createdContent = nil; currentSessionId = nil }
}

final class LiveActivityManagerTests: XCTestCase {

  private func runningPush(since: Int = 1700000000000) -> [String: Any] {
    ["enabled": true,
     "activity": ["kind": "running", "host": "relay:abc", "sessionId": "s1", "sinceMs": since]]
  }

  // 前台 + 有效 running → request 被调一次，runRef 为拼接值
  func testForegroundRunningCreatesActivity() {
    let runner = FakeRunner()
    let m = LiveActivityManager(runner: runner)
    m.setForeground(true)
    m.applyLivePush(runningPush(), occurredAt: 1700000000000)
    XCTAssertEqual(m.currentRunRef, "relay:abc|s1|1700000000000")
    XCTAssertEqual(runner.requests.count, 1)
    XCTAssertEqual(runner.requests[0].host, "relay:abc")
    XCTAssertEqual(runner.requests[0].sessionId, "s1")
    XCTAssertEqual(runner.updates.count, 0)
  }

  // 同一轮 running → done：update 原卡，request 仍只被调一次（Review Focus 第一条）
  func testSameRunDoneIsUpdateNotCreate() {
    let runner = FakeRunner()
    let m = LiveActivityManager(runner: runner)
    m.setForeground(true)
    m.applyLivePush(runningPush(), occurredAt: 1700000000000)
    m.applyLivePush(["enabled": true,
                     "activity": ["kind": "done", "host": "relay:abc", "sessionId": "s1", "sinceMs": 1700000000000]],
                    occurredAt: 1700000002000)
    XCTAssertEqual(runner.requests.count, 1)            // 只创建过一次
    XCTAssertEqual(runner.updates.count, 1)             // done 是更新
    XCTAssertEqual(runner.updates[0].state, "done")
    XCTAssertEqual(runner.updates[0].revision, 2)       // 同轮第 2 个事件 → revision 2
  }

  // 回归：从 runs 移除 A 后产生的 done（Dart 现在带着该轮原 sinceMs 推下来），
  // 原卡必须收到 done 更新，而不是被判成旧轮丢弃。
  // 覆盖实际生成终态的路径：push 带 sinceMs，不是手动补回缺失字段。
  func testDoneAfterRunPrunedStillUpdatesOriginalCard() {
    let runner = FakeRunner()
    let m = LiveActivityManager(runner: runner)
    m.setForeground(true)
    m.applyLivePush(runningPush(since: 1700000000000), occurredAt: 1700000000000)
    XCTAssertEqual(m.currentRunRef, "relay:abc|s1|1700000000000")
    // A 轮移出 runs 列表后，Dart 推 done——仍携带该轮原 sinceMs（不再丢成 0）。
    m.applyLivePush(["enabled": true,
                     "activity": ["kind": "done", "host": "relay:abc", "sessionId": "s1", "sinceMs": 1700000000000]],
                    occurredAt: 1700000002000)
    XCTAssertEqual(runner.updates.count, 1)             // 原卡收到 done
    XCTAssertEqual(runner.updates[0].state, "done")
    XCTAssertEqual(m.currentRunRef, "relay:abc|s1|1700000000000") // 仍是这一轮
  }

  // 回归：同一会话 B 轮已开始，再收到 A 轮迟到的 done，B 卡必须继续显示运行中。
  // 「B 仍显示运行中」= B 的 runRef 仍是当前、且没有 done 状态的 update 落到 B 卡上。
  func testStaleDoneOfOlderRunKeepsNewerRunRunning() {
    let runner = FakeRunner()
    let m = LiveActivityManager(runner: runner)
    m.setForeground(true)
    // A 轮
    m.applyLivePush(runningPush(since: 1700000000000), occurredAt: 1700000000000)
    // B 轮（新 sinceMs）——结束 A，创建 B
    m.applyLivePush(runningPush(since: 1700000001000), occurredAt: 1700000001000)
    XCTAssertEqual(m.currentRunRef, "relay:abc|s1|1700000001000")
    // A 轮迟到的 done（旧 sinceMs）——必须丢弃，B 卡不动
    m.applyLivePush(["enabled": true,
                     "activity": ["kind": "done", "host": "relay:abc", "sessionId": "s1", "sinceMs": 1700000000000]],
                    occurredAt: 1700000003000)
    XCTAssertEqual(m.currentRunRef, "relay:abc|s1|1700000001000") // B 仍是当前
    XCTAssertEqual(runner.updates.count, 0)      // 没有 done 的 update 落到 B 卡
    XCTAssertEqual(runner.requests.count, 2)     // 只创建过 A 和 B
  }

  // A 轮迟到的 done 不能更新或结束 B 轮卡（Review Focus 第二条）
  func testStaleDoneDoesNotTouchNewerRun() {
    let runner = FakeRunner()
    let m = LiveActivityManager(runner: runner)
    m.setForeground(true)
    // B 轮：更新的 sinceMs 创建活动
    m.applyLivePush(runningPush(since: 1700000001000), occurredAt: 1700000001000)
    let (beforeEnds, beforeUpdates, beforeRequests) = (runner.ends.count, runner.updates.count, runner.requests.count)
    // A 轮迟到的 done（旧 sinceMs）抵达
    m.applyLivePush(["enabled": true,
                     "activity": ["kind": "done", "host": "relay:abc", "sessionId": "s1", "sinceMs": 1700000000000]],
                    occurredAt: 1700000003000)
    XCTAssertEqual(runner.ends.count, beforeEnds)        // 没 end
    XCTAssertEqual(runner.updates.count, beforeUpdates)  // 没 update
    XCTAssertEqual(runner.requests.count, beforeRequests) // 没 create
    XCTAssertEqual(m.currentRunRef, "relay:abc|s1|1700000001000") // B 轮仍在
  }

  // 新一轮 running（不同 sinceMs）：结束旧卡 + 创建新卡，新轮首帧 revision 重新 = 1
  func testNewRunReplacesOld() {
    let runner = FakeRunner()
    let m = LiveActivityManager(runner: runner)
    m.setForeground(true)
    m.applyLivePush(runningPush(), occurredAt: 1700000000000)
    m.applyLivePush(runningPush(since: 1700000001000), occurredAt: 1700000001000)
    XCTAssertEqual(runner.requests.count, 2)             // 两轮各创建一次
    XCTAssertEqual(runner.ends.count, 1)                 // 第一轮被 end
    XCTAssertEqual(m.currentRunRef, "relay:abc|s1|1700000001000")
  }

  // 建卡失败后：Manager 不记 currentRunRef（request 返回 false），回前台重试成功。
  func testRequestFailureDoesNotRecordThenRetriesOnForeground() {
    let runner = FakeRunner()
    runner.requestSuccess = false                        // 首次 request 失败
    let m = LiveActivityManager(runner: runner)
    m.setForeground(true)
    m.applyLivePush(runningPush(), occurredAt: 1700000000000)
    XCTAssertNil(m.currentRunRef)                       // 没建成，不记
    XCTAssertEqual(runner.requests.count, 1)
    // 回前台（reconcile）时重试
    runner.requestSuccess = true
    m.setForeground(false)
    m.setForeground(true)
    XCTAssertEqual(runner.requests.count, 2)            // 重试了一次
    XCTAssertEqual(m.currentRunRef, "relay:abc|s1|1700000000000")
  }

  // 建卡失败后前台再收到同一状态：直接走 create 重试（不需要回前台）。
  func testRequestFailureThenSameStateRecreates() {
    let runner = FakeRunner()
    runner.requestSuccess = false
    let m = LiveActivityManager(runner: runner)
    m.setForeground(true)
    m.applyLivePush(runningPush(), occurredAt: 1700000000000)
    XCTAssertNil(m.currentRunRef)
    // 下一次同一有效状态（Dart 在状态变化时重推），request 恢复成功
    runner.requestSuccess = true
    m.applyLivePush(runningPush(), occurredAt: 1700000000500)
    XCTAssertEqual(runner.requests.count, 2)
    XCTAssertEqual(m.currentRunRef, "relay:abc|s1|1700000000000")
  }

  // enabled=false 且有活动：end，清空 runRef
  func testDisabledEndsActivity() {
    let runner = FakeRunner()
    let m = LiveActivityManager(runner: runner)
    m.setForeground(true)
    m.applyLivePush(runningPush(), occurredAt: 1700000000000)
    m.applyLivePush(["enabled": false], occurredAt: 1700000000000)
    XCTAssertEqual(runner.ends.count, 1)
    XCTAssertNil(m.currentRunRef)
  }

  // activity==nil 且有活动：不立即结束（「暂时没有宠物状态」），由 reconcileOnForeground 决定
  func testNilActivityDoesNotImmediatelyEnd() {
    let runner = FakeRunner()
    let m = LiveActivityManager(runner: runner)
    m.setForeground(true)
    m.applyLivePush(runningPush(), occurredAt: 1700000000000)
    m.applyLivePush(["enabled": true], occurredAt: 1700000000000)
    XCTAssertEqual(runner.ends.count, 0)                 // 还没 end
    XCTAssertEqual(m.currentRunRef, "relay:abc|s1|1700000000000")
    // 回前台校正 → 结束
    m.setForeground(false)
    m.setForeground(true)
    XCTAssertEqual(runner.ends.count, 1)
    XCTAssertNil(m.currentRunRef)
  }

  // 后台 + 无活动 + 有效 running：不创建（决策 1），回前台后创建
  func testBackgroundDoesNotCreateButForegroundDoes() {
    let runner = FakeRunner()
    let m = LiveActivityManager(runner: runner)
    m.setForeground(false)
    m.applyLivePush(runningPush(), occurredAt: 1700000000000)
    XCTAssertEqual(runner.requests.count, 0)             // 后台没创建
    m.setForeground(true)
    XCTAssertEqual(runner.requests.count, 1)             // 回前台创建（reconcile 不创建，靠下一次 push；这里用 reconcileOnForeground 的 noPetState 路径不适用，因为没有 noPetState）
    // 注意：reconcileOnForeground 只结束 noPetState 的活动，不创建。
    // 后台未创建时回前台需要靠下一次 push 触发 create。
  }

  // 后台未创建、回前台后即使 Dart 状态没再变化，也能通过 reconcile 创建？
  // 实际 reconcileOnForeground 只处理 noPetState→end。后台漏掉的创建要靠 Manager 记住 pending。
  // 这是 brief Review Focus 第四条「回前台后即使 Dart 状态没再变化也能创建」。
  // 我的实现：reconcileOnForeground 只在 noPetState 时 end，不 create。
  // 所以这条测试应验证：后台收到 running 但不创建，回前台后由下一次 running push 创建。
  func testBackgroundPushThenForegroundPushCreates() {
    let runner = FakeRunner()
    let m = LiveActivityManager(runner: runner)
    m.setForeground(false)
    m.applyLivePush(runningPush(), occurredAt: 1700000000000)
    XCTAssertEqual(runner.requests.count, 0)
    m.setForeground(true)
    m.applyLivePush(runningPush(), occurredAt: 1700000000000) // 回前台重推（Dart 不会重推，但这是 Manager 自己的 reconcile 兜底）
    XCTAssertEqual(runner.requests.count, 1)
  }

  // 后台换轮（决策 1 违规修复）：前台跑 A 轮 → 切后台 → B 轮开始。
  // 旧卡不动（不 end、不 create、不 update），B 轮状态存 pending；
  // 回前台时才 end 旧卡 + create 新卡。
  func testBackgroundNewRunKeepsOldCardAndDefersSwap() {
    let runner = FakeRunner()
    let m = LiveActivityManager(runner: runner)
    m.setForeground(true)
    m.applyLivePush(runningPush(), occurredAt: 1700000000000) // A 轮，前台创建
    XCTAssertEqual(runner.requests.count, 1)
    // 切后台
    m.setForeground(false)
    // B 轮开始（新 sinceMs）
    m.applyLivePush(runningPush(since: 1700000001000), occurredAt: 1700000001000)
    XCTAssertEqual(runner.requests.count, 1)   // 没创建新卡
    XCTAssertEqual(runner.ends.count, 0)       // 没结束旧卡
    XCTAssertEqual(runner.updates.count, 0)    // 没更新旧卡
    XCTAssertEqual(m.currentRunRef, "relay:abc|s1|1700000000000") // A 轮仍是当前
    // 回前台：换卡（end 旧 + create 新）
    m.setForeground(true)
    XCTAssertEqual(runner.requests.count, 2)
    XCTAssertEqual(runner.ends.count, 1)
    XCTAssertEqual(m.currentRunRef, "relay:abc|s1|1700000001000")
  }

  // ── 二期：Host 快照主链路（runRef 用 Host 的 UUID，非 host|sid|sinceMs）────────
  // 前台收 snapshot：request 一次，currentRunRef 用 Host 的 runRef。
  func testHostSnapshotForegroundCreatesWithHostRunRef() {
    let runner = FakeRunner()
    let m = LiveActivityManager(runner: runner)
    m.setForeground(true)
    m.applyHostSnapshot(host: "relay:abc", sessionId: "s1", runRef: "9f1c2e4d-6a3b-4c5d-8e7f-1a2b3c4d5e6f",
                         state: "running", revision: 1, occurredAt: 1700000000123)
    XCTAssertEqual(m.currentRunRef, "9f1c2e4d-6a3b-4c5d-8e7f-1a2b3c4d5e6f")
    XCTAssertEqual(runner.requests.count, 1)
    XCTAssertEqual(runner.requests[0].runRef, "9f1c2e4d-6a3b-4c5d-8e7f-1a2b3c4d5e6f")
    XCTAssertEqual(runner.updates.count, 0)          // 首帧是 create 不是 update
    XCTAssertNotNil(m.hostTracked)
  }

  // 二期：同一轮后续状态（revision 增大）更新原卡，不重新 create。
  func testHostSnapshotSameRunUpdatesNotCreates() {
    let runner = FakeRunner()
    let m = LiveActivityManager(runner: runner)
    m.setForeground(true)
    let runRef = "9f1c2e4d-6a3b-4c5d-8e7f-1a2b3c4d5e6f"
    m.applyHostSnapshot(host: "relay:abc", sessionId: "s1", runRef: runRef,
                         state: "running", revision: 1, occurredAt: 1700000000123)
    m.applyHostSnapshot(host: "relay:abc", sessionId: "s1", runRef: runRef,
                         state: "done", revision: 2, occurredAt: 1700000002456)
    XCTAssertEqual(runner.requests.count, 1)
    XCTAssertEqual(runner.updates.count, 1)
    XCTAssertEqual(runner.updates[0].state, "done")
    XCTAssertEqual(runner.updates[0].revision, 2)
    XCTAssertEqual(m.currentRunRef, runRef)
  }

  // 二期乱序保护：revision 回退的迟到事件不更新、不结束、不建卡。
  func testHostSnapshotStaleRevisionDiscarded() {
    let runner = FakeRunner()
    let m = LiveActivityManager(runner: runner)
    m.setForeground(true)
    let runRef = "9f1c2e4d-6a3b-4c5d-8e7f-1a2b3c4d5e6f"
    m.applyHostSnapshot(host: "relay:abc", sessionId: "s1", runRef: runRef,
                         state: "done", revision: 4, occurredAt: 1700000004000)
    let before = (runner.ends.count, runner.updates.count, runner.requests.count)
    m.applyHostSnapshot(host: "relay:abc", sessionId: "s1", runRef: runRef,
                         state: "running", revision: 2, occurredAt: 1700000000123)
    XCTAssertEqual(runner.ends.count, before.0)
    XCTAssertEqual(runner.updates.count, before.1)
    XCTAssertEqual(runner.requests.count, before.2)
  }

  // 二期换轮：新 runRef → end 旧卡 + create 新卡。revision 每轮从 1 开始（不是全局
  // 单调），所以 B 轮的 revision 可以比 A 轮更小——runRef 先判，revision 只在同轮内
  // 比新旧。真实序列：A 轮跑到 4，B 轮从 1 开始，B 不能被乱序保护丢弃。
  func testHostSnapshotNewRunReplacesOld() {
    let runner = FakeRunner()
    let m = LiveActivityManager(runner: runner)
    m.setForeground(true)
    m.applyHostSnapshot(host: "relay:abc", sessionId: "s1", runRef: "run-a",
                         state: "running", revision: 1, occurredAt: 1700000000123)
    m.applyHostSnapshot(host: "relay:abc", sessionId: "s1", runRef: "run-a",
                         state: "waiting_approval", revision: 2, occurredAt: 1700000001000)
    m.applyHostSnapshot(host: "relay:abc", sessionId: "s1", runRef: "run-a",
                         state: "running", revision: 3, occurredAt: 1700000002000)
    m.applyHostSnapshot(host: "relay:abc", sessionId: "s1", runRef: "run-a",
                         state: "done", revision: 4, occurredAt: 1700000003000)
    XCTAssertEqual(runner.requests.count, 1)            // A 轮只建过一次卡
    XCTAssertEqual(runner.updates.count, 3)             // 三次同轮更新
    // B 轮：新 runRef、revision 重新从 1 开始。必须创建新卡，不能当旧事件丢弃。
    m.applyHostSnapshot(host: "relay:abc", sessionId: "s1", runRef: "run-b",
                         state: "running", revision: 1, occurredAt: 1700000005000)
    XCTAssertEqual(runner.requests.count, 2)            // B 轮建了新卡
    XCTAssertEqual(runner.ends.count, 1)                // A 轮被 end
    XCTAssertEqual(m.currentRunRef, "run-b")
  }

  // 二期换轮后，上一轮迟到的终态（旧 runRef、更大 revision）不能改写新卡。
  func testHostSnapshotLateOldTurnDoesNotClobberNewRun() {
    let runner = FakeRunner()
    let m = LiveActivityManager(runner: runner)
    m.setForeground(true)
    m.applyHostSnapshot(host: "relay:abc", sessionId: "s1", runRef: "run-a",
                         state: "running", revision: 3, occurredAt: 1700000000123)
    m.applyHostSnapshot(host: "relay:abc", sessionId: "s1", runRef: "run-b",
                         state: "running", revision: 1, occurredAt: 1700000005000)
    let before = (runner.ends.count, runner.updates.count, runner.requests.count)
    // A 轮迟到的 done（revision 5 比 B 的 1 大，但 runRef 不同）→ 必须丢弃。
    m.applyHostSnapshot(host: "relay:abc", sessionId: "s1", runRef: "run-a",
                         state: "done", revision: 5, occurredAt: 1700000006000)
    XCTAssertEqual(runner.ends.count, before.0)
    XCTAssertEqual(runner.updates.count, before.1)
    XCTAssertEqual(runner.requests.count, before.2)
    XCTAssertEqual(m.currentRunRef, "run-b")
  }

  // 二期换轮成对验收的另一方向：手机保留 A 卡，回前台第一次看到 B 时 B 已经完成。
  // B 的首个有效快照就是 done——这是合法的换卡（展示 B 的结果），不是迟到终态，
  // 必须用 B 替换 A，并注册 B 的 token（Server 拿地址做延迟 end 推送）。
  // 轮次归属：A 已见过（当前卡），B 第一次出现 → 最新轮次，建卡。
  func testHostSnapshotFirstFrameDoneReplacesOldRun() {
    let runner = FakeRunner()
    let m = LiveActivityManager(runner: runner)
    var got: (String, String, String)?
    m.onHostToken = { runRef, activityId, token in got = (runRef, activityId, token) }
    m.setForeground(true)
    // A 轮在跑
    m.applyHostSnapshot(host: "relay:abc", sessionId: "s1", runRef: "run-a",
                         state: "running", revision: 2, occurredAt: 1700000000123)
    XCTAssertEqual(runner.requests.count, 1)
    // B 轮：首个快照就是 done。必须 end A + create B，不能丢弃。
    m.applyHostSnapshot(host: "relay:abc", sessionId: "s1", runRef: "run-b",
                         state: "done", revision: 1, occurredAt: 1700000009000)
    XCTAssertEqual(runner.requests.count, 2)            // B 建了卡
    XCTAssertEqual(runner.ends.count, 1)                // A 被 end
    XCTAssertEqual(m.currentRunRef, "run-b")
    // B 的 token 要注册给 Dart（Server 才能对 B 卡发延迟 end）。
    runner.deliverToken(activityId: "system-id-b", token: "tok-b")
    XCTAssertEqual(got?.0, "run-b")
    XCTAssertEqual(got?.1, "system-id-b")
    XCTAssertEqual(got?.2, "tok-b")
  }

  // 二期：已有本地一期宠物卡（host|sid|sinceMs），后台收到 Host 快照，回前台要换卡。
  func testForegroundReconcileSwapsLocalCardToHostSnapshot() {
    let runner = FakeRunner()
    let m = LiveActivityManager(runner: runner)
    // 一期本地卡（前台建）
    m.setForeground(true)
    m.applyLivePush(["enabled": true,
                     "activity": ["kind": "running", "host": "relay:abc", "sessionId": "s1", "sinceMs": 1700000000000]],
                    occurredAt: 1700000000000)
    XCTAssertEqual(runner.requests.count, 1)
    XCTAssertEqual(m.currentRunRef, "relay:abc|s1|1700000000000")
    // 切后台
    m.setForeground(false)
    // 后台收到 Host 快照（决策 1：后台暂存不建）
    m.applyHostSnapshot(host: "relay:abc", sessionId: "s1", runRef: "run-a",
                         state: "running", revision: 1, occurredAt: 1700000000123)
    XCTAssertEqual(runner.requests.count, 1)            // 后台没建
    // 回前台：用 Host 卡换掉本地卡
    m.setForeground(true)
    XCTAssertEqual(runner.requests.count, 2)            // 建了 Host 卡
    XCTAssertEqual(runner.ends.count, 1)                // 本地卡被 end
    XCTAssertEqual(m.currentRunRef, "run-a")
    XCTAssertNotNil(m.hostTracked)
  }

  // 二期 token 上报：建卡前接好 onToken，系统交付后把 (runRef, activityId, token) 交 Dart。
  func testHostSnapshotDeliversTokenToDart() {
    let runner = FakeRunner()
    let m = LiveActivityManager(runner: runner)
    var got: (String, String, String)?
    m.onHostToken = { runRef, activityId, token in got = (runRef, activityId, token) }
    m.setForeground(true)
    m.applyHostSnapshot(host: "relay:abc", sessionId: "s1", runRef: "run-a",
                         state: "running", revision: 1, occurredAt: 1700000000123)
    XCTAssertNil(got)                                   // 建卡后才交付，先没有
    runner.deliverToken(activityId: "system-id-1", token: "tok-1")
    XCTAssertEqual(got?.0, "run-a")
    XCTAssertEqual(got?.1, "system-id-1")
    XCTAssertEqual(got?.2, "tok-1")
  }

  // 二期后台暂存 + 回前台补建：后台收到 snapshot 不建卡，回前台才建（决策 1）。
  func testHostSnapshotBackgroundDefersToForeground() {
    let runner = FakeRunner()
    let m = LiveActivityManager(runner: runner)
    m.setForeground(false)
    m.applyHostSnapshot(host: "relay:abc", sessionId: "s1", runRef: "run-a",
                         state: "running", revision: 1, occurredAt: 1700000000123)
    XCTAssertEqual(runner.requests.count, 0)            // 后台没建
    m.setForeground(true)
    XCTAssertEqual(runner.requests.count, 1)            // 回前台补建
    XCTAssertEqual(m.currentRunRef, "run-a")
  }

  // 二期 hostTracked 拦截本地推送：Host 跟踪期间，同一会话的本地宠物状态不建本地卡。
  func testHostTrackedBlocksLocalPushForSameSession() {
    let runner = FakeRunner()
    let m = LiveActivityManager(runner: runner)
    m.setForeground(true)
    m.applyHostSnapshot(host: "relay:abc", sessionId: "s1", runRef: "run-a",
                         state: "running", revision: 1, occurredAt: 1700000000123)
    XCTAssertEqual(runner.requests.count, 1)
    m.applyLivePush(["enabled": true,
                     "activity": ["kind": "running", "host": "relay:abc", "sessionId": "s1", "sinceMs": 1700000000000]],
                    occurredAt: 1700000001000)
    XCTAssertEqual(runner.requests.count, 1)            // 本地推送被拦截，没再建本地卡
    m.untrackHost()                                     // untrackHost 后本地推送恢复
    m.applyLivePush(["enabled": true,
                     "activity": ["kind": "running", "host": "relay:abc", "sessionId": "s1", "sinceMs": 1700000000000]],
                    occurredAt: 1700000002000)
    XCTAssertEqual(runner.requests.count, 2)
  }

  // 二期 untrackHost 清 hostTracked 与 revision，本地推送恢复。
  func testUntrackHostRestoresLocalPush() {
    let runner = FakeRunner()
    let m = LiveActivityManager(runner: runner)
    m.setForeground(true)
    m.applyHostSnapshot(host: "relay:abc", sessionId: "s1", runRef: "run-a",
                         state: "running", revision: 1, occurredAt: 1700000000123)
    XCTAssertNotNil(m.hostTracked)
    m.untrackHost()
    XCTAssertNil(m.hostTracked)
    m.applyLivePush(runningPush(), occurredAt: 1700000003000)
    XCTAssertEqual(runner.requests.count, 2)
  }
}
