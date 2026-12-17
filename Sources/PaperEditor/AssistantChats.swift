import Foundation
import Observation

/// Every chat with the assistant about one open document, as Cursor or Claude Code keep
/// them: one is shown, the others go on answering in the background, each with its own
/// line to its model. They all work on the same document through the same store.
@Observable
public final class AssistantChats {
    /// Newest first, as they are listed.
    public private(set) var chats: [AssistantSession]
    public private(set) var currentID: AssistantSession.ID
    /// How many answers of each chat the person has seen finish, so a chat that finished
    /// while another was shown can say so.
    private var seenAnswers: [AssistantSession.ID: Int] = [:]

    @ObservationIgnored private let make: (AssistantSession.Model, AssistantSession?) -> AssistantSession

    /// What every chat, made now or later, reports to: an answer that ended or a question
    /// asked (`AssistantSession.onTurnEnded`), and a message going out.
    final class Hooks {
        var turnEnded: ((AssistantSession, AssistantSession.TurnEnd) -> Void)?
        var turnStarted: ((AssistantSession) -> Void)?
        /// A chat was shown, or deleted: what notified about it may be read.
        var selected: ((AssistantSession.ID) -> Void)?
        var deleted: ((AssistantSession.ID) -> Void)?
    }
    @ObservationIgnored let hooks = Hooks()

    /// Called when any chat's answer ends without the person stopping it, or asks them
    /// something. `AssistantNotifier` posts a notification from it while the window is away.
    public var onTurnEnded: ((AssistantSession, AssistantSession.TurnEnd) -> Void)? {
        get { hooks.turnEnded }
        set { hooks.turnEnded = newValue }
    }
    public var onTurnStarted: ((AssistantSession) -> Void)? {
        get { hooks.turnStarted }
        set { hooks.turnStarted = newValue }
    }

    /// `make` builds a chat with a model, set as another chat is (its thinking level, whether
    /// it answers fast); tests give it a fake transport.
    public init(
        store: DocumentStore, model: AssistantSession.Model = .standard, fast: Bool = false, agents: Bool = false,
        makeTransport: (() -> AssistantTransport)? = nil
    ) {
        let hooks = hooks
        let make: (AssistantSession.Model, AssistantSession?) -> AssistantSession = { model, like in
            let session = AssistantSession(store: store, model: model, makeTransport: makeTransport)
            session.onTurnEnded = { [weak session] end in
                if let session { hooks.turnEnded?(session, end) }
            }
            session.onTurnStarted = { [weak session] in
                if let session { hooks.turnStarted?(session) }
            }
            session.effort = like?.effort ?? .standard
            session.fast = like?.fast ?? fast
            session.agents = like?.agents ?? agents
            session.fastWorkers = like?.fastWorkers ?? false
            session.variations = like?.variations ?? 0
            return session
        }
        let first = make(model, nil)
        self.make = make
        chats = [first]
        currentID = first.id
    }

    public var current: AssistantSession {
        chats.first { $0.id == currentID } ?? chats[0]
    }

    /// How many chats are answering right now.
    public var working: Int { chats.count { $0.isWorking } }

    /// Whether any chat is actively working on the open document itself.
    public var isBuildingDocument: Bool { chats.contains { $0.isBuildingDocument } }

    /// Starts a chat, unless the one shown has not begun: then that one is the new chat.
    /// It answers with the model and thinking of the one shown.
    @discardableResult
    public func newChat() -> AssistantSession {
        let shown = current
        if shown.isEmpty { return shown }
        let made = make(shown.model, shown)
        shown.variations = 0
        chats.insert(made, at: 0)
        select(made.id)
        return made
    }

    public func select(_ id: AssistantSession.ID) {
        guard chats.contains(where: { $0.id == id }) else { return }
        // What was shown was seen up to now.
        seenAnswers[currentID] = current.finishedAnswers
        currentID = id
        seenAnswers[id] = current.finishedAnswers
        hooks.selected?(id)
    }

    /// Whether any chat (other than the shown one, or any chat when viewing Views) has an unseen answer.
    public var hasAnyUnseenAnswer: Bool {
        chats.contains { hasUnseenAnswer($0) }
    }

    /// Whether a chat finished an answer since the person last looked at it.
    public func hasUnseenAnswer(_ session: AssistantSession) -> Bool {
        session.id != currentID && session.finishedAnswers > (seenAnswers[session.id] ?? 0)
    }

    /// Whether Delete Chat does anything: not for the one fresh chat there is.
    public var canDeleteCurrent: Bool { chats.count > 1 || !current.isEmpty }

    /// Stops a chat and forgets it. The document keeps what it changed. Deleting the last one
    /// leaves a fresh one.
    public func delete(_ id: AssistantSession.ID) {
        guard let index = chats.firstIndex(where: { $0.id == id }) else { return }
        let closing = chats[index]
        closing.newChat()
        chats.remove(at: index)
        seenAnswers[id] = nil
        hooks.deleted?(id)
        if chats.isEmpty {
            let made = make(closing.model, closing)
            chats = [made]
            currentID = made.id
        } else if currentID == id {
            select(chats[min(index, chats.count - 1)].id)
        }
    }

    /// Changes the model of the chat shown. A model cannot change in the middle of a
    /// conversation, so a chat that has begun keeps its own and the new model answers in a
    /// new chat beside it, carrying forward a brief summary so context is not lost.
    public func setModel(_ model: AssistantSession.Model) {
        let shown = current
        guard model != shown.model else { return }
        if shown.isEmpty {
            // The model observer resets the chat, but this draft is still unsent.
            let pending3D = shown.force3D
            shown.model = model
            shown.force3D = pending3D
        } else {
            let made = make(model, shown)
            shown.variations = 0
            made.force3D = shown.force3D
            shown.force3D = false
            made.carriedContext = shown.conversationSummary()
            chats.insert(made, at: 0)
            select(made.id)
        }
    }

    /// Whether the chat shown may hand work to agents. On direct HTTP transports (`ChatTransport`)
    /// tools are sent per request so Multi-Agent toggles in-place without interrupting the chat;
    /// on `ProcessTransport` a new chat starts beside it with carried context.
    public func setAgents(_ agents: Bool) {
        let shown = current
        guard agents != shown.agents else { return }
        if shown.isEmpty || shown.supportsDynamicTools {
            shown.agents = agents
        } else {
            let made = make(shown.model, shown)
            shown.variations = 0
            made.agents = agents
            made.force3D = shown.force3D
            shown.force3D = false
            made.carriedContext = shown.conversationSummary()
            chats.insert(made, at: 0)
            select(made.id)
        }
    }

    /// Closes every chat's line to its model: the window closed. The transcripts stay.
    public func closeAll() {
        for chat in chats { chat.close() }
    }

    /// Closing settles a batch still being built, which ends an undo step and lets go of the
    /// store's transaction, and that must not happen at whatever moment the last reference
    /// is let go (undo would be registered outside any group). So the chats are closed on
    /// the next turn of the main run loop, which has its undo group, and are kept alive
    /// until then. A chat with nothing being built only has its line stopped, at once.
    isolated deinit {
        let building = chats.filter(\.isBuilding)
        for chat in chats where !chat.isBuilding { chat.stopLine() }
        guard !building.isEmpty else { return }
        DispatchQueue.main.async {
            MainActor.assumeIsolated { for chat in building { chat.close() } }
        }
    }

    /// Steps to the chat before or after the one shown, in the order they are listed.
    public func step(by offset: Int) {
        guard let index = chats.firstIndex(where: { $0.id == currentID }), chats.count > 1 else { return }
        select(chats[(index + offset + chats.count) % chats.count].id)
    }
}
