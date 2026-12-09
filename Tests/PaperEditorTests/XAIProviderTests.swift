import Foundation
import Testing
@testable import PaperEditor

/// Direct-API wiring, effort clamping, Settings/Welcome readiness, and fast notice for xAI.
@MainActor @Suite struct XAIProviderTests {
    private func withDefaults(_ body: @MainActor (UserDefaults) async throws -> Void) async throws {
        let suite = "XAIProviderTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        try await body(defaults)
    }

    @Test func responsesRequestMovesSystemIntoInputWhenConfigured() throws {
        var xaiConfig = ChatTransport.Config(
            name: "xAI", base: URL(string: "https://api.x.ai/v1")!, key: "xai-test",
            model: "grok-4.7", sendsPictures: true, sendsEffort: true, sendsFast: false, dialect: .responses
        )
        xaiConfig.sendsInstructionsInInput = true
        xaiConfig.efforts = AssistantProvider.xaiEfforts(for: "grok-4.7")

        let xaiReq = ChatRequest.build(
            xaiConfig, effort: "max", fast: true, system: "Be concise.",
            messages: [["role": "user", "content": "Hello"]]
        )
        #expect(xaiReq.url?.absoluteString == "https://api.x.ai/v1/responses")
        #expect(xaiReq.value(forHTTPHeaderField: "Authorization") == "Bearer xai-test")
        let xaiBody = try #require(try JSONSerialization.jsonObject(with: xaiReq.httpBody ?? Data()) as? [String: Any])
        #expect(xaiBody["instructions"] == nil)
        #expect(xaiBody["service_tier"] == nil)
        #expect(xaiBody["store"] as? Bool == false)
        #expect(xaiBody["include"] as? [String] == ["reasoning.encrypted_content"])
        #expect((xaiBody["reasoning"] as? [String: Any])?["effort"] as? String == "xhigh")
        let input = try #require(xaiBody["input"] as? [[String: Any]])
        #expect(input.first?["role"] as? String == "system")
        #expect(input.first?["content"] as? String == "Be concise.")
        #expect(input.last?["role"] as? String == "user")

        // OpenAI (.responses with sendsInstructionsInInput == false) preserves top-level instructions.
        let openAIConfig = ChatTransport.Config(
            name: "OpenAI", base: URL(string: "https://api.openai.com/v1")!, key: "sk-test",
            model: "gpt-6.2", sendsPictures: true, sendsEffort: true, sendsFast: true, dialect: .responses
        )
        let openAIReq = ChatRequest.build(
            openAIConfig, effort: "high", fast: false, system: "System prompt.",
            messages: [["role": "user", "content": "Hi"]]
        )
        let openAIBody = try #require(try JSONSerialization.jsonObject(with: openAIReq.httpBody ?? Data()) as? [String: Any])
        #expect(openAIBody["instructions"] as? String == "System prompt.")
        #expect(openAIBody["service_tier"] as? String == "default")
        #expect((openAIBody["input"] as? [[String: Any]])?.count == 1)
    }

    @Test func xaiPerModelEffortsClampCleanlyWithoutNone() {
        let e47 = AssistantProvider.xaiEfforts(for: "grok-4.7")
        let e46 = AssistantProvider.xaiEfforts(for: "grok-4.6")
        let e45 = AssistantProvider.xaiEfforts(for: "grok-4.5")
        let e43 = AssistantProvider.xaiEfforts(for: "grok-4.3")
        #expect(e47 == ["low", "medium", "high", "xhigh"])
        #expect(e46 == ["low", "medium", "high", "xhigh"])
        #expect(e45 == ["low", "medium", "high"])
        #expect(e43 == ["low", "medium"])
        #expect(AssistantProvider.xaiEfforts(for: "grok-unknown") == nil)

        #expect(ChatRequest.reasoning("xhigh", supported: e47) == "xhigh")
        #expect(ChatRequest.reasoning("max", supported: e46) == "xhigh")
        #expect(ChatRequest.reasoning("xhigh", supported: e45) == "high")
        #expect(ChatRequest.reasoning("high", supported: e43) == "medium")
        #expect(ChatRequest.reasoning("xhigh", supported: e43) == "medium")
        #expect(ChatRequest.reasoning("minimal", supported: e43) == "low")
    }

    @Test func providerMetadataTransportAndModelNaming() async throws {
        #expect(AssistantProvider.xai.name == "xAI")
        #expect(AssistantProvider.xai.baseURL()?.absoluteString == "https://api.x.ai/v1")
        #expect(AssistantProvider.xai.dialect == .responses)
        #expect(AssistantProvider.xai.keyAccount == AIKeys.xai)
        #expect(AssistantProvider.xai.consoleURL?.absoluteString == "https://console.x.ai")
        #expect(!AssistantProvider.xai.hasAccountSignIn)
        #expect(AssistantSession.Model.xai.map(\.rawValue) == ["grok-4.7", "grok-4.6", "grok-4.5", "grok-4.3"])
        #expect(AssistantSession.Model(named: "xai:grok-4.7") == AssistantSession.Model(.xai, "grok-4.7"))
        #expect(AssistantSession.Model(named: "grok:grok-4.6") == AssistantSession.Model(.xai, "grok-4.6"))
        #expect(AssistantSession.Model(stored: "xai:grok-4.7") == AssistantSession.Model(.xai, "grok-4.7"))

        let keyTransport = try #require(AssistantProvider.chatTransport(for: .init(.xai, "grok-4.7"), key: "k") as? ChatTransport)
        #expect(keyTransport.config.dialect == .responses)
        #expect(keyTransport.config.sendsInstructionsInInput)
        #expect(!keyTransport.config.sendsFast)
        #expect(keyTransport.config.efforts == ["low", "medium", "high", "xhigh"])

        try await withDefaults { defaults in
            let keys = AIKeys(vault: MemoryVault(), defaults: defaults)
            let missing = AssistantProvider.transport(for: .init(.xai, "grok-4.7"), keys: keys, defaults: defaults)
            do {
                try await missing.start { _ in }
                Issue.record("Expected missing xAI key setup error")
            } catch let error as AssistantSetupError {
                #expect(error.message.contains("Add an xAI API key"))
            }
        }
    }

    @Test func welcomeComposerAccountCheckAndFastNoticeForXAI() async throws {
        try await withDefaults { defaults in
            let grok47 = AssistantSession.Model(.xai, "grok-4.7")
            let status = WelcomeAIStatus.resolve(
                hasKey: { $0 == AIKeys.xai },
                usesAccount: { _ in false },
                accountReady: [],
                localModels: [],
                rememberedModel: grok47,
                defaults: defaults
            )
            #expect(status.readyProviders == [.xai])
            #expect(status.preferredModel == grok47)
            #expect(status.validated(grok47, defaults: defaults) == grok47)

            let unoffered = AssistantSession.Model(.xai, "grok-removed")
            #expect(status.validated(unoffered, defaults: defaults) == grok47)

            #expect(AssistantComposer.needsKey(.xai, usesAccount: false, hasKey: false))
            #expect(!AssistantComposer.needsKey(.xai, usesAccount: false, hasKey: true))
            #expect(!AssistantSettings.usesAccount(.xai, defaults))
            let check = await AccountCheck.check(.xai)
            #expect(check == .unknown(.xai, timedOut: false))
            #expect(check.fix == nil)
            #expect(AccountCheck.signedOut(.xai).fix == nil)
            #expect(AccountCheck.missing(.xai).fix == nil)
            #expect(await AssistantSession.signInLaunch(for: .xai) == nil)

            let session = AssistantSession(store: DocumentStore(), model: grok47) { FakeTransport() }
            session.signIn()
            await Task.yield()
            #expect(session.entries.isEmpty)
            #expect(session.fastNotice == nil)
            session.fast = true
            #expect(session.fastNotice == "xAI has no fast mode here, so it answers at its usual speed.")
        }
    }
}
