import Foundation

@main @MainActor enum PhonePairChecks {
    static func main() throws {
        let proof = String(repeating: "A", count: 43)
        let fields = ["type":"xagent.watch.pair.v1", "deviceId":UUID().uuidString.lowercased(),
                      "requestId":proof, "identityKey":proof, "codeChallenge":proof]
        func data(_ changes: [String:String] = [:]) throws -> Data {
            try JSONEncoder().encode(fields.merging(changes) { _, new in new })
        }
        let gate = PhonePairGate()
        var replies = [Data]()
        var finish: (@MainActor (Bool) -> Void)?
        let valid = try data()
        for bad in [Data(), try data(["type":"unknown"]), try data(["deviceId":"bad"]), try data(["requestId":"bad"]), try data(["extra":"bad"]), Data(repeating: 32, count: 2049)] {
            gate.receive(bad, reply: { precondition($0.isEmpty) }) { _,_ in fatalError() }
        }
        gate.receive(valid, reply: { replies.append($0) }) { message, done in
            precondition(message == fields.filter { $0.key != "type" }); finish = done
        }
        gate.receive(valid, reply: { precondition($0.isEmpty) }) { _,_ in fatalError() }
        gate.invalidate()
        finish?(true)
        precondition(replies == [Data()])
        gate.receive(valid, reply: { replies.append($0) }) { _, done in done(true); done(false) }
        precondition(replies.count == 2)
        let result = try JSONDecoder().decode([String:String].self, from: replies[1])
        precondition(result == ["requestId":proof, "status":"approved"])
        gate.receive(valid, reply: { replies.append($0) }) { _, done in done(false) }
        precondition(replies.count == 3 && replies.last!.isEmpty)
        print("Phone pair checks passed")
    }
}
