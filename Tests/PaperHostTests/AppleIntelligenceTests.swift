import Foundation
import FoundationModels
import Testing
import Translation
import PaperEngine
import PaperGallery
import PaperFixtures
import PaperModel
@testable import PaperHost

/// Apple's models on the device: what is built for them, what fails at once and why, and,
/// where this Mac has the models, a real answer through the same host the iPhone player uses.
@Suite struct AppleIntelligenceTests {
    @Test func everyKindOfFieldMakesASchema() throws {
        let fields = AIField.parse("""
        title: text - a name
        rating: number
        minutes: whole
        vegan: yes/no
        tags: list
        steps: list of 3 text
        scores: 2 numbers
        mood: happy | sad
        moods: list of happy | sad
        """)
        #expect(fields.map(\.kind) == [
            .text, .number, .whole, .bool, .list(.text, count: nil), .list(.text, count: 3), .list(.number, count: 2),
            .choice(["happy", "sad"]), .list(.choice(["happy", "sad"]), count: nil),
        ])
        _ = try AppleIntelligence.schema(for: fields)
        // Names that a schema inside might also have do not collide.
        _ = try AppleIntelligence.schema(for: AIField.parse("Object: a | b\nx: list of c | d\nxItem: e | f"))
    }

    @Test func aConversationBecomesATranscript() {
        let transcript = AppleIntelligence.transcript(instructions: "Be brief.", history: [
            AITurn(.user, "Hi"), AITurn(.assistant, "Hello."), AITurn(.user, "", picture: "photo"),
        ])
        #expect(transcript.count == 4)
        guard case .instructions = transcript[0], case .prompt = transcript[1], case .response = transcript[2], case .prompt = transcript[3] else {
            Issue.record("Entries are out of order: \(transcript)")
            return
        }
        #expect(AppleIntelligence.transcript(instructions: "", history: []).isEmpty)
    }

    @Test func whatCannotRunFailsAtOnce() {
        let apple = AppleIntelligence()
        var updates: [(UUID, AIUpdate)] = []
        apple.deliver = { updates.append(($0, $1)) }
        let image = AIRequest(task: .image, model: AIRequest.onDevice, prompt: "A cat")
        apple.handle(image)
        let object = AIRequest(task: .object, model: AIRequest.onDevice, prompt: "A cat", fields: "\n\n")
        apple.handle(object)
        let translation = AIRequest(task: .translation, model: AIRequest.onDevice, prompt: "Hi")
        apple.handle(translation)
        #expect(updates.count == 3)
        #expect(updates.allSatisfy { if case .failed = $0.1 { true } else { false } })
        #expect(!apple.isBusy)
    }

    @Test func thePlayerRunsOnlyApplesModels() async throws {
        let (cloud, text) = try await run("aiText", ["prompt": .text("Hi"), "model": .text("claude-haiku-5-5")])
        #expect(cloud.runtime.outputValue(PortRef(node: text, port: "error")) == .text(PrototypeHost.noAI))
        #expect(PrototypeHost.noAI.contains(AIRequest.onDevice))
        let (cloudTranscribe, transcribe) = try await run("aiTranscribe", ["model": .text("whisper-1")], from: "down", to: "record")
        #expect(cloudTranscribe.runtime.outputValue(PortRef(node: transcribe, port: "error")) == .text(PrototypeHost.noAI))
        #expect(!cloudTranscribe.apple.isBusy)
    }

    @Test func thePlayerRecordsAndTranscribesOnDevice() async throws {
        let (host, transcribe) = transcriptionHost()
        var capture: URL?
        host.recorder = AudioRecorder(permission: { $0(true) }, capture: { file in
            capture = file
            FileManager.default.createFile(atPath: file.path, contents: Data())
            return { 1 }
        })
        host.apple.wordsInRecording = { file in
            #expect(file == capture)
            #expect(FileManager.default.fileExists(atPath: file.path))
            return "From this device"
        }

        host.send(.touchDown(Point2(x: 50, y: 50)))
        host.tick(of: 1 / 60)
        #expect(host.runtime.outputValue(PortRef(node: transcribe, port: "recording")) == .bool(true))
        host.send(.touchUp(Point2(x: 50, y: 50)))
        host.tick(of: 1 / 60)
        let file = try #require(capture)
        for _ in 0..<100 where host.apple.isBusy { await Task.yield() }
        host.tick(of: 1 / 60)
        #expect(host.runtime.outputValue(PortRef(node: transcribe, port: "text")) == .text("From this device"))
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    enum EndListening: CaseIterable { case hide, restart, updateRestart, stop }

    @Test(arguments: EndListening.allCases)
    func thePlayerDiscardsAnUnfinishedHold(_ end: EndListening) throws {
        let (host, transcribe) = transcriptionHost()
        var capture: URL?
        host.recorder = AudioRecorder(permission: { $0(true) }, capture: { file in
            capture = file
            FileManager.default.createFile(atPath: file.path, contents: Data())
            return { 1 }
        })
        host.apple.wordsInRecording = { _ in
            Issue.record("An unfinished recording reached transcription")
            return ""
        }
        host.send(.touchDown(Point2(x: 50, y: 50)))
        host.tick(of: 1 / 60)
        #expect(host.runtime.outputValue(PortRef(node: transcribe, port: "recording")) == .bool(true))
        let file = try #require(capture)
        switch end {
        case .hide:
            host.isOnScreen = false
            host.tick(of: 1 / 60)
            #expect(host.runtime.outputValue(PortRef(node: transcribe, port: "recording")) == .bool(false))
        case .restart: host.restart()
        case .updateRestart: host.update(document: host.runtime.document, restartToken: 1)
        case .stop: host.stop()
        }
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(host.recorder.recordingIDs.isEmpty)
        #expect(!host.apple.isBusy)
    }

    private func transcriptionHost() -> (PrototypeHost, NodeID) {
        let card = Layer(name: "Card", kind: .view, properties: [.size: .size(Size2(width: 300, height: 300))])
        var screen = Layer(name: "Screen", kind: .screen)
        screen.children = [card]
        let touch = PatchNode(kind: PatchKind.interaction, layerID: card.id)
        let transcribe = PatchNode(kind: "aiTranscribe", inputs: ["model": .text(AIRequest.onDevice)])
        var graph = Graph(nodes: [touch, transcribe])
        graph.connect(from: PortRef(node: touch.id, port: "down"), to: PortRef(node: transcribe.id, port: "record"))
        let document = Document(screen: screen, graph: graph)
        return (PrototypeHost(package: DocumentPackage(document: document)), transcribe.id)
    }

    /// A prototype taken off screen falls silent, and one that is shown again speaks:
    /// a kept live prototype is never heard over another.
    @Test func aPrototypeOffScreenIsSilent() {
        let host = PrototypeHost(package: DocumentPackage(document: Document(screen: Layer(name: "Screen", kind: .screen))))
        host.playsVideo = true
        var updates: [AIUpdate] = []
        host.apple.deliver = { _, update in updates.append(update) }
        host.isOnScreen = false
        #expect(!host.playsVideo && host.apple.hidden)
        // Speech asked for while hidden ends at once, and nothing speaks.
        host.apple.handle(AIRequest(task: .speech, model: AIRequest.onDevice, prompt: "Hello"))
        #expect(updates == [.finished(text: "", picture: ""), .playing(false)])
        #expect(!host.apple.isBusy)
        host.isOnScreen = true
        #expect(host.playsVideo && !host.apple.hidden)
    }

    #if os(iOS)
    @Test func liveHostOnIOSStartsHiddenAndDefersFirstFrameUntilStarted() {
        let host = PrototypeHost(package: DocumentPackage(document: Document(screen: Layer(name: "Screen", kind: .screen))))
        #expect(!host.isOnScreen)
        #expect(host.apple.hidden)
        host.isOnScreen = true
        #expect(!host.apple.hidden)
        host.start()
        host.step(dt: 1 / 60)
        host.stop()
        #expect(host.isStopped)
    }
    #endif

    // MARK: On this Mac's own models

    /// The real model is slow (seconds a test) and answers differently each time, so these
    /// run only when asked: `TANGO_LIVE_AI=1 swift test --filter AppleIntelligenceTests`.
    nonisolated static var liveAI: Bool { ProcessInfo.processInfo.environment["TANGO_LIVE_AI"] != nil }
    nonisolated static var modelIsHere: Bool { liveAI && AppleIntelligence.unavailable == nil }

    /// Runs `kind` with `inputs` in a host, sends, and waits for Done or Failed.
    func run(_ kind: String, _ inputs: [String: Value], from: String = "tap", to: String = "send") async throws -> (PrototypeHost, NodeID) {
        let card = Layer(name: "Card", kind: .view, properties: [
            .position: .point(Point2(x: 0, y: 0)), .size: .size(Size2(width: 300, height: 300)),
        ])
        var screen = Layer(name: "Screen", kind: .screen)
        screen.children = [card]
        let touch = PatchNode(kind: PatchKind.interaction, layerID: card.id)
        let ai = PatchNode(kind: kind, inputs: inputs)
        var graph = Graph(nodes: [touch, ai])
        graph.connect(from: PortRef(node: touch.id, port: from), to: PortRef(node: ai.id, port: to))
        let host = PrototypeHost(package: DocumentPackage(document: Document(screen: screen, graph: graph)))
        host.send(.touchDown(Point2(x: 50, y: 50)))
        host.step(dt: 1 / 60)
        if from == "tap" {
            host.send(.touchUp(Point2(x: 50, y: 50)))
            host.step(dt: 1 / 60)
        }
        host.step(dt: 1 / 60)
        let deadline = Date().addingTimeInterval(60)
        while Date() < deadline {
            host.step(dt: 1 / 60)
            if host.runtime.outputValue(PortRef(node: ai.id, port: "loading")) == .bool(false) { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        return (host, ai.id)
    }

    @Test(.enabled(if: modelIsHere, "TANGO_LIVE_AI is not set, or Apple Intelligence is not on in this Mac"))
    func theOnDeviceModelMakesAnObjectWithTheFieldsAskedFor() async throws {
        let (host, ai) = try await run("aiObject", [
            "prompt": .text("A quick breakfast."),
            "fields": .text("title: text\nminutes: whole\nmood: sweet | savory"),
        ])
        let object = host.runtime.outputValue(PortRef(node: ai, port: "object")) ?? .text("")
        let error = host.runtime.outputValue(PortRef(node: ai, port: "error"))?.textValue ?? ""
        #expect(error.isEmpty, "\(error)")
        let title = object.value(atPath: "title")?.textValue ?? ""
        #expect(!title.isEmpty, "\(object)")
        #expect(object.value(atPath: "minutes")?.numberValue != nil)
        #expect(["sweet", "savory"].contains(object.value(atPath: "mood")?.textValue ?? ""))
    }

    @Test(.enabled(if: modelIsHere, "TANGO_LIVE_AI is not set, or Apple Intelligence is not on in this Mac"))
    func theOnDeviceModelAnswersInText() async throws {
        let (host, ai) = try await run("aiText", ["prompt": .text("Say the word yes."), "model": .text(AIRequest.onDevice)])
        let error = host.runtime.outputValue(PortRef(node: ai, port: "error"))?.textValue ?? ""
        #expect(error.isEmpty, "\(error)")
        let answer = host.runtime.outputValue(PortRef(node: ai, port: "text"))?.textValue ?? ""
        #expect(!answer.isEmpty)
    }

    @Test(.enabled(if: modelIsHere, "TANGO_LIVE_AI is not set, or Apple Intelligence is not on in this Mac"))
    func theRecipeShowcaseStreamsFromTheOnDeviceModel() async throws {
        let example = SampleDocuments.recipe()
        let host = PrototypeHost(package: DocumentPackage(document: example.document))
        let chip = Point2(x: ExampleStyle.margin + 40, y: SampleDocuments.Recipe.chipsY + 17)
        host.send(.touchDown(chip))
        host.step(dt: 1 / 60)
        host.send(.touchUp(chip))
        host.step(dt: 1 / 60)
        host.step(dt: 1 / 60)
        let deadline = Date().addingTimeInterval(60)
        while Date() < deadline {
            host.step(dt: 1 / 60)
            if host.runtime.outputValue(PortRef(node: example.generate, port: "loading")) == .bool(false) { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let error = host.runtime.outputValue(PortRef(node: example.generate, port: "error"))?.textValue ?? ""
        #expect(error.isEmpty, "\(error)")
        let title = host.runtime.resolved.find(example.recipeTitle)?.value(.text).textValue ?? ""
        #expect(!title.isEmpty)
        #expect(host.runtime.resolved.find(example.recipeContent) != nil)
    }

    @Test(.enabled(if: liveAI, "TANGO_LIVE_AI is not set"))
    func translationRunsOnTheDeviceWhereTheLanguagesAre() async throws {
        let status = await LanguageAvailability().status(from: .init(identifier: "en"), to: .init(identifier: "es"))
        guard status == .installed else { return }
        let (host, ai) = try await run("aiTranslate", ["text": .text("Good morning, friend."), "to": .text("Spanish")])
        let translated = host.runtime.outputValue(PortRef(node: ai, port: "text"))?.textValue ?? ""
        #expect(translated.lowercased().contains("buen"), "\(translated)")
    }

    /// A long chat is cut from its oldest end, a whole exchange at a time, so it always
    /// starts with a question.
    @Test func theOldestExchangeGoesFirst() {
        let chat = [AITurn(.user, "1"), AITurn(.assistant, "a"), AITurn(.user, "2"), AITurn(.user, "3"), AITurn(.assistant, "c")]
        #expect(AppleIntelligence.withoutOldestExchange(chat) == Array(chat[2...]))
        #expect(AppleIntelligence.withoutOldestExchange(Array(chat[2...])) == Array(chat[3...]))
        #expect(AppleIntelligence.withoutOldestExchange([AITurn(.assistant, "x"), AITurn(.user, "y")]) == [AITurn(.user, "y")])
        #expect(AppleIntelligence.withoutOldestExchange([]).isEmpty)
        // Where a cut may fall, and the newer half when an answer outgrew the context.
        #expect(AppleIntelligence.exchangeStarts(chat) == [2, 3])
        #expect(AppleIntelligence.laterHalf(chat) == Array(chat[2...]))
        #expect(AppleIntelligence.laterHalf([AITurn(.user, "1"), AITurn(.assistant, "a")]).isEmpty)
    }

    /// A chat far past the on-device model's context is cut to fit rather than failing;
    /// one that fits is sent whole.
    @Test(.enabled(if: modelIsHere, "TANGO_LIVE_AI is not set, or Apple Intelligence is not on in this Mac"))
    func aChatTooLongForTheDeviceIsCutToFit() async {
        let long = String(repeating: "The quick brown fox jumps over the lazy dog. ", count: 60)
        var chat: [AITurn] = []
        for index in 0..<40 { chat += [AITurn(.user, "\(index): \(long)"), AITurn(.assistant, long)] }
        let fitted = await AppleIntelligence.fitting(chat, instructions: "Be brief.", prompt: "And now?")
        #expect(!fitted.isEmpty && fitted.count < chat.count)
        #expect(fitted.first?.role == .user)
        #expect(Array(chat.suffix(fitted.count)) == fitted)
        // Searched, not walked: one exchange more than was kept does not fit.
        let longer = Array(chat.suffix(fitted.count + 2))
        #expect(await AppleIntelligence.fitting(longer, instructions: "Be brief.", prompt: "And now?") == fitted)
        let short = [AITurn(.user, "Hi"), AITurn(.assistant, "Hello")]
        #expect(await AppleIntelligence.fitting(short, instructions: "", prompt: "Bye") == short)
    }

    @Test(.enabled(if: modelIsHere, "TANGO_LIVE_AI is not set, or Apple Intelligence is not on in this Mac"))
    func aLongOnDeviceChatStillAnswers() async throws {
        let long = String(repeating: "The quick brown fox jumps over the lazy dog. ", count: 60)
        let apple = AppleIntelligence()
        var updates: [AIUpdate] = []
        apple.deliver = { _, update in updates.append(update) }
        var chat: [AITurn] = []
        for _ in 0..<20 { chat += [AITurn(.user, long), AITurn(.assistant, long)] }
        apple.handle(AIRequest(task: .text, model: AIRequest.onDevice, prompt: "Say yes.", conversation: chat))
        let deadline = Date().addingTimeInterval(60)
        while Date() < deadline, apple.isBusy { try await Task.sleep(for: .milliseconds(50)) }
        guard case let .finished(text, _)? = updates.last else {
            Issue.record("\(updates.last.map { "\($0)" } ?? "nothing")")
            return
        }
        #expect(!text.isEmpty)
    }
}
