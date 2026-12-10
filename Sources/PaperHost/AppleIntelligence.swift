import AVFoundation
import CoreGraphics
import Foundation
import FoundationModels
import NaturalLanguage
import PaperEngine
import PaperModel
import Speech
import Translation

/// Answers the AI requests that go to Apple's models (`AIProvider.apple`), on the device
/// the prototype runs on: Foundation Models for text and objects, the system's voices for
/// speech, SpeechAnalyzer for transcription and Translation for translating. Nothing needs
/// a key and nothing leaves the device, so unlike the cloud providers nobody is asked first.
///
/// One per running prototype, like `AIService` on the Mac, which hands it these requests;
/// the iPhone player's `PrototypeHost` uses it alone. Recording stays with the host: it
/// passes a finished recording to `transcribe(_:for:)`.
public final class AppleIntelligence {
    /// Hands an update to the runtime, then draws a frame.
    public var deliver: (UUID, AIUpdate) -> Void = { _, _ in }
    /// A picture the prototype can show, by name: what Image inputs name.
    public var picture: (String) -> CGImage? = { _ in nil }
    /// Set while the prototype is out of sight: speech that arrives then is not played.
    public var hidden = false

    /// What runs for each request, with a token of its own: a request sent again under the
    /// same id replaces the run, and the run it replaced must not clear the new one when it ends.
    private var tasks: [UUID: (token: UUID, task: Task<Void, Never>)] = [:]
    private var voices: [UUID: Voice] = [:]
    #if os(iOS)
    /// Whether speech made the audio session active, so only speech hands it back.
    private var activatedAudio = false
    #endif

    public init() {}

    isolated deinit {
        for run in tasks.values { run.task.cancel() }
        for voice in voices.values { voice.synthesizer.stopSpeaking(at: .immediate) }
        voices = [:]
        releaseAudio()
    }

    /// Runs `body` for `id`, cancelling whatever ran for it before. The entry is cleared when
    /// `body` ends however it ends, unless a newer run has taken its place.
    func run(_ id: UUID, _ body: @escaping @MainActor () async -> Void) {
        cancel(id)
        let token = UUID()
        let task = Task { [weak self] in
            await body()
            self?.finished(id, token: token)
        }
        tasks[id] = (token, task)
    }

    private func finished(_ id: UUID, token: UUID) {
        if tasks[id]?.token == token { tasks[id] = nil }
    }

    /// Whether something runs for `id`.
    func isRunning(_ id: UUID) -> Bool { tasks[id] != nil || voices[id] != nil }

    /// Starts a request sent to an Apple model, or cancels one.
    public func handle(_ request: AIRequest) {
        if request.phase == .cancel { return cancel(request.id) }
        guard request.phase == .send else { return }
        switch request.task {
        case .text: respond(request)
        case .object: makeObject(request)
        case .translation: translate(request)
        case .speech: speak(request)
        case .image: deliver(request.id, .failed(Self.noImages))
        case .transcription: break
        }
    }

    public func cancel(_ id: UUID) {
        tasks.removeValue(forKey: id)?.task.cancel()
        if let voice = voices.removeValue(forKey: id) {
            voice.synthesizer.stopSpeaking(at: .immediate)
            voicesChanged()
        }
    }

    /// Stops everything: the prototype restarted or closed.
    public func stopAll() {
        for id in Set(tasks.keys).union(voices.keys) { cancel(id) }
    }

    /// Stops speaking, and says so as if it had ended: the prototype was hidden.
    public func quiet() {
        hidden = true
        for id in Array(voices.keys) {
            voices.removeValue(forKey: id)?.synthesizer.stopSpeaking(at: .immediate)
            deliver(id, .playing(false))
        }
        voicesChanged()
    }

    public var isBusy: Bool { !tasks.isEmpty || !voices.isEmpty }

    // MARK: Whether it can run

    /// Why Apple's language model cannot answer here, in words; nil when it can.
    nonisolated public static var unavailable: String? {
        switch SystemLanguageModel.default.availability {
        case .available: nil
        case let .unavailable(reason): problem(reason)
        }
    }

    /// What Settings says about the model on this device.
    public static var status: (available: Bool, detail: String) {
        if let unavailable { return (false, unavailable) }
        return (true, SystemLanguageModel.default.variant.displayName)
    }

    nonisolated static func problem(_ reason: SystemLanguageModel.Availability.UnavailableReason) -> String {
        switch reason {
        case .deviceNotEligible: "This device cannot run Apple Intelligence, so apple-on-device has nothing to answer with."
        case .appleIntelligenceNotEnabled: "Turn on Apple Intelligence in System Settings to use apple-on-device."
        case .modelNotReady: "Apple's on-device model is still downloading. Try again in a few minutes."
        @unknown default: "Apple's on-device model is not available on this device."
        }
    }

    /// What a patch says when the picture an input names is not one the prototype has. The
    /// cloud providers (`AIService` on the Mac) say the same.
    public static func missingPicture(_ input: String) -> String {
        "The picture in \(input) could not be found: name one of the document's pictures, or cable one from a Camera, a Network Request or Generate Image."
    }

    static let noImages = "Apple's models do not make pictures from code. Use an OpenAI image model."

    /// An error from a model, in words a person can act on.
    static func words(for error: any Error) -> String {
        if let error = error as? LanguageModelError {
            switch error {
            case .contextSizeExceeded: return "This is too long for the on-device model: shorten the prompt or the instructions."
            case .guardrailViolation: return "Apple's model declined: the prompt or the answer tripped its safety guardrails."
            case .refusal: return "Apple's model declined to answer that."
            case .unsupportedLanguageOrLocale: return "Apple's on-device model does not speak this language yet."
            case .unsupportedCapability, .unsupportedTranscriptContent: return "Apple's on-device model cannot do this, such as read this picture."
            case .unsupportedGenerationGuide: return "Apple's on-device model cannot make one of these fields."
            case .timeout: return "Apple's on-device model took too long to answer."
            case .rateLimited: return "Apple's on-device model is busy. Try again in a moment."
            @unknown default: break
            }
        }
        if let error = error as? LanguageModelSession.Error, error == .concurrentRequests {
            return "Apple's model is still answering the last request."
        }
        return error.localizedDescription
    }

    // MARK: Text

    private func respond(_ request: AIRequest) {
        let id = request.id
        if let unavailable = Self.unavailable { return deliver(id, .failed(unavailable)) }
        let image = request.picture.isEmpty ? nil : picture(request.picture)
        if !request.picture.isEmpty, image == nil, request.prompt.isEmpty {
            return deliver(id, .failed(Self.missingPicture("Image")))
        }
        let deliver = self.deliver
        run(id) {
            // The on-device model's context is small (a few thousand tokens), so a chat with
            // Remember on outgrows it in a few turns. The oldest exchanges are left out until
            // it fits, and again if the model still says it is too long, rather than the
            // chat stopping with an error.
            var history = await Self.fitting(request.conversation, instructions: request.instructions, prompt: request.prompt)
            var text = ""
            while true {
                if Task.isCancelled { return }
                let session = LanguageModelSession(transcript: Self.transcript(instructions: request.instructions, history: history))
                do {
                    for try await snapshot in Self.stream(session, prompt: request.prompt, image: image) {
                        if Task.isCancelled { return }
                        text = snapshot.content
                        deliver(id, .partial(text))
                    }
                    if Task.isCancelled { return }
                    return deliver(id, .finished(text: text, picture: ""))
                } catch {
                    if Task.isCancelled { return }
                    // Too long all the same: before a word, one exchange fewer; once it was
                    // answering (the answer counts against the context too), half the chat,
                    // so it starts over once rather than once an exchange.
                    if case .contextSizeExceeded? = error as? LanguageModelError, !history.isEmpty {
                        history = text.isEmpty ? Self.withoutOldestExchange(history) : Self.laterHalf(history)
                        text = ""
                        deliver(id, .partial(""))
                        continue
                    }
                    return deliver(id, .failed(Self.words(for: error)))
                }
            }
        }
    }

    /// `history` less its oldest exchanges, until it, the instructions and the prompt leave
    /// room for an answer in the model's context. As it was when the model cannot count.
    /// The cut is searched for among the places an exchange starts, so a long chat is
    /// counted a handful of times rather than once for every exchange it loses.
    static func fitting(_ history: [AITurn], instructions: String, prompt: String) async -> [AITurn] {
        guard !history.isEmpty else { return history }
        let model = SystemLanguageModel.default
        let budget = model.contextSize - min(1024, model.contextSize / 4)
        guard budget > 0, let asked = try? await model.tokenCount(for: Prompt(prompt.isEmpty ? "Describe this picture." : prompt)) else { return history }
        /// Whether the chat from `cut` on fits; nil when the model cannot say.
        func fits(from cut: Int) async -> Bool? {
            guard let used = try? await model.tokenCount(for: transcript(instructions: instructions, history: Array(history[cut...]))) else { return nil }
            return used + asked <= budget
        }
        guard let whole = await fits(from: 0) else { return history }
        if whole { return history }
        // Where each exchange starts, and the end (nothing kept). The first place that fits
        // is found by halving: what is kept only shrinks as the cut moves on.
        let cuts = exchangeStarts(history) + [history.count]
        var low = 0, high = cuts.count - 1
        while low < high {
            let middle = (low + high) / 2
            guard let fitting = await fits(from: cuts[middle]) else { return Array(history[cuts[high]...]) }
            if fitting { high = middle } else { low = middle + 1 }
        }
        return Array(history[cuts[low]...])
    }

    /// Where each exchange of `history` after the first starts: a question after an answer,
    /// or after a question left without one.
    static func exchangeStarts(_ history: [AITurn]) -> [Int] {
        history.indices.dropFirst().filter { history[$0].role == .user }
    }

    /// The newer half of `history`, cut where an exchange starts.
    static func laterHalf(_ history: [AITurn]) -> [AITurn] {
        guard let cut = exchangeStarts(history).first(where: { $0 >= history.count / 2 }) else { return [] }
        return Array(history[cut...])
    }

    /// `history` less its oldest question and the answers to it, so it still starts with a
    /// question.
    static func withoutOldestExchange(_ history: [AITurn]) -> [AITurn] {
        var rest = history.dropFirst()
        while rest.first?.role == .assistant { rest = rest.dropFirst() }
        return Array(rest)
    }

    private static func stream(_ session: LanguageModelSession, prompt: String, image: CGImage?) -> LanguageModelSession.ResponseStream<String> {
        let words = prompt.isEmpty ? "Describe this picture." : prompt
        guard let image else { return session.streamResponse(to: Prompt(words)) }
        return session.streamResponse { Attachment(image); words }
    }

    /// The conversation so far as a transcript to start a session from. Pictures shown in
    /// earlier turns are not shown again: only the newest prompt carries one.
    static func transcript(instructions: String, history: [AITurn]) -> Transcript {
        func text(_ words: String) -> [Transcript.Segment] { [.text(.init(content: words))] }
        var entries: [Transcript.Entry] = []
        if !instructions.isEmpty {
            entries.append(.instructions(.init(segments: text(instructions), toolDefinitions: [])))
        }
        for turn in history {
            switch turn.role {
            case .user: entries.append(.prompt(.init(segments: text(turn.text.isEmpty ? "(a picture)" : turn.text))))
            case .assistant: entries.append(.response(.init(assetIDs: [], segments: text(turn.text))))
            }
        }
        return Transcript(entries: entries)
    }

    // MARK: Objects

    private func makeObject(_ request: AIRequest) {
        let id = request.id
        if let unavailable = Self.unavailable { return deliver(id, .failed(unavailable)) }
        let fields = AIField.parse(request.fields)
        guard !fields.isEmpty else {
            return deliver(id, .failed("List what to make in Fields, one a line, such as title: text."))
        }
        let schema: GenerationSchema
        do {
            schema = try Self.schema(for: fields)
        } catch {
            return deliver(id, .failed("Fields could not be made into a schema: \(error.localizedDescription)"))
        }
        let image = request.picture.isEmpty ? nil : picture(request.picture)
        // As for text: a picture that is not there is only an error when it was all there was.
        if !request.picture.isEmpty, image == nil, request.prompt.isEmpty {
            return deliver(id, .failed(Self.missingPicture("Image")))
        }
        let session = LanguageModelSession(transcript: Self.transcript(instructions: request.instructions, history: []))
        let words = request.prompt.isEmpty ? "Fill these in from the picture." : request.prompt
        let deliver = self.deliver
        run(id) {
            do {
                let stream = if let image {
                    session.streamResponse(schema: schema) { Attachment(image); words }
                } else {
                    session.streamResponse(to: Prompt(words), schema: schema)
                }
                var json = "{}"
                for try await snapshot in stream {
                    if Task.isCancelled { return }
                    json = snapshot.rawContent.jsonString
                    deliver(id, .partial(json))
                }
                if Task.isCancelled { return }
                deliver(id, .finished(text: json, picture: ""))
            } catch {
                if !Task.isCancelled { deliver(id, .failed(Self.words(for: error))) }
            }
        }
    }

    /// The schema that holds the model to `fields`.
    /// The schemas inside are named by place, not by field, so no field name can collide
    /// with another schema's.
    static func schema(for fields: [AIField]) throws -> GenerationSchema {
        func schema(_ kind: AIField.Kind, named name: String) -> DynamicGenerationSchema {
            switch kind {
            case .text: DynamicGenerationSchema(type: String.self)
            case .number: DynamicGenerationSchema(type: Double.self)
            case .whole: DynamicGenerationSchema(type: Int.self)
            case .bool: DynamicGenerationSchema(type: Bool.self)
            case let .choice(choices): DynamicGenerationSchema(name: name, anyOf: choices)
            case let .list(element, count):
                DynamicGenerationSchema(arrayOf: schema(element, named: name + ".item"), minimumElements: count, maximumElements: count)
            }
        }
        let root = DynamicGenerationSchema(name: "tango.object", properties: fields.enumerated().map { index, field in
            DynamicGenerationSchema.Property(
                name: field.name, description: field.about.isEmpty ? nil : field.about,
                schema: schema(field.kind, named: "tango.field\(index)")
            )
        })
        return try GenerationSchema(root: root, dependencies: [])
    }

    // MARK: Translation

    private func translate(_ request: AIRequest) {
        let id = request.id
        guard !request.target.isEmpty else { return deliver(id, .failed("Say which language to translate into in To.")) }
        let deliver = self.deliver
        run(id) {
            let target = Locale.Language(identifier: request.target)
            var sourceCode = request.source
            if sourceCode.isEmpty {
                let recognizer = NLLanguageRecognizer()
                recognizer.processString(request.prompt)
                guard let found = recognizer.dominantLanguage else {
                    return deliver(id, .failed("Could not tell what language Text is in. Choose it in From."))
                }
                sourceCode = found.rawValue
            }
            let source = Locale.Language(identifier: sourceCode)
            if source.minimalIdentifier == target.minimalIdentifier {
                return deliver(id, .finished(text: request.prompt, picture: ""))
            }
            let status = await LanguageAvailability().status(from: source, to: target)
            // Replaced or stopped while it looked: nothing to say.
            if Task.isCancelled { return }
            switch status {
            case .installed:
                break
            case .supported:
                return deliver(id, .failed("Add \(Self.name(of: source)) and \(Self.name(of: target)) in System Settings > General > Language & Region > Translation Languages to translate between them on this device."))
            case .unsupported:
                return deliver(id, .failed("Apple cannot translate from \(Self.name(of: source)) to \(Self.name(of: target))."))
            @unknown default:
                break
            }
            do {
                let session = TranslationSession(installedSource: source, target: target)
                let response = try await session.translate(request.prompt)
                if Task.isCancelled { return }
                deliver(id, .finished(text: response.targetText, picture: ""))
            } catch {
                if !Task.isCancelled { deliver(id, .failed(error.localizedDescription)) }
            }
        }
    }

    static func name(of language: Locale.Language) -> String {
        Locale.current.localizedString(forIdentifier: language.minimalIdentifier) ?? language.minimalIdentifier
    }

    // MARK: Speech

    /// One utterance and the synthesizer saying it.
    private final class Voice: NSObject, AVSpeechSynthesizerDelegate, @unchecked Sendable {
        let synthesizer = AVSpeechSynthesizer()
        let token: UUID
        let done: () -> Void
        init(token: UUID, _ done: @escaping () -> Void) {
            self.token = token
            self.done = done
            super.init()
            synthesizer.delegate = self
        }
        nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
            Task { @MainActor in self.done() }
        }
        /// Stopped by the system rather than by `cancel` (which forgets the voice first, so
        /// `done` then does nothing): the speech is over all the same.
        nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
            Task { @MainActor in self.done() }
        }
    }

    /// Hands the audio session back once nothing speaks, so music the person was playing
    /// comes back up instead of staying ducked.
    private func voicesChanged() {
        if voices.isEmpty { releaseAudio() }
    }

    private func releaseAudio() {
        #if os(iOS)
        guard activatedAudio else { return }
        activatedAudio = false
        HostAudioSession.shared.release(.playback)
        #endif
    }

    private func speak(_ request: AIRequest) {
        let id = request.id
        guard !hidden else {
            deliver(id, .finished(text: "", picture: ""))
            deliver(id, .playing(false))
            return
        }
        #if os(iOS)
        do {
            if !activatedAudio {
                try HostAudioSession.shared.acquire(.playback)
                activatedAudio = true
            } else {
                try HostAudioSession.shared.ensureActive()
            }
        } catch {
            deliver(id, .failed("Could not start on-device speech: \(error.localizedDescription)"))
            return
        }
        #endif
        // Fetched at once: there is nothing to wait for.
        deliver(id, .finished(text: "", picture: ""))
        let utterance = AVSpeechUtterance(string: request.prompt)
        utterance.voice = Self.voice(named: request.voice)
        // The same id speaking again replaces what it was saying.
        if let earlier = voices.removeValue(forKey: id) { earlier.synthesizer.stopSpeaking(at: .immediate) }
        let token = UUID()
        let voice = Voice(token: token) { [weak self] in
            guard let self, self.voices[id]?.token == token else { return }
            self.voices[id] = nil
            self.deliver(id, .playing(false))
            self.voicesChanged()
        }
        voices[id] = voice
        voice.synthesizer.speak(utterance)
        deliver(id, .playing(true))
    }

    /// A system voice by name (Samantha) or identifier, else the device's own for its language.
    static func voice(named name: String) -> AVSpeechSynthesisVoice? {
        let name = name.trimmingCharacters(in: .whitespaces)
        if !name.isEmpty {
            if let voice = AVSpeechSynthesisVoice(identifier: name) { return voice }
            let all = AVSpeechSynthesisVoice.speechVoices()
            let named = all.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }
            if let best = named.max(by: { $0.quality.rawValue < $1.quality.rawValue }) { return best }
        }
        return AVSpeechSynthesisVoice(language: AVSpeechSynthesisVoice.currentLanguageCode())
    }

    // MARK: Transcription

    var wordsInRecording: (URL) async throws -> String = AppleIntelligence.words

    /// Turns a finished recording into words on the device, then reports `.finished` (or
    /// `.failed`) for `id` and calls `done` so the host can delete the file.
    public func transcribe(_ file: URL, for id: UUID, done: @escaping () -> Void = {}) {
        let deliver = self.deliver
        let words = wordsInRecording
        run(id) {
            defer { done() }
            do {
                try Task.checkCancellation()
                let heard = try await words(file)
                if Task.isCancelled { return }
                deliver(id, .finished(text: heard, picture: ""))
            } catch {
                if !Task.isCancelled { deliver(id, .failed("Could not transcribe on this device: \(error.localizedDescription)")) }
            }
        }
    }

    /// What is said in an audio file, by SpeechAnalyzer in this device's language,
    /// fetching its model the first time.
    static func words(in file: URL) async throws -> String {
        var found = await SpeechTranscriber.supportedLocale(equivalentTo: .current)
        if found == nil { found = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-US")) }
        guard let locale = found else { throw CocoaError(.featureUnsupported) }
        let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)
        if let installation = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await installation.downloadAndInstall()
        }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let audio = try AVAudioFile(forReading: file)
        let collected = Task {
            var text = ""
            for try await result in transcriber.results { text += String(result.text.characters) }
            return text
        }
        do {
            try await withTaskCancellationHandler {
                if let end = try await analyzer.analyzeSequence(from: audio) {
                    try await analyzer.finalizeAndFinish(through: end)
                } else {
                    await analyzer.cancelAndFinishNow()
                }
            } onCancel: {
                collected.cancel()
            }
            try Task.checkCancellation()
        } catch {
            // Neither the analyzer nor the task reading its results is left running.
            collected.cancel()
            await analyzer.cancelAndFinishNow()
            throw error
        }
        return try await collected.value.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
