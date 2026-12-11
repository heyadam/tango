import Foundation
import PaperEngine
import PaperModel
import Testing
@testable import PaperEditor

@MainActor
@Suite struct OpenAIEffortTests {
    private func withDefaults(_ name: String = #function, _ body: (UserDefaults) throws -> Void) throws {
        let suite = "OpenAIEffortTests.\(name).\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        try body(defaults)
    }

    @Test func openAIShippedModelsAdvertiseXHighAndMaxEffort() throws {
        try withDefaults { defaults in
            let keys = AIKeys(vault: MemoryVault(), defaults: defaults)
            try keys.set("sk-test", account: AssistantProvider.openAI.keyAccount)
            for id in AIRequest.openAITextModels {
                let model = AssistantSession.Model(.openAI, id)
                let appTransport = try #require(AssistantProvider.transport(for: model, keys: keys, defaults: defaults) as? ChatTransport)
                let cliTransport = try #require(AssistantProvider.chatTransport(for: model, key: "sk-test") as? ChatTransport)
                for transport in [appTransport, cliTransport] {
                    #expect(transport.config.efforts == ["low", "medium", "high", "xhigh", "max"])
                    for level in ["xhigh", "max"] {
                        let request = ChatRequest.build(transport.config, effort: level, system: "s", messages: [])
                        let body = try #require(try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any])
                        #expect((body["reasoning"] as? [String: Any])?["effort"] as? String == level)
                    }
                }
            }
            let unlisted = try #require(AssistantProvider.chatTransport(for: AssistantSession.Model(.openAI, "o4-mini"), key: "sk-test") as? ChatTransport)
            #expect(unlisted.config.efforts == nil)
            #expect(ChatRequest.reasoning("xhigh") == "high")
            #expect(ChatRequest.reasoning("max") == "high")
        }
    }
}
