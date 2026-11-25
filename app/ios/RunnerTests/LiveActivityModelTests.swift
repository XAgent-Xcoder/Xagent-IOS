import Foundation
import XCTest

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
