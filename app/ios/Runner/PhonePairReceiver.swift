import Foundation

@MainActor final class PhonePairGate {
    typealias Authorize = ([String:String], @escaping @MainActor (Bool) -> Void) -> Void
    private var pending: (id: UUID, reply: (Data) -> Void)?

    func invalidate() {
        let old = pending
        pending = nil
        old?.reply(Data())
    }

    func receive(_ data: Data, reply: @escaping (Data) -> Void, authorize: Authorize) {
        guard pending == nil, data.count <= 2048,
              var fields = try? JSONDecoder().decode([String:String].self, from: data),
              fields.removeValue(forKey: "type") == "xagent.watch.pair.v1", fields.count == 4,
              let device = fields["deviceId"], UUID(uuidString: device)?.uuidString.lowercased() == device,
              let request = fields["requestId"],
              ["requestId", "identityKey", "codeChallenge"].allSatisfy({ key in
                  guard let value = fields[key], value.utf8.count == 43 else { return false }
                  return value.utf8.allSatisfy { (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95 }
              }) else { reply(Data()); return }
        let id = UUID()
        pending = (id, reply)
        let deadline = DispatchTime.now() + .seconds(6)
        DispatchQueue.main.asyncAfter(deadline: deadline) { [weak self] in
            if self?.pending?.id == id { self?.invalidate() }
        }
        authorize(fields) { [weak self] approved in
            guard let self, let current = self.pending, current.id == id else { return }
            self.pending = nil
            guard approved, DispatchTime.now() < deadline,
                  let ack = try? JSONEncoder().encode(["requestId":request, "status":"approved"]) else {
                current.reply(Data()); return
            }
            current.reply(ack)
        }
    }
}

#if os(iOS)
import WatchConnectivity

@MainActor final class PhonePairReceiver: NSObject, WCSessionDelegate {
    private let gate = PhonePairGate()
    private let authorize: PhonePairGate.Authorize

    init(authorize: @escaping PhonePairGate.Authorize) {
        self.authorize = authorize
        super.init()
        guard WCSession.isSupported(), WCSession.default.delegate == nil else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {}
    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {
        Task { @MainActor in self.gate.invalidate() }
    }
    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        Task { @MainActor in
            self.gate.invalidate()
            if WCSession.default.delegate === self { WCSession.default.activate() }
        }
    }

    private var ready: Bool {
        let session = WCSession.default
        return session.delegate === self && session.activationState == .activated && session.isPaired && session.isWatchAppInstalled
    }

    // WCSession hands off its unannotated callback once; only the main actor invokes it.
    private struct Reply: @unchecked Sendable { let call: (Data) -> Void }
    nonisolated func session(_ session: WCSession, didReceiveMessageData data: Data, replyHandler: @escaping (Data) -> Void) {
        let reply = Reply(call: replyHandler)
        Task { @MainActor in
            guard self.ready else { reply.call(Data()); return }
            self.gate.receive(data, reply: { reply.call(self.ready ? $0 : Data()) }, authorize: self.authorize)
        }
    }
}
#endif
