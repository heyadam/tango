import Foundation
import Testing
import PaperEngine
import PaperModel
@testable import PaperEditor

/// Local models: where oMLX listens, the shorter instructions they get, and the thinking
/// they show while a slow model works.
@Suite struct LocalModelTests {
    // MARK: oMLX's address and key

    @Test func oMLXIsFoundWhereItsSettingsSay() throws {
        let moved = #"{"server": {"host": "127.0.0.1", "port": 1234}, "auth": {"api_key": "secret"}}"#
        #expect(OMLXSettings.parse(Data(moved.utf8)) == OMLXSettings(url: "http://127.0.0.1:1234/v1", key: "secret"))
        // Listening everywhere is reached on this Mac; no port is its default; an empty key is none.
        let open = #"{"server": {"host": "0.0.0.0"}, "auth": {"api_key": ""}}"#
        #expect(OMLXSettings.parse(Data(open.utf8)) == OMLXSettings(url: "http://127.0.0.1:8000/v1", key: nil))
        #expect(OMLXSettings.parse(Data(#"{"server": {"port": 1e300}}"#.utf8)) == nil)
        #expect(OMLXSettings.parse(Data("not json".utf8)) == nil)

        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        #expect(OMLXSettings.read(home: home) == nil)
        try FileManager.default.createDirectory(at: home.appending(path: ".omlx"), withIntermediateDirectories: true)
        try Data(moved.utf8).write(to: home.appending(path: ".omlx/settings.json"))
        #expect(OMLXSettings.read(home: home)?.url == "http://127.0.0.1:1234/v1")
    }

    @Test func anAddressIsThePresetOnTheSameMacWhicheverNameItUses() {
        let a = AssistantSettings.url(from: "http://localhost:11434/v1")
        #expect(AssistantSettings.sameServer(a, AssistantSettings.url(from: "http://127.0.0.1:11434/v1/")))
        #expect(!AssistantSettings.sameServer(a, AssistantSettings.url(from: "http://127.0.0.1:1234/v1")))
        #expect(!AssistantSettings.sameServer(a, AssistantSettings.url(from: "http://studio.local:11434/v1")))
        #expect(AssistantSettings.preset(for: "http://127.0.0.1:11434") == "Ollama")
        #expect(AssistantSettings.preset(for: "http://example.com:9/v1") == nil)
    }

    // MARK: Shorter instructions

    @Test func localModelsGetShorterInstructions() {
        let full = AssistantPrompt.system(registry: .standard, components: [])
        let compact = AssistantPrompt.system(registry: .standard, components: [], compact: true)
        #expect(compact.count < full.count * 3 / 4)
        #expect(full.contains("# Shaders") && full.contains("# Design tools") && full.contains("# Components"))
        #expect(!compact.contains("# Shaders") && !compact.contains("# Design tools") && !compact.contains("# Components"))
        // What every edit needs stays.
        for kept in ["# edit_document operations", "# Views and their properties", "# Patches", "# Icons, fonts and photos"] {
            #expect(compact.contains(kept))
        }
        #expect(compact.contains("# Left out"))
        #expect(!full.contains("# Left out"))
    }

    @Test func aChatWithALocalModelSendsTheShortInstructionsUnlessAskedNotTo() async {
        let defaults = UserDefaults.standard
        let before = defaults.object(forKey: AssistantSettings.localFullPromptKey)
        defer { defaults.set(before, forKey: AssistantSettings.localFullPromptKey) }

        func prompt(_ model: AssistantSession.Model) async -> String {
            let transport = FakeTransport()
            let session = AssistantSession(store: DocumentStore()) { transport }
            session.model = model
            await session.send("Make it red")
            return transport.sent("start").first?["systemPrompt"] as? String ?? ""
        }
        defaults.set(false, forKey: AssistantSettings.localFullPromptKey)
        #expect(await prompt(.init(.local, "qwen")).contains("# Left out"))
        #expect(!(await prompt(.opus)).contains("# Left out"))
        defaults.set(true, forKey: AssistantSettings.localFullPromptKey)
        #expect(!(await prompt(.init(.local, "qwen"))).contains("# Left out"))
    }

    // MARK: Thinking shown

    @Test func thoughtsInTagsAreToldFromTheAnswer() {
        var stream = ChatStream(request: 1)
        var events: [[String: Any]] = []
        // A tag cut in two by the stream, as servers with no reasoning parser send it.
        for piece in ["<thi", "nk>Red means", " warm.</th", "ink>\n\nMaking it", " red."] {
            events += stream.read(Self.words(piece))
        }
        let thought = events.filter { $0["type"] as? String == "thought" }.compactMap { $0["delta"] as? String }.joined()
        let text = events.filter { $0["type"] as? String == "text" }.compactMap { $0["delta"] as? String }.joined()
        #expect(thought == "Red means warm.")
        #expect(text == "Making it red.")
        #expect(stream.message["content"] as? String == "Making it red.")
        #expect(events.first?["type"] as? String == "thinking")

        // Words that only mention the tag later are words.
        var plain = ChatStream(request: 2)
        _ = plain.read(Self.words("Use "))
        _ = plain.read(Self.words("<think> tags"))
        #expect(plain.message["content"] as? String == "Use <think> tags")

        var tags = ThinkTags()
        #expect(tags.read("<", atStart: true).isEmpty)
        #expect(tags.read("b>bold", atStart: true).map(\.1) == ["<b>bold"])
    }

    @Test func aThoughtIsShownWhileItIsWrittenThenFolded() async {
        let transport = FakeTransport()
        let session = AssistantSession(store: DocumentStore()) { transport }
        var clock: TimeInterval = 100
        session.now = { clock }
        await session.send("Make it red")

        transport.onMessage?(["type": "thinking"])
        transport.onMessage?(["type": "thought", "delta": "\n"])
        #expect(session.entries.map(\.kind) == [.user])
        transport.onMessage?(["type": "thought", "delta": "The user wants"])
        clock += 12
        transport.onMessage?(["type": "thought", "delta": " red.\n"])
        #expect(session.entries.last?.kind == .thought)
        #expect(session.entries.last?.seconds == nil)
        #expect(session.status == "Thinking…")

        transport.onMessage?(["type": "text", "delta": "Done."])
        let thought = session.entries[1]
        #expect(thought.text == "The user wants red.")
        #expect(thought.seconds == 12)
        #expect(session.entries.map(\.kind) == [.user, .thought, .assistant])
        #expect(AssistantThought.title(seconds: 12) == "Thought for 12 s")
        #expect(AssistantThought.title(seconds: 0.2) == "Thought briefly")

        // A second thought after a tool round is its own.
        transport.onMessage?(["type": "thought", "delta": "Now check it."])
        transport.onMessage?(["type": "done"])
        #expect(session.entries.filter { $0.kind == .thought }.count == 2)
        #expect(session.entries.allSatisfy { $0.kind != .thought || $0.seconds != nil })
    }

    @Test func aLocalModelSaysItIsReadingBeforeItThinks() async {
        let transport = FakeTransport()
        let session = AssistantSession(store: DocumentStore()) { transport }
        session.model = .init(.local, "qwen")
        await session.send("Make it red")
        #expect(session.status == "Reading the request…")
    }

    // MARK: A thought is always closed

    @Test func aThoughtIsClosedWhenTheWindowCloses() async {
        let transport = FakeTransport()
        let session = AssistantSession(store: DocumentStore()) { transport }
        var clock: TimeInterval = 0
        session.now = { clock }
        await session.send("Make it red")
        transport.onMessage?(["type": "thought", "delta": "Red is warm."])
        clock = 3
        session.close()
        #expect(session.entries.last?.kind == .thought && session.entries.last?.seconds == 3)

        // Coming back much later, the next answer's thought is its own, with its own time.
        clock = 900
        let next = FakeTransport()
        let again = AssistantSession(store: DocumentStore()) { next }
        again.now = { clock }
        await again.send("Again")
        next.onMessage?(["type": "thought", "delta": "Once more."])
        clock = 902
        next.onMessage?(["type": "done"])
        #expect(again.entries.last?.seconds == 2)
    }

    @Test func thoughtsAfterStopAreNotShownAndASecondStopCloses() async {
        let transport = FakeTransport()
        let session = AssistantSession(store: DocumentStore()) { transport }
        await session.send("Make it red")
        transport.onMessage?(["type": "thought", "delta": "Red is warm."])
        session.stop()
        #expect(session.status == AssistantSession.stopping)
        transport.onMessage?(["type": "thinking"])
        transport.onMessage?(["type": "thought", "delta": " And more."])
        #expect(session.status == AssistantSession.stopping)
        #expect(session.entries.filter { $0.kind == .thought }.map(\.text) == ["Red is warm."])
        session.stop()
        #expect(transport.stopped && !session.isWorking)
    }

    @Test func aCallSentWholeEndsTheThought() async {
        let transport = FakeTransport()
        let session = AssistantSession(store: DocumentStore()) { transport }
        await session.send("Look")
        transport.onMessage?(["type": "thought", "delta": "Let me look."])
        transport.onMessage?(["type": "tool_call", "id": "1", "name": "get_document", "input": [:]])
        #expect(session.entries.first { $0.kind == .thought }?.seconds != nil)
    }

    // MARK: Tags at the edges of the stream

    @Test func heldWordsAreSaidWhenTheStreamEndsAndTheBlankLineIsDropped() {
        var stream = ChatStream(request: 1)
        for piece in ["<think>Warm.</think>", "\n\n", "\n", "Red."] { _ = stream.read(Self.words(piece)) }
        #expect(stream.message["content"] as? String == "Red.")

        var short = ChatStream(request: 2)
        #expect(short.read(Self.words("<")).isEmpty)
        let said = short.finish()
        #expect(said.first?["type"] as? String == "text" && said.first?["delta"] as? String == "<")
        #expect(short.message["content"] as? String == "<")

        var cut = ChatStream(request: 3)
        _ = cut.read(Self.words("<think>Still going</th"))
        #expect(cut.finish().compactMap { $0["delta"] as? String } == ["</th"])
        #expect(cut.message["content"] is NSNull)
    }

    // MARK: Warming up

    /// Gives a warm-up that runs until it is given up.
    final class WarmingTransport: AssistantTransport {
        var onMessage: (([String: Any]) -> Void)?
        var onClose: ((String?) -> Void)?
        var warmed: [Task<Void, Never>] = []
        func start(progress: @escaping (String) -> Void) async throws {}
        func send(_ message: [String: Any]) {}
        func stop() {}
        func warm(systemPrompt: String, agents: Bool, questions: Bool) -> Task<Void, Never>? {
            let task = Task<Void, Never> { try? await Task.sleep(for: .seconds(600)) }
            warmed.append(task)
            return task
        }
    }

    @Test func aWarmUpIsGivenUpWithItsChatAndWarmedAgainOnlyWhenTheInstructionsChange() {
        let transport = WarmingTransport()
        let store = DocumentStore()
        let session = AssistantSession(store: store, model: .init(.local, "qwen")) { transport }
        session.warmUp()
        session.warmUp()
        #expect(transport.warmed.count == 1)
        session.newChat()
        #expect(transport.warmed[0].isCancelled)
        session.warmUp()
        #expect(transport.warmed.count == 2)
        session.model = .init(.local, "gemma")
        #expect(transport.warmed[1].isCancelled)
        session.warmUp()
        session.close()
        #expect(transport.warmed.last?.isCancelled == true)
    }

    @Test func onlyAServerOnThisMacIsWarmed() {
        func warm(_ base: String) -> Task<Void, Never>? {
            let line = ChatTransport(ChatTransport.Config(name: "Local", base: URL(string: base)!, key: nil, model: "qwen", sendsEffort: false))
            line.lines = { _ in (200, AsyncThrowingStream { $0.finish() }) }
            return line.warm(systemPrompt: "p", agents: false, questions: false)
        }
        #expect(warm("http://127.0.0.1:1234/v1") != nil)
        #expect(warm("http://localhost:8000/v1") != nil)
        #expect(warm("http://studio.local:8000/v1") == nil)
        #expect(warm("http://192.168.1.20:8000/v1") == nil)
    }

    // MARK: oMLX's key goes to oMLX

    @Test func aKeyTakenFromOMLXIsSentOnlyToIt() throws {
        let suite = "LocalModelTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let keys = AIKeys(vault: MemoryVault(), defaults: defaults)
        try keys.set("omlx-key", account: AIKeys.local)

        let omlx = AssistantSettings.url(from: "http://127.0.0.1:1234/v1")
        let ollama = AssistantSettings.url(from: "http://localhost:11434/v1")
        // A key typed in goes to whichever server is set.
        #expect(AssistantSettings.localKey(for: ollama, keys: keys, defaults: defaults) == "omlx-key")
        defaults.set("", forKey: AssistantSettings.localKeyServerKey)
        #expect(AssistantSettings.localKey(for: ollama, keys: keys, defaults: defaults) == "omlx-key")
        // Taken from oMLX, it goes to oMLX only, by either name of this Mac.
        defaults.set("http://127.0.0.1:1234/v1", forKey: AssistantSettings.localKeyServerKey)
        #expect(AssistantSettings.localKey(for: omlx, keys: keys, defaults: defaults) == "omlx-key")
        #expect(AssistantSettings.localKey(for: AssistantSettings.url(from: "http://localhost:1234/v1"), keys: keys, defaults: defaults) == "omlx-key")
        #expect(AssistantSettings.localKey(for: ollama, keys: keys, defaults: defaults) == nil)
    }

    static func words(_ text: String) -> String {
        let chunk: [String: Any] = ["choices": [["delta": ["content": text]]]]
        let data = try! JSONSerialization.data(withJSONObject: chunk)
        return "data: " + String(decoding: data, as: UTF8.self)
    }
}
