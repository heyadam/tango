import Foundation
import Testing
import PaperEngine
import PaperModel

/// Replay the standalone voice study with synthetic meter readings and local AI replies.
@Suite struct ResonanceTests {
    private func load() throws -> DocumentPackage {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        return try DocumentPackage(contentsOf: root.appendingPathComponent("Examples/Resonance.tango"))
    }

    @Test func voiceMovesTheRingsBeforeTheModelSelectsASound() throws {
        let package = try load()
        let doc = package.document
        for link in doc.graph.connections {
            #expect(PatchRegistry.standard.canConnect(from: link.from, to: link.to, in: doc.graph))
        }
        let field = try #require(doc.screen.children.first { $0.name == "Resonator" })
        let response = try #require(doc.screen.children.first { $0.name == "Response" })
        let runtime = Runtime(document: doc)
        var requests: [AIRequest] = []
        runtime.aiHandler = { requests.append($0) }
        func uniform(_ name: String) -> Double? { runtime.resolved.find(field.id)?.shader?.values[name]?.numberValue }
        let point = Point2(x: 200, y: 750)
        runtime.tick(dt: 0)
        #expect(runtime.capabilities.isEmpty && requests.isEmpty)
        runtime.send(.touchDown(point))
        runtime.tick(dt: 1 / 60)
        let record = try #require(requests.first)
        #expect(record.phase == .startRecording && record.provider == .apple)
        runtime.update(ai: record.id, .recording(true))
        runtime.update(ai: record.id, .meter(level: 0.65, peak: 0.81))
        runtime.advance(seconds: 0.12)
        #expect(try #require(uniform("level")) > 0.5)
        runtime.update(ai: record.id, .meter(level: 0.2, peak: 0.4))
        runtime.advance(seconds: 0.2)
        #expect(requests.count == 1 && runtime.takeEffects().isEmpty)
        runtime.send(.touchUp(point))
        runtime.tick(dt: 1 / 60)
        #expect(requests.last?.phase == .stopRecording)
        runtime.update(ai: record.id, .recording(false))
        runtime.update(ai: record.id, .finished(text: "Something soft and airy", picture: ""))
        runtime.advance(seconds: 0.1)
        let selection = try #require(requests.last)
        #expect(requests.count == 3 && selection.task == .object && selection.provider == .apple)
        #expect(selection.prompt.contains("Something soft and airy") && selection.prompt.contains("0.81"))
        runtime.update(ai: selection.id, .partial(#"{"tone":"Wood"}"#))
        runtime.tick(dt: 1 / 60)
        #expect(runtime.takeEffects().isEmpty)
        runtime.update(ai: selection.id, .finished(text: #"{"tone":"Air","strength":"soft","reply":"A quiet chord."}"#, picture: ""))
        runtime.advance(seconds: 0.1)
        #expect(runtime.takeEffects().isEmpty)
        let speech = try #require(requests.last)
        #expect(speech.task == .speech && speech.provider == .apple && speech.prompt == "A quiet chord.")
        #expect(runtime.resolved.find(response.id)?.value(.text) == .text("A quiet chord."))
        runtime.update(ai: speech.id, .finished(text: "", picture: ""))
        runtime.update(ai: speech.id, .playing(true))
        let reading = AudioReading(level: 0.72, peak: 0.9, low: 0.25, high: 0.55, frequency: 420,
                                   waveform: Array(repeating: -0.5, count: 32))
        runtime.update(ai: speech.id, .audio(reading))
        runtime.advance(seconds: 0.15)
        #expect(try #require(uniform("level")) > 0.65)
        #expect(uniform("bass") == 0.25 && uniform("treble") == 0.55)
        #expect(runtime.resolved.children.filter { $0.name == "Waveform" }.count == 32)
        #expect(runtime.takeEffects().isEmpty)
        runtime.update(ai: speech.id, .playing(false))
        runtime.advance(seconds: 0.1)
        #expect(runtime.takeEffects() == [.sound(name: "Air.wav", volume: 0.32)])
        #expect(!runtime.resolved.children.contains { $0.name == "Waveform" })
        #expect(runtime.settle(within: 3))
        #expect(uniform("tone") == 2 && uniform("level") == 0)
        #expect(runtime.takeEffects().isEmpty)
    }

    @Test func aNewPressInterruptsSpeechAndDiscardsAnUnfinishedAnswer() throws {
        let runtime = Runtime(document: try load().document)
        var requests: [AIRequest] = []
        runtime.aiHandler = { requests.append($0) }
        runtime.tick(dt: 0)
        let rings = Point2(x: 201, y: 300)
        let button = Point2(x: 201, y: 750)
        func press(_ point: Point2, down: Bool) {
            runtime.send(down ? .touchDown(point) : .touchUp(point))
            runtime.advance(seconds: 0.05)
        }
        press(rings, down: true)
        press(rings, down: false)
        let voice = try #require(requests.first)
        #expect(voice.task == .speech && voice.provider == .apple)
        runtime.update(ai: voice.id, .finished(text: "", picture: ""))
        runtime.update(ai: voice.id, .playing(true))
        runtime.update(ai: voice.id, .meter(level: 0.9, peak: 1))
        runtime.tick(dt: 1 / 60)
        press(button, down: true)
        #expect(requests.contains { $0.id == voice.id && $0.phase == .cancel })
        let record = try #require(requests.first { $0.phase == .startRecording })
        runtime.update(ai: voice.id, .playing(false))
        runtime.update(ai: record.id, .recording(true))
        runtime.tick(dt: 1 / 60)
        press(button, down: false)
        runtime.update(ai: record.id, .finished(text: "Two taps", picture: ""))
        runtime.advance(seconds: 0.05)
        let choice = try #require(requests.last)
        #expect(choice.task == .object)
        press(button, down: true)
        #expect(requests.contains { $0.id == choice.id && $0.phase == .cancel })
        runtime.update(ai: choice.id, .finished(text: #"{"tone":"Wood","reply":"Two taps."}"#, picture: ""))
        runtime.advance(seconds: 0.1)
        #expect(runtime.takeEffects().isEmpty)
        #expect(requests.filter { $0.task == .speech && $0.phase == .send }.count == 1)
    }

    @Test func manualPadDismissesOnlyThePendingTranscript() throws {
        let runtime = Runtime(document: try load().document)
        var requests: [AIRequest] = []
        runtime.aiHandler = { requests.append($0) }
        runtime.tick(dt: 0)
        func tap(_ point: Point2) {
            runtime.send(.touchDown(point))
            runtime.tick(dt: 1 / 60)
            runtime.send(.touchUp(point))
            runtime.tick(dt: 1 / 60)
        }
        let button = Point2(x: 200, y: 750)
        tap(button)
        let first = try #require(requests.last?.id)
        tap(Point2(x: 201, y: 645))
        runtime.update(ai: first, .finished(text: "Glass", picture: ""))
        runtime.advance(seconds: 0.1)
        #expect(runtime.takeEffects() == [.sound(name: "Wood.wav", volume: 0.7)])
        #expect(requests.map(\.phase) == [.startRecording, .stopRecording])

        tap(button)
        let second = try #require(requests.last?.id)
        runtime.update(ai: second, .finished(text: "Air", picture: ""))
        runtime.advance(seconds: 0.1)
        #expect(requests.last?.task == .object)
        #expect(requests.last?.prompt.contains("Air") == true)
    }

    @Test func emptyVoiceSendsNothingAndPadsWorkWithoutAI() throws {
        let package = try load()
        let runtime = Runtime(document: package.document)
        var requests: [AIRequest] = []
        runtime.aiHandler = { requests.append($0) }
        runtime.tick(dt: 0)
        func tap(_ x: Double, _ y: Double) {
            let point = Point2(x: x, y: y)
            runtime.send(.touchDown(point))
            runtime.tick(dt: 1 / 60)
            runtime.send(.touchUp(point))
            runtime.tick(dt: 1 / 60)
        }
        tap(200, 750)
        let id = try #require(requests.first?.id)
        runtime.update(ai: id, .finished(text: "  ", picture: ""))
        runtime.advance(seconds: 0.1)
        #expect(runtime.takeEffects().isEmpty)
        for (x, file) in [(79.0, "Glass.wav"), (201, "Wood.wav"), (323, "Air.wav")] {
            tap(x, 645)
            #expect(package.assets[file]?.prefix(4) == Data("RIFF".utf8))
            #expect(runtime.takeEffects() == [.sound(name: file, volume: 0.7)])
        }
        #expect(requests.map(\.phase) == [.startRecording, .stopRecording])
    }
}
