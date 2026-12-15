import Flutter
import Testing
import UIKit

@testable import Runner

@MainActor
struct RunnerTests {
  @Test func coldTapSurvivesUntilFirstListenerOnly() {
    let inbox = NotificationTapInbox()
    var received: [String] = []
    inbox.receive(id: "one", payload: ["sessionId": "s1"])
    inbox.listen { received.append($0["sessionId"] as? String ?? "") }
    inbox.listen(nil)
    inbox.listen { _ in received.append("replayed") }
    #expect(received == ["s1"])
  }

  @Test func sceneAndDelegateDeliverOnceButNewNotificationStillOpens() {
    let inbox = NotificationTapInbox()
    var count = 0
    inbox.listen { _ in count += 1 }
    inbox.receive(id: "one", payload: ["sessionId": "s1"])
    inbox.receive(id: "one", payload: ["sessionId": "s1"])
    inbox.receive(id: "two", payload: ["sessionId": "s1"])
    #expect(count == 2)
  }

  @Test func lastNavigationWinsDuringListenerGap() {
    let inbox = NotificationTapInbox()
    var received: [String] = []
    inbox.listen { _ in received.append("stale") }
    inbox.listen(nil)
    inbox.receive(id: "old", payload: ["sessionId": "s1"])
    inbox.receive(id: "new", payload: ["sessionId": "s2"])
    inbox.listen { received.append($0["sessionId"] as? String ?? "") }
    #expect(received == ["s2"])
  }
}
