import Foundation
import Testing
@testable import PaperEditor

@MainActor
struct JSONRPCPeerTests {
    @Test func aRequestWaitsForTheAnswerWithItsID() async throws {
        let peer = JSONRPCPeer(includesVersion: false)
        var written: [[String: Any]] = []
        peer.write = { written.append($0) }
        let answer = Task { () -> String? in
            let result = try await peer.request("thread/start", ["model": "m"])
            return (result["thread"] as? [String: Any])?["id"] as? String
        }
        while written.isEmpty { await Task.yield() }
        #expect(written[0]["method"] as? String == "thread/start" && written[0]["jsonrpc"] == nil)
        let id = try #require(written[0]["id"] as? Int)
        peer.receive(["id": id, "result": ["thread": ["id": "t1"]]])
        #expect(try await answer.value == "t1")
    }

    @Test func anErrorAndAClosedLineAreThrown() async throws {
        let peer = JSONRPCPeer(includesVersion: true)
        var written: [[String: Any]] = []
        peer.write = { written.append($0) }
        let refused = Task { _ = try await peer.request("session/new") }
        while written.isEmpty { await Task.yield() }
        #expect(written[0]["jsonrpc"] as? String == "2.0")
        peer.receive(["jsonrpc": "2.0", "id": written[0]["id"] ?? 0, "error": ["code": -32000, "message": "Authentication required"]])
        await #expect(throws: JSONRPCError(code: -32000, message: "Authentication required")) { try await refused.value }

        let waiting = Task { _ = try await peer.request("session/prompt") }
        while written.count < 2 { await Task.yield() }
        peer.close("It stopped.")
        await #expect(throws: JSONRPCError(code: 0, message: "It stopped.")) { try await waiting.value }
        await #expect(throws: JSONRPCError.self) { _ = try await peer.request("later") }
    }

    @Test func theirRequestsAndNotificationsAreToldApart() {
        let peer = JSONRPCPeer(includesVersion: false)
        var written: [[String: Any]] = [], notes: [String] = [], asked: [String] = []
        peer.write = { written.append($0) }
        peer.onNotification = { method, _ in notes.append(method) }
        peer.receive(["method": "turn/started", "params": [:] as [String: Any]])
        // No one to answer a request: it is refused, not left waiting.
        peer.receive(["id": 7, "method": "item/tool/call", "params": [:] as [String: Any]])
        #expect(notes == ["turn/started"] && (written.last?["error"] as? [String: Any]) != nil)
        peer.onRequest = { id, method, _ in
            asked.append(method)
            peer.respond(to: id, result: ["success": true])
        }
        peer.receive(["id": "abc", "method": "item/tool/call", "params": [:] as [String: Any]])
        #expect(asked == ["item/tool/call"] && written.last?["id"] as? String == "abc")
        #expect((written.last?["result"] as? [String: Any])?["success"] as? Bool == true)
    }

    @Test func aProgramIsLookedForWhereItsInstallersPutIt() {
        let home = URL(fileURLWithPath: "/Users/me")
        let candidates = ProcessTransport.programCandidates("codex", home: home) { folder in
            folder.path.hasSuffix(".nvm/versions/node") ? ["v20.9.0", "v22.1.0", "notes"] : []
        }
        #expect(candidates.prefix(3) == ["/Users/me/.local/bin/codex", "/opt/homebrew/bin/codex", "/usr/local/bin/codex"])
        let nvm = candidates.filter { $0.contains(".nvm") }
        #expect(nvm == ["/Users/me/.nvm/versions/node/v22.1.0/bin/codex", "/Users/me/.nvm/versions/node/v20.9.0/bin/codex"])
        #expect(ProcessTransport.pathCandidates("/a:relative:/b", program: "agy") == ["/a/agy", "/b/agy"])
        let environment = ProcessTransport.programEnvironment(URL(fileURLWithPath: "/x/bin/codex"), node: URL(fileURLWithPath: "/n/bin/node"))
        #expect(environment["PATH"]?.hasPrefix("/x/bin:/n/bin:") == true)
    }
}
