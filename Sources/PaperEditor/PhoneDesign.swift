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

    private var isRunning = false
    private var sent: DesignChat?
    private var sentAt = -TimeInterval.infinity
    private var pending: Task<Void, Never>?

    public init(chats: AssistantChats, prototype: String, interval: TimeInterval = 0.25, publish: @escaping (DesignChat) -> Void) {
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
        let chat = withObservationTracking {
            Self.snapshot(of: chats.current, prototype: prototype)
        } onChange: { [weak self] in
            // Told before the change is made: look once it has been.
            Task { @MainActor in self?.changed() }
        }
        sentAt = ProcessInfo.processInfo.systemUptime
        guard chat != sent else { return }
        sent = chat
        publish(chat.fitted())
    }

    /// Something the chat shows changed. A lone change goes at once; an answer streaming in
    /// goes a few times a second, each time whole.
    private func changed() {
        guard isRunning, pending == nil else { return }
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
    static func snapshot(of session: AssistantSession, prototype: String) -> DesignChat {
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
            question: question, undo: undoable
        )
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
            Task { await session.send(text, references: references) }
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
        default:
            return "This tango on the Mac does not know that request. Update it."
        }
    }

    // MARK: A new prototype

    /// Opens a new document and sends its assistant the phone's prompt, as the Welcome
    /// window's prompt does. Its window becomes the one that is sent, so it plays on the
    /// phone as it is made. What `DeviceLink.makesPrototype` is set to in the app.
    public static func openNewPrototype(prompt: String, picture: Data?) -> String? {
        var references: [AssistantReference] = []
        if let picture {
            guard let media = AssistantMediaLoader.picture(data: picture, name: "Photo from iPhone") else {
                return "The picture could not be read on the Mac."
            }
            references = [AssistantReference(.media(media))]
        }
        WelcomePromptLaunch.shared.enqueue(prompt: prompt, model: AssistantSettings.model(), references: references, fromPhone: true)
        NSDocumentController.shared.newDocument(nil)
        return nil
    }
}

extension AssistantMediaLoader {
    /// The most pixels on a side of a picture that is opened at all. What a phone sends
    /// is far smaller (`DesignRequest.longestPictureSide`); a file that claims more is not one.
    static let largestSideRead = 12_000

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
