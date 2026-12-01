import Foundation
import Testing
import PaperModel
@testable import PaperEngine

/// What a designer does to AI patches that the first tests did not: run them over a loop
/// (one card each in a repeated list), cable a model name in from a field, and keep the
/// conversation on screen with Remember off.
@Suite struct AIPressureTests {
    let frame = 1.0 / 60.0

    final class Box<T>: @unchecked Sendable {
        var value: T
        init(_ value: T) { self.value = value }
    }

    /// A card whose tap drives `send` of an AI patch whose `port` comes from a Loop Over
    /// Array of `items`.
    func looped(_ kind: String, port: String = "prompt", items: [Value], inputs: [String: Value] = [:], send: String = "send")
        -> (Runtime, NodeID, NodeID, Box<[AIRequest]>) {
        let card = Layer(name: "Card", kind: .view, properties: [.size: .size(Size2(width: 300, height: 300))])
        var screen = Layer(name: "Screen", kind: .screen)
        screen.children = [card]
        let touch = PatchNode(kind: PatchKind.interaction, layerID: card.id)
        let loop = PatchNode(kind: "loopOverArray", inputs: ["array": .array(items)])
        let ai = PatchNode(kind: kind, inputs: inputs)
        var graph = Graph(nodes: [touch, loop, ai])
        graph.connect(from: PortRef(node: touch.id, port: "tap"), to: PortRef(node: ai.id, port: send))
        graph.connect(from: PortRef(node: loop.id, port: "value"), to: PortRef(node: ai.id, port: port))
        let runtime = Runtime(document: Document(screen: screen, graph: graph))
        let sent = Box<[AIRequest]>([])
        runtime.aiHandler = { sent.value.append($0) }
        runtime.tick(dt: frame)
        return (runtime, loop.id, ai.id, sent)
    }

    func tap(_ runtime: Runtime) {
        runtime.send(.touchDown(Point2(x: 50, y: 50)))
        runtime.tick(dt: frame)
        runtime.send(.touchUp(Point2(x: 50, y: 50)))
        runtime.tick(dt: frame)
    }

    func outs(_ runtime: Runtime, _ node: NodeID, _ port: String) -> [Value] {
        runtime.outputValues(PortRef(node: node, port: port))
    }

    // MARK: Loops

    /// A repeated list of cards, each asking for its own answer: one request per item, and
    /// each answer lands in its own row.
    @Test func aLoopOfPromptsAsksOncePerItem() {
        let (runtime, _, ai, sent) = looped("aiText", items: [.text("Paris"), .text("Rome"), .text("Oslo")])
        #expect(sent.value.isEmpty)
        tap(runtime)
        #expect(sent.value.map(\.prompt) == ["Paris", "Rome", "Oslo"])
        #expect(Set(sent.value.map(\.id)).count == 3)
        #expect(outs(runtime, ai, "loading") == [.bool(true), .bool(true), .bool(true)])

        runtime.update(ai: sent.value[1].id, .partial("Italy"))
        runtime.update(ai: sent.value[0].id, .finished(text: "France", picture: ""))
        runtime.tick(dt: frame)
        #expect(outs(runtime, ai, "text") == [.text("France"), .text("Italy"), .text("")])
        #expect(outs(runtime, ai, "loading") == [.bool(false), .bool(true), .bool(true)])
        #expect(outs(runtime, ai, "done").map(\.pulseValue) == [true, false, false])
        // Each row keeps its own conversation.
        #expect(outs(runtime, ai, "conversation")[0].arrayValue.count == 2)
        #expect(outs(runtime, ai, "conversation")[2].arrayValue.count == 2)
    }

    /// An item that leaves the loop stops what it asked for; the others keep going.
    @Test func anItemThatLeavesTheLoopIsCancelled() {
        let (runtime, loop, ai, sent) = looped("aiText", items: [.text("a"), .text("b"), .text("c")])
        tap(runtime)
        let ids = sent.value.map(\.id)
        var document = runtime.document
        document.graph.nodes[document.graph.nodes.firstIndex { $0.id == loop }!].inputs["array"] = .array([.text("a")])
        runtime.update(document: document)
        runtime.tick(dt: frame)
        let cancelled = sent.value.filter { $0.phase == .cancel }.map(\.id)
        #expect(Set(cancelled) == Set(ids[1...]))
        #expect(outs(runtime, ai, "loading") == [.bool(true)])
        // The first is still waited on; the others are ignored.
        runtime.update(ai: ids[2], .finished(text: "late", picture: ""))
        runtime.update(ai: ids[0], .finished(text: "A", picture: ""))
        runtime.tick(dt: frame)
        #expect(outs(runtime, ai, "text") == [.text("A")])
    }

    /// A loop of voices, of pictures, of fields: every AI patch is lifted, not only text.
    @Test func everyAIPatchRunsPerItem() {
        let (images, _, _, made) = looped("aiImage", items: [.text("A fox"), .text("A hen")])
        tap(images)
        #expect(made.value.map(\.prompt) == ["A fox", "A hen"])

        let (speech, _, _, said) = looped("aiSpeech", port: "text", items: [.text("one"), .text("two")], send: "speak")
        tap(speech)
        #expect(said.value.map(\.prompt) == ["one", "two"])

        let (objects, _, _, asked) = looped("aiObject", items: [.text("x"), .text("y")], inputs: ["model": .text(AIRequest.onDevice)])
        tap(objects)
        #expect(asked.value.count == 2)

        let (translations, _, _, translated) = looped("aiTranslate", port: "text", items: [.text("hello"), .text("bye")])
        tap(translations)
        #expect(translated.value.map(\.prompt) == ["hello", "bye"])
    }

    /// A cable from an empty loop reads as the port's default, as before loops were lifted:
    /// the patch keeps its one row rather than vanishing.
    @Test func anEmptyLoopLeavesOneRow() {
        let (runtime, _, ai, sent) = looped("aiText", port: "image", items: [], inputs: ["prompt": .text("Hi")])
        #expect(outs(runtime, ai, "loading").count == 1)
        tap(runtime)
        #expect(sent.value.count == 1)
        #expect(sent.value[0].picture == "")
    }

    // MARK: Models

    @Test func modelNamesAreForgiving() {
        #expect(AIRequest.model(" claude-sonnet-5-5\n", default: "x") == "claude-sonnet-5-5")
        #expect(AIRequest.model("", default: AIRequest.claudeOpus) == AIRequest.claudeOpus)
        #expect(AIRequest.model("  \n", default: "gpt-image-2.6-flare") == "gpt-image-2.6-flare")
        #expect(AIRequest.model("Sonnet", default: "x") == AIRequest.claudeSonnet)
        #expect(AIRequest.model("claude haiku", default: "x") == AIRequest.claudeHaiku)
        #expect(AIRequest.model("Opus", default: "x") == AIRequest.claudeOpus)
        #expect(AIRequest.model("Apple", default: "x") == AIRequest.onDevice)
        #expect(AIRequest.model("on-device", default: "x") == AIRequest.onDevice)
        #expect(AIRequest.model("gpt-6.2-sol", default: "x") == "gpt-6.2-sol")
        // An id nobody shortened is sent as written.
        #expect(AIRequest.model("claude-opus-4-1", default: "x") == "claude-opus-4-1")
    }

    /// A model cabled in from a text field, with the newline a field ends in, still goes to
    /// the right provider; an empty one is the patch's default rather than an OpenAI error.
    @Test func aCabledModelIsCleanedUpBeforeItIsSent() {
        let (runtime, _, _, sent) = looped("aiText", port: "model", items: [.text(" claude-haiku-5-5\n"), .text(""), .text("sonnet")])
        var document = runtime.document
        let ai = document.graph.nodes.first { $0.kind == "aiText" }!.id
        document.graph.nodes[document.graph.nodes.firstIndex { $0.id == ai }!].inputs["prompt"] = .text("Hi")
        runtime.update(document: document)
        runtime.tick(dt: frame)
        tap(runtime)
        #expect(sent.value.map(\.model) == ["claude-haiku-5-5", AIRequest.claudeOpus, AIRequest.claudeSonnet])
        #expect(sent.value.allSatisfy { $0.provider == .anthropic })
    }

    // MARK: Remember

    /// With Remember off, Conversation goes on showing the exchange once it is answered
    /// (a chat list cabled to it must not empty the moment the answer ends), and the next
    /// Send still starts over.
    @Test func rememberOffKeepsTheExchangeOnScreen() {
        let (runtime, _, ai, sent) = looped("aiText", port: "prompt", items: [.text("Hi")], inputs: ["remember": .bool(false)])
        tap(runtime)
        runtime.update(ai: sent.value[0].id, .partial("Hel"))
        runtime.tick(dt: frame)
        #expect(outs(runtime, ai, "conversation")[0].arrayValue.count == 2)
        runtime.update(ai: sent.value[0].id, .finished(text: "Hello", picture: ""))
        runtime.tick(dt: frame)
        #expect(outs(runtime, ai, "conversation")[0].arrayValue.count == 2)
        tap(runtime)
        #expect(sent.value[1].conversation.isEmpty)
        #expect(outs(runtime, ai, "conversation")[0].arrayValue.count == 2)
    }
    // MARK: What Codex's review found

    /// Two repeated buttons send, three prompts: a tap on the first card asks for the first
    /// prompt only, not the third as well (a loop of taps is not repeated to fill a longer
    /// loop). One tap still reaches every row, as `aLoopOfPromptsAsksOncePerItem` holds.
    @Test func aRepeatedButtonsTapIsItsOwnRowOnly() {
        let card = Layer(name: "Card", kind: .view, properties: [.size: .size(Size2(width: 100, height: 100))])
        var screen = Layer(name: "Screen", kind: .screen, properties: [.layout: .text("Stack")])
        screen.children = [card]
        let count = PatchNode(kind: "loop", inputs: ["count": .number(2)])
        let view = PatchNode.view(of: card.id)
        let touch = PatchNode(kind: PatchKind.interaction, layerID: card.id)
        let prompts = PatchNode(kind: "loopOverArray", inputs: ["array": .array([.text("a"), .text("b"), .text("c")])])
        let ai = PatchNode(kind: "aiText")
        var graph = Graph(nodes: [count, view, touch, prompts, ai])
        graph.connect(from: PortRef(node: count.id, port: "index"), to: PortRef(node: view.id, port: "cornerRadius"))
        graph.connect(from: PortRef(node: touch.id, port: "tap"), to: PortRef(node: ai.id, port: "send"))
        graph.connect(from: PortRef(node: prompts.id, port: "value"), to: PortRef(node: ai.id, port: "prompt"))
        let runtime = Runtime(document: Document(screen: screen, graph: graph))
        var sent: [AIRequest] = []
        runtime.aiHandler = { sent.append($0) }
        runtime.advance(seconds: 0.1)
        #expect(runtime.resolved.children.count == 2)
        tap(runtime)
        #expect(sent.map(\.prompt) == ["a"])
    }

    /// Transcribe hears a recording to the end with the model it started with: a Model that
    /// changes while Record is held must not send what was heard on the device to the cloud.
    @Test func aRecordingStopsWithTheModelItStartedWith() {
        let (runtime, _, ai, sent) = looped("aiTranscribe", port: "model", items: [.text(AIRequest.onDevice)], send: "record")
        var document = runtime.document
        let node = document.graph.nodes.first { $0.kind == "aiTranscribe" }!.id
        document.graph.disconnect(input: PortRef(node: node, port: "record"))
        document.graph.nodes[document.graph.nodes.firstIndex { $0.id == node }!].inputs["record"] = .bool(true)
        runtime.update(document: document)
        runtime.tick(dt: frame)
        #expect(sent.value.last?.phase == .startRecording && sent.value.last?.model == AIRequest.onDevice)
        // Mid-recording, the model becomes a cloud one; then Record is let go.
        let loop = document.graph.nodes.first { $0.kind == "loopOverArray" }!.id
        document.graph.nodes[document.graph.nodes.firstIndex { $0.id == loop }!].inputs["array"] = .array([.text("gpt-transcribe")])
        document.graph.nodes[document.graph.nodes.firstIndex { $0.id == node }!].inputs["record"] = .bool(false)
        runtime.update(document: document)
        runtime.tick(dt: frame)
        let stop = sent.value.last
        #expect(stop?.phase == .stopRecording && stop?.model == AIRequest.onDevice && stop?.provider == .apple)
    }

    /// Rows that come or go are a change readers see on the next frame, as a value is.
    @Test func aLoopThatChangesSizeAsksForAFrame() {
        let (runtime, loop, ai, _) = looped("aiText", items: [.text("a")])
        runtime.tick(dt: frame)
        #expect(!runtime.needsAnotherFrame)
        var document = runtime.document
        document.graph.nodes[document.graph.nodes.firstIndex { $0.id == loop }!].inputs["array"] = .array([.text("a"), .text("b")])
        runtime.update(document: document)
        runtime.tick(dt: frame)
        #expect(outs(runtime, ai, "loading").count == 2)
        #expect(runtime.needsAnotherFrame)
    }
    // MARK: What the Opus review found

    /// A loop of three hundred and one ordinary button: sixteen go to the cloud, the rest
    /// fail with a reason, so one tap cannot spend the person's credit three hundred times.
    @Test func onePressSendsAtMostSixteenToTheCloud() {
        let items = (0..<300).map { Value.text("item \($0)") }
        let (runtime, _, ai, sent) = looped("aiText", items: items)
        tap(runtime)
        #expect(sent.value.count == AIRequest.mostSentAtOnce)
        let errors = outs(runtime, ai, "error").map(\.textValue)
        #expect(errors.prefix(AIRequest.mostSentAtOnce).allSatisfy { $0.isEmpty })
        #expect(errors.dropFirst(AIRequest.mostSentAtOnce).allSatisfy { $0 == AIRequest.tooManyAtOnce })
        #expect(outs(runtime, ai, "loading").filter { $0 == .bool(true) }.count == AIRequest.mostSentAtOnce)

        // Recordings count when they start: each one let go is sent to OpenAI to be heard,
        // so those past the limit never record, and nothing is stopped for them.
        let (listening, _, transcribe, recorded) = looped("aiTranscribe", port: "model", items: Array(repeating: .text("gpt-transcribe"), count: 40), send: "record")
        var document = listening.document
        document.graph.disconnect(input: PortRef(node: transcribe, port: "record"))
        document.graph.nodes[document.graph.nodes.firstIndex { $0.id == transcribe }!].inputs["record"] = .bool(true)
        listening.update(document: document)
        listening.tick(dt: frame)
        #expect(recorded.value.filter { $0.phase == .startRecording }.count == AIRequest.mostSentAtOnce)
        #expect(outs(listening, transcribe, "error").filter { $0.textValue == AIRequest.tooManyAtOnce }.count == 40 - AIRequest.mostSentAtOnce)
        document.graph.nodes[document.graph.nodes.firstIndex { $0.id == transcribe }!].inputs["record"] = .bool(false)
        listening.update(document: document)
        listening.tick(dt: frame)
        #expect(recorded.value.filter { $0.phase == .stopRecording }.count == AIRequest.mostSentAtOnce)

        // Apple's models cost nothing and are not counted.
        let (device, _, _, asked) = looped("aiText", items: Array(items.prefix(40)), inputs: ["model": .text(AIRequest.onDevice)])
        tap(device)
        #expect(asked.value.count == 40)
    }

    /// Rows go by place, as for every patch: taking the first item away cancels the last
    /// row's request, and the rest shift up.
    @Test func takingTheFirstItemAwayShiftsTheRows() {
        let (runtime, loop, ai, sent) = looped("aiText", items: [.text("a"), .text("b"), .text("c")])
        tap(runtime)
        let ids = sent.value.map(\.id)
        var document = runtime.document
        document.graph.nodes[document.graph.nodes.firstIndex { $0.id == loop }!].inputs["array"] = .array([.text("b"), .text("c")])
        runtime.update(document: document)
        runtime.tick(dt: frame)
        #expect(sent.value.filter { $0.phase == .cancel }.map(\.id) == [ids[2]])
        #expect(outs(runtime, ai, "loading").count == 2)
    }

    /// A list emptied stops what its one row was asking; an input empty from the start does
    /// not stop anything, and the patch still sends.
    @Test func aListEmptiedStopsItsLastRequest() {
        let (runtime, loop, ai, sent) = looped("aiText", items: [.text("a")])
        tap(runtime)
        let id = sent.value[0].id
        var document = runtime.document
        document.graph.nodes[document.graph.nodes.firstIndex { $0.id == loop }!].inputs["array"] = .array([])
        runtime.update(document: document)
        runtime.tick(dt: frame)
        #expect(sent.value.last?.phase == .cancel && sent.value.last?.id == id)
        #expect(outs(runtime, ai, "loading") == [.bool(false)])
        runtime.update(ai: id, .finished(text: "late", picture: ""))
        runtime.tick(dt: frame)
        #expect(outs(runtime, ai, "text") == [.text("")])
        // Staying empty stops nothing more.
        for _ in 0..<3 { runtime.tick(dt: frame) }
        #expect(sent.value.filter { $0.phase == .cancel }.count == 1)
    }

    /// Restarting, or deleting the patch, stops every row's request, not only the first.
    @Test func restartingAndDeletingStopEveryRow() {
        let (runtime, _, ai, sent) = looped("aiText", items: [.text("a"), .text("b"), .text("c")])
        tap(runtime)
        let ids = Set(sent.value.map(\.id))
        runtime.restart()
        #expect(Set(sent.value.filter { $0.phase == .cancel }.map(\.id)) == ids)

        let (again, _, node, more) = looped("aiText", items: [.text("a"), .text("b")])
        tap(again)
        let sentIDs = Set(more.value.map(\.id))
        var document = again.document
        document.graph.remove(node)
        again.update(document: document)
        #expect(Set(more.value.filter { $0.phase == .cancel }.map(\.id)) == sentIDs)
    }
}
