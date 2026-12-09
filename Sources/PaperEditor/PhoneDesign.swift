import AppKit
import Foundation
import ImageIO
import Observation
import PaperLink
import PaperModel

/// Designing from the phone (experimental), a window's side: shows a paired phone the chat
/// that is current in this window, and does what the phone asks of it, as the person
/// would at the Mac. The assistant, its tools and the document stay where they are; the
/// phone sees the prototype change as it always does (`DeviceLinkBridge`).
///
/// One for a window, made by its `DeviceLinkBridge` while it is the one sending.
public final class PhoneDesignRelay {
    private let chats: AssistantChats
    public private(set) var prototype: String
    /// Where a chat ready to be shown goes: `DeviceLink.publish(chat:)`.
    private let publish: (DesignChat) -> Void
    /// The least time between two chats sent while one streams.
    private let interval: TimeInterval
    /// The models a phone may choose between: what the Mac's own menu offers.
    private let models: @MainActor () -> [AssistantSession.Model]

    private var isRunning = false
    private var sent: DesignChat?
    private var sentAt = -TimeInterval.infinity
    private var pending: Task<Void, Never>?
    /// Counted up each time the chat is watched: only the latest watch is listened to, so
    /// stopping, starting again or going under another id leaves no second one answering.
    private var watch = 0
    /// Messages on their way into the chat, not yet in its queue.
    private var arriving = 0
    /// How many messages a phone may have waiting behind an answer.
    static let mostQueued = 8

    public init(
        chats: AssistantChats, prototype: String, interval: TimeInterval = 0.25,
        models: @escaping @MainActor () -> [AssistantSession.Model] = { PhoneDesignRelay.offeredModels() },
        publish: @escaping (DesignChat) -> Void
    ) {
        self.models = models
        self.chats = chats
        self.prototype = prototype
        self.interval = interval
        self.publish = publish
    }

    // MARK: The chat, to the phone

    /// Sends the chat as it is, and again whenever it changes.
    public func start() {
        guard !isRunning else { return }
        isRunning = true
        track()
    }

    public func stop() {
        isRunning = false
        watch += 1
        pending?.cancel()
        pending = nil
        sent = nil
        sentAt = -.infinity
    }

    /// The window's prototype goes under another id (the file was saved or moved).
    public func retarget(_ prototype: String) {
        guard prototype != self.prototype else { return }
        self.prototype = prototype
        sent = nil
        if isRunning { track() }
    }

    private func track() {
        guard isRunning else { return }
        watch += 1
        let watch = watch
        let chat = withObservationTracking {
            Self.snapshot(of: chats.current, prototype: prototype, models: models())
        } onChange: { [weak self] in
            // Told before the change is made: look once it has been.
            Task { @MainActor in self?.changed(watch) }
        }
        sentAt = ProcessInfo.processInfo.systemUptime
        guard chat != sent else { return }
        sent = chat
        publish(chat.fitted())
    }

    /// Something the chat shows changed. A lone change goes at once; an answer streaming in
    /// goes a few times a second, each time whole.
    private func changed(_ watch: Int) {
        guard isRunning, watch == self.watch, pending == nil else { return }
        let wait = interval - (ProcessInfo.processInfo.systemUptime - sentAt)
        guard wait > 0 else { return track() }
        pending = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled, let self else { return }
            self.pending = nil
            self.track()
        }
    }

    /// How much of a thought is shown: its end, which is what is being thought now.
    static let longestThought = 600

    /// A chat as a phone shows it: what was said and done, in words. Pictures, the
    /// documents an answer changed and agents' own Viewers stay on the Mac.
    static func snapshot(of session: AssistantSession, prototype: String, models: [AssistantSession.Model] = []) -> DesignChat {
        let entries = session.entries.map { entry -> DesignChat.Entry in
            let id = entry.id.uuidString
            switch entry.kind {
            case .user: return .init(id: id, kind: .user, text: entry.text)
            case .assistant: return .init(id: id, kind: .assistant, text: entry.text)
            case .thought:
                let text = entry.text.count > longestThought ? "…" + entry.text.suffix(longestThought) : entry.text
                return .init(id: id, kind: .thought, text: text)
            case .action: return .init(id: id, kind: .action, text: entry.text, symbol: entry.symbol)
            case .problem: return .init(id: id, kind: .problem, text: entry.text)
            // Signing in is done at the Mac: there is nothing to press here.
            case .signIn: return .init(id: id, kind: .problem, text: entry.text + " Sign in on your Mac.")
            case .notice: return .init(id: id, kind: .notice, text: entry.text)
            case .changes:
                // Taken back, here or at the Mac: the phone says so as the Mac's chat does.
                return session.canRedo(entry)
                    ? .init(id: id, kind: .changes, text: "Changes undone", symbol: "arrow.uturn.backward")
                    : .init(id: id, kind: .changes, text: entry.text)
            case .agents: return .init(id: id, kind: .notice, text: entry.text, symbol: entry.symbol)
            case .question: return .init(id: id, kind: .question, text: entry.text)
            }
        }
        let question = session.openQuestion.map { question in
            DesignChat.Question(id: question.id.uuidString, items: question.items.map { item in
                .init(
                    question: item.question, header: item.header,
                    options: item.options.map { .init(label: $0.label, detail: $0.detail) }, multiSelect: item.multiSelect
                )
            })
        }
        let undoable = session.entries.last { $0.kind == .changes }.flatMap { session.canUndo($0) ? $0.id.uuidString : nil }
        return DesignChat(
            prototype: prototype, chat: session.id.uuidString, title: session.title, entries: entries,
            isWorking: session.isWorking, status: session.status, queued: session.queued.map(\.text),
            question: question, undo: undoable,
            // The one answering is always among them, so the phone can show which it is.
            model: session.model.id,
            models: (models.contains(session.model) ? models : [session.model] + models).map {
                .init(id: $0.id, title: $0 == .standard ? (session.answeringModel ?? "Default") : $0.title, group: $0.provider.name)
            }
        )
    }

    /// What the assistant's model menu offers on this Mac now: every provider that is set
    /// up, with the models it lists (`AssistantComposer`'s menu, without its ways to set up).
    public static func offeredModels() -> [AssistantSession.Model] {
        AssistantProvider.allCases.flatMap { provider -> [AssistantSession.Model] in
            let needsKey = AssistantComposer.needsKey(
                provider, usesAccount: AssistantSettings.usesAccount(provider), hasKey: AIKeys.shared.hasKey(account: provider.keyAccount)
            )
            return needsKey ? [] : AssistantSession.Model.models(for: provider)
        }
    }

    static let notOffered = "That model is not offered on the Mac now."

    /// What `hello` tells a phone of the models: the menu's, and the one a new chat starts with.
    public static func offered(
        _ models: [AssistantSession.Model] = offeredModels(), starting: AssistantSession.Model? = nil
    ) -> (models: [DesignChat.Model], model: String?) {
        let starting = starting ?? AssistantSettings.model()
        let all = models.contains(starting) ? models : [starting] + models
        return (all.map { DesignChat.Model(id: $0.id, title: $0.title, group: $0.provider.name) }, starting.id)
    }

    // MARK: What the phone asks

    /// Does what a phone asked of this window's chat. Returns why not, in words for the
    /// person holding the phone, or nil once it is done or on its way.
    public func handle(_ request: DesignRequest, picture: Data?, from phone: String) -> String? {
        let session = chats.current
        switch request.kind {
        case .send:
            var references: [AssistantReference] = []
            if let picture {
                guard let media = AssistantMediaLoader.picture(data: picture, name: "Photo from \(phone)") else {
                    return "The picture could not be read on the Mac."
                }
                references = [AssistantReference(.media(media))]
            }
            // Never what the person has pointed at on the Mac: that waits for their own
            // message there. While an answer is in progress it waits its turn, as theirs would.
            let text = request.text ?? ""
            // A few may wait behind an answer, as the person's own do; not any number.
            // Counted with those on their way in, working or not: several read from one
            // packet arrive before the first has started an answer. An idle chat takes
            // one more, the one that is answered at once.
            guard session.queued.count + arriving < Self.mostQueued + (session.isWorking ? 0 : 1) else {
                return "Too many messages are waiting. Wait for an answer, or stop it."
            }
            arriving += 1
            Task {
                await session.send(text, references: references)
                self.arriving -= 1
            }
            return nil
        case .stop:
            session.stop()
            return nil
        case .undo:
            guard let entry = session.entries.last(where: { $0.id.uuidString == request.entry && $0.kind == .changes }),
                  session.canUndo(entry) else { return "That change can no longer be undone." }
            session.undoChanges(entry)
            return nil
        case .answer:
            guard let question = session.openQuestion, question.id.uuidString == request.question else {
                return "That question is no longer waiting."
            }
            session.answer(question.id, request.answers ?? [])
            return nil
        case .model:
            // Only one the menu offers: a phone names no model of its own.
            guard let model = models().first(where: { $0.id == request.model }) else {
                return Self.notOffered
            }
            // In a chat that has begun this starts a new chat, and the phone follows the
            // chat shown: an answer in progress would go out of sight.
            guard !session.isWorking else { return "Wait for the answer to finish, or stop it, before changing the model." }
            // Remembered for new chats and windows, as choosing it in the Mac's menu is:
            // a new prototype asked for from the phone answers with it too.
            AssistantSettings.remember(model)
            chats.setModel(model)
            return nil
        default:
            return "This tango on the Mac does not know that request. Update it."
        }
    }

    // MARK: A new prototype

    /// Opens a new document and sends its assistant the phone's prompt, as the Welcome
    /// window's prompt does. Its window becomes the one that is sent, so it plays on the
    /// phone as it is made. What `DeviceLink.makesPrototype` is set to in the app. The
    /// phone is answered when the window has opened (`newPrototypes.opened`, from
    /// `EditorView`), with the id its prototype is sent under.
    public static func openNewPrototype(prompt: String, picture: Data?, model: String?, answer: @escaping (String?, String?) -> Void) {
        // The model the phone chose, if it is one the menu offers; with none named, the
        // one a new chat here would start with.
        var chosen = AssistantSettings.model()
        if let model {
            guard let named = offeredModels().first(where: { $0.id == model }) else { return answer(notOffered, nil) }
            chosen = named
        }
        // One prompt waits for its window at a time: a second would replace the first,
        // the person's own from the Welcome window included.
        guard !WelcomePromptLaunch.shared.isPending() else { return answer(PhonePrototypeLaunch.busy, nil) }
        var references: [AssistantReference] = []
        if let picture {
            guard let media = AssistantMediaLoader.picture(data: picture, name: "Photo from iPhone") else {
                return answer("The picture could not be read on the Mac.", nil)
            }
            references = [AssistantReference(.media(media))]
        }
        guard newPrototypes.begin(answer) else { return }
        WelcomePromptLaunch.shared.enqueue(prompt: prompt, model: chosen, references: references, fromPhone: true)
        NSDocumentController.shared.newDocument(nil)
    }

    /// The new prototype a phone waits for, in the app.
    static let newPrototypes = PhonePrototypeLaunch(wait: .seconds(WelcomePromptLaunch.maxAge))
}

/// A new prototype a phone asked for, from the asking until its window is open: the
/// phone is told then which prototype it is, or after `wait` that none came, so it is
/// never left waiting, and a second one asked for meanwhile is refused, not lost.
final class PhonePrototypeLaunch {
    static let busy = "tango on the Mac is already starting a prototype. Try again in a moment."
    static let failed = "tango on the Mac could not open a new prototype."
    static let replaced = "tango on the Mac started another prototype instead."

    private let wait: Duration
    private var answer: ((String?, String?) -> Void)?
    private var expiry: Task<Void, Never>?

    init(wait: Duration) { self.wait = wait }

    var isWaiting: Bool { answer != nil }

    /// Starts waiting; false, having answered why, when one is waited for already.
    func begin(_ answer: @escaping (String?, String?) -> Void) -> Bool {
        guard self.answer == nil else {
            answer(Self.busy, nil)
            return false
        }
        self.answer = answer
        expiry = Task { [weak self, wait] in
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled else { return }
            self?.end(Self.failed, nil)
        }
        return true
    }

    /// The window is open, and its prototype is sent as `prototype`.
    func opened(prototype: String) { end(nil, prototype) }

    /// The prompt it waited on was replaced by the person's own at the Mac.
    func replaced() { end(Self.replaced, nil) }

    private func end(_ problem: String?, _ prototype: String?) {
        expiry?.cancel()
        expiry = nil
        let answer = answer
        self.answer = nil
        answer?(problem, prototype)
    }
}

extension AssistantMediaLoader {
    /// The most pixels on a side of a picture that is opened at all: room over what a phone
    /// sends (`DesignRequest.longestPictureSide`), and little enough that decoding one whole
    /// costs tens of megabytes, not hundreds. A file that claims more is not a phone's.
    static let largestSideRead = 4096

    /// A picture from bytes that came from elsewhere (a paired phone): its size is read
    /// before any of it is decoded, and it is decoded no larger than it is sent on.
    public static func picture(data: Data, name: String) -> AssistantMedia? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, max(width, height) <= largestSideRead else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(imageSide),
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return picture(image, name: name)
    }
}
