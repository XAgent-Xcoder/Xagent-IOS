import Foundation
import XCTest

/// 共享 fixture：Server 编码测试与 Swift 解码测试都读同一份 content-state.json，
/// 字段逐字相同（state/revision/occurredAt；runRef 不在推送体里）。
/// 优先读环境变量 DSH_FIXTURES 指向的仓库 fixtures 目录（CI 主机上可用）；
/// 否则回退到测试 bundle 内打包的 ContentStateFixture.json 资源，保证解码测试
/// 在模拟器/无 env 环境下也真正执行，而不是跳过。
private let fixtureDir = ProcessInfo.processInfo.environment["DSH_FIXTURES"] ?? ""

/// 解析共享 content-state.json 的 Data：env 优先，bundle 资源兜底；都找不到返回 nil。
private func loadFixtureData() -> Data? {
  let envPath = fixtureDir + "/content-state.json"
  if !fixtureDir.isEmpty, FileManager.default.fileExists(atPath: envPath) {
    return try? Data(contentsOf: URL(fileURLWithPath: envPath))
  }
  if let url = Bundle(for: LiveContentStateFixtureTests.self).url(forResource: "ContentStateFixture", withExtension: "json") {
    return try? Data(contentsOf: url)
  }
  return nil
}

private struct FixtureCase: Decodable {
  let name: String
  let attributes: Attributes
  let contentState: LiveContentState
}
private struct Attributes: Decodable { let runRef: String }

final class LiveContentStateFixtureTests: XCTestCase {

  /// 读共享 fixture，逐条把 content-state 解码成 LiveContentState。与 Server 编码
  /// 测试共读同一份 JSON，字段逐字对齐；任一字段被 Server 或 Swift 改坏都会在此失败。
  func testDecodesSharedContentStateFixture() throws {
    guard let data = loadFixtureData() else {
      throw XCTSkip("shared content-state.json unavailable (no DSH_FIXTURES and no bundled resource)")
    }
    let decoded = try JSONDecoder().decode(FixtureRoot.self, from: data)
    XCTAssertGreaterThanOrEqual(decoded.cases.count, 3, "fixture 至少含 running/waiting/done 三例")
    for c in decoded.cases {
      // runRef 在不可变 attributes 里，不在推送体；解码出的 content-state 只有三字段。
      XCTAssertFalse(c.attributes.runRef.isEmpty)
      XCTAssertGreaterThan(c.contentState.revision, 0)
      XCTAssertFalse(c.contentState.state.isEmpty)
      XCTAssertGreaterThanOrEqual(c.contentState.occurredAt, 0)
    }
    // 逐字段核对第一条，防止整体结构被改坏。
    let running = try XCTUnwrap(decoded.cases.first(where: { $0.name == "running-update" }))
    XCTAssertEqual(running.contentState.state, "running")
    XCTAssertEqual(running.contentState.revision, 1)
    XCTAssertEqual(running.contentState.occurredAt, 1700000000123)
    XCTAssertEqual(running.attributes.runRef, "9f1c2e4d-6a3b-4c5d-8e7f-1a2b3c4d5e6f")
    let done = try XCTUnwrap(decoded.cases.first(where: { $0.name == "done-end" }))
    XCTAssertEqual(done.contentState.state, "done")
    XCTAssertEqual(done.contentState.revision, 4)
    XCTAssertEqual(done.contentState.occurredAt, 1700000060000)
  }
}

/// fixture 顶层：{ name, description, cases: [FixtureCase] }。
private struct FixtureRoot: Decodable { let cases: [FixtureCase] }

final class LiveContentStateTests: XCTestCase {

  func testRoundTrip() throws {
    let original = LiveContentState(state: "running", revision: 3, occurredAt: 1700000000123)
    let data = try JSONEncoder().encode(original)
    let decoded = try JSONDecoder().decode(LiveContentState.self, from: data)
    XCTAssertEqual(decoded, original)
  }

  func testHashableDistinct() {
    let a = LiveContentState(state: "running", revision: 1, occurredAt: 1)
    let b = LiveContentState(state: "done", revision: 2, occurredAt: 2)
    XCTAssertNotEqual(a, b)
    XCTAssertNotEqual(a.hashValue, b.hashValue)
  }
}

final class PlanTests: XCTestCase {

  private func push(enabled: Bool = true, activity: [String: Any]? = ["kind": "running", "host": "relay:abc", "sessionId": "s1", "sinceMs": 1700000000000]) -> [String: Any] {
    ["enabled": enabled, "activity": activity ?? NSNull()]
  }

  func testNilPushNone() {
    let plan = planLiveActivity(push: nil, currentRunRef: nil, isAppForeground: true, nextRevision: 1, occurredAt: 1700000000000)
    XCTAssertEqual(plan.decision, .none)
  }

  func testDisabledWithActivityEnd() {
    let plan = planLiveActivity(push: push(enabled: false), currentRunRef: "relay:abc|s1|1700000000000", isAppForeground: true, nextRevision: 1, occurredAt: 1700000000000)
    XCTAssertEqual(plan.decision, .end)
  }

  func testDisabledNoActivityNone() {
    let plan = planLiveActivity(push: push(enabled: false), currentRunRef: nil, isAppForeground: true, nextRevision: 1, occurredAt: 1700000000000)
    XCTAssertEqual(plan.decision, .none)
  }

  func testCreateForeground() {
    let plan = planLiveActivity(push: push(), currentRunRef: nil, isAppForeground: true, nextRevision: 1, occurredAt: 1700000000000)
    XCTAssertEqual(plan.decision, .create)
    XCTAssertEqual(plan.runRef, "relay:abc|s1|1700000000000")
    XCTAssertEqual(plan.host, "relay:abc")
    XCTAssertEqual(plan.sessionId, "s1")
    XCTAssertEqual(plan.state?.state, "running")
    XCTAssertEqual(plan.state?.revision, 1)
    XCTAssertEqual(plan.state?.occurredAt, 1700000000000)
  }

  func testUpdateSameRun() {
    // same sinceMs → same run → update, not create
    let plan = planLiveActivity(push: push(), currentRunRef: "relay:abc|s1|1700000000000", isAppForeground: true, nextRevision: 2, occurredAt: 1700000000000)
    XCTAssertEqual(plan.decision, .update)
    XCTAssertEqual(plan.runRef, "relay:abc|s1|1700000000000")
    XCTAssertEqual(plan.state?.revision, 2)
  }

  func testCreateNewRun() {
    // different sinceMs + non-terminal kind → new run → create
    let plan = planLiveActivity(push: push(activity: ["kind": "running", "host": "relay:abc", "sessionId": "s1", "sinceMs": 1700000001000]), currentRunRef: "relay:abc|s1|1700000000000", isAppForeground: true, nextRevision: 1, occurredAt: 1700000001000)
    XCTAssertEqual(plan.decision, .create)
    XCTAssertEqual(plan.runRef, "relay:abc|s1|1700000001000")
  }

  func testSameRunDoneIsUpdate() {
    // same sinceMs, done → update the existing card, not create
    let plan = planLiveActivity(push: push(activity: ["kind": "done", "host": "relay:abc", "sessionId": "s1", "sinceMs": 1700000000000]), currentRunRef: "relay:abc|s1|1700000000000", isAppForeground: true, nextRevision: 4, occurredAt: 1700000002000)
    XCTAssertEqual(plan.decision, .update)
    XCTAssertEqual(plan.state?.state, "done")
    XCTAssertEqual(plan.runRef, "relay:abc|s1|1700000000000")
    XCTAssertEqual(plan.state?.occurredAt, 1700000002000)
  }

  func testStaleEventDiscarded() {
    // current run is the newer sinceMs; the push carries the old run's done → discard
    let plan = planLiveActivity(push: push(activity: ["kind": "done", "host": "relay:abc", "sessionId": "s1", "sinceMs": 1700000000000]), currentRunRef: "relay:abc|s1|1700000001000", isAppForeground: true, nextRevision: 5, occurredAt: 1700000003000)
    XCTAssertEqual(plan.decision, .discard)
  }

  func testNilActivityKeepsRun() {
    let plan = planLiveActivity(push: ["enabled": true, "activity": NSNull()], currentRunRef: "relay:abc|s1|1700000000000", isAppForeground: true, nextRevision: 3, occurredAt: 1700000000000)
    XCTAssertEqual(plan.decision, .none)
  }

  func testNilActivityNoRun() {
    let plan = planLiveActivity(push: ["enabled": true, "activity": NSNull()], currentRunRef: nil, isAppForeground: true, nextRevision: 1, occurredAt: 1700000000000)
    XCTAssertEqual(plan.decision, .none)
  }

  func testBackgroundNoCreate() {
    let plan = planLiveActivity(push: push(), currentRunRef: nil, isAppForeground: false, nextRevision: 1, occurredAt: 1700000000000)
    XCTAssertEqual(plan.decision, .none)
  }

  func testMissingIdentity() {
    let noHost = push(activity: ["kind": "running", "sessionId": "s1", "sinceMs": 1])
    XCTAssertEqual(planLiveActivity(push: noHost, currentRunRef: nil, isAppForeground: true, nextRevision: 1, occurredAt: 1).decision, .none)

    let noSid = push(activity: ["kind": "running", "host": "relay:abc", "sinceMs": 1])
    XCTAssertEqual(planLiveActivity(push: noSid, currentRunRef: nil, isAppForeground: true, nextRevision: 1, occurredAt: 1).decision, .none)
  }

  func testUnknownKindFallsBack() {
    let plan = planLiveActivity(push: push(activity: ["kind": "weird", "host": "relay:abc", "sessionId": "s1", "sinceMs": 1]), currentRunRef: nil, isAppForeground: true, nextRevision: 1, occurredAt: 1)
    XCTAssertEqual(plan.decision, .create)
    XCTAssertEqual(plan.state?.state, "running")
  }

  func testWaitingQuestion() {
    let plan = planLiveActivity(push: push(activity: ["kind": "waiting", "waitingKind": "question", "host": "relay:abc", "sessionId": "s1", "sinceMs": 1]), currentRunRef: nil, isAppForeground: true, nextRevision: 1, occurredAt: 1)
    XCTAssertEqual(plan.state?.state, "waiting_input")
  }

  func testWaitingApproval() {
    let plan = planLiveActivity(push: push(activity: ["kind": "waiting", "waitingKind": "approval", "host": "relay:abc", "sessionId": "s1", "sinceMs": 1]), currentRunRef: nil, isAppForeground: true, nextRevision: 1, occurredAt: 1)
    XCTAssertEqual(plan.state?.state, "waiting_approval")
  }

  func testWaitingDefault() {
    let plan = planLiveActivity(push: push(activity: ["kind": "waiting", "host": "relay:abc", "sessionId": "s1", "sinceMs": 1]), currentRunRef: nil, isAppForeground: true, nextRevision: 1, occurredAt: 1)
    XCTAssertEqual(plan.state?.state, "waiting_approval")
  }
}
