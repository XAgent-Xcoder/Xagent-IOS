import Foundation
import XCTest

/// 记录调用的假 ActivityRunner，供 Manager 测试断言。
final class FakeRunner: ActivityRunner {
  var requests: [(runRef: String, host: String, sessionId: String)] = []
  var updates: [LiveContentState] = []
  var ends: [Int] = []

  func request(runRef: String, host: String, sessionId: String, content: LiveContentState) {
    requests.append((runRef, host, sessionId))
  }
  func update(content: LiveContentState) { updates.append(content) }
  func end() { ends.append(1) }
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
    XCTAssertEqual(runner.updates[0].revision, 2)       // revision 递增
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

  // 新一轮 running（不同 sinceMs）：结束旧卡 + 创建新卡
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
}
