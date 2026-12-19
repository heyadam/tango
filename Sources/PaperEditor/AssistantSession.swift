import AppKit
import Foundation
import Observation
import PaperEngine
import PaperModel

/// One conversation with the assistant about one open document. Owns the transcript, runs
/// the tools the assistant asks for on the document, and keeps the line to whoever answers.
@Observable
public final class AssistantSession: Identifiable {
    public struct Entry: Identifiable, Equatable {
        public enum Kind: Equatable {
            case user
            case assistant
            /// What the model thought before it answered, when it shows it.
            case thought
            /// Something the assistant did to the document.
            case action
            case problem
            /// Claude is not signed in on this Mac.
            case signIn
            case notice
            /// What a finished answer changed in the document, with a way to take it back.
            case changes
            /// Agents working at once on copies of the document, with what each made.
            case agents
            /// Something the assistant asked the person, which its answer waits on.
            case question
        }

        public let id = UUID()
        public var kind: Kind
        public var text: String
        /// What the person attached to a message of theirs.
        public var chips: [AssistantReference.Chip] = []
        /// The SF Symbol for an action.
        public var symbol = "wand.and.stars"
        /// What the assistant saw, when the action was a look at the prototype.
        public var picture: Data?
        var clip: AssistantClip?
        /// What an `edit_document` step changed, for Agent mode's interactive tool chips.
        public var editSummary: EditSummary?
        public var changes: Changes?
        public var team: AgentTeam?
        public var question: AssistantQuestion?
        /// Where the time of the answer went, on the answer's last entry.
        public var timing: String?
        /// How long a thought took, once it is over.
        public var seconds: TimeInterval?
    }

    /// The edits one answer made, kept so they can be undone together from the chat.
    public struct Changes: Equatable {
        /// How many undo steps the answer made.
        public var steps: Int
        public var before: PaperModel.Document
        public var after: PaperModel.Document
        /// Store revision when `after` was recorded, to short-circuit `canUndo` without
        /// deep-comparing whole documents on every SwiftUI body evaluation.
        public var afterRevision: Int? = nil
        /// Structured diff of what this answer changed, for Agent mode's inline edit card.
        public var summary: EditSummary? = nil
    }

    /// What changed since `before` (a whole document), itemized as the person sees it now:
    /// inside the component they are editing, if any, with other components' changes counted.
    /// Step and turn summaries both come from here, so their views and patches always match
    /// what the summoned pane shows.
    func editSummary(from before: PaperModel.Document) -> EditSummary {
        EditSummary.diff(from: before, to: store.fullDocument, scopePath: store.scopePath, registry: store.registry)
    }

    /// A message waiting for the answer in progress to finish.
    public struct Queued: Identifiable, Equatable {
        public let id = UUID()
        public var text: String
        public var references: [AssistantReference]
        public var chips: [AssistantReference.Chip]
        /// How many variations it asks for (`AssistantSession.variations`).
        public var variations = 0
        public var force3D = false
    }

    /// How hard the model thinks before it answers. The raw value is what the Agent SDK
    /// calls the level.
    public enum Effort: String, CaseIterable, Identifiable {
        /// The model's own default.
        case standard = ""
        case low, medium, high, xhigh, max

        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .standard: "Auto"
            case .xhigh: "Extra High"
            default: rawValue.capitalized
            }
        }

        /// Compact label for the composer trigger pill and popover segmented strip.
        public var shortTitle: String {
            switch self {
            case .standard: "Auto"
            case .medium: "Med"
            case .xhigh: "XHigh"
            default: rawValue.capitalized
            }
        }
    }

    public let id = UUID()
    /// When the chat began, for the list of chats.
    public let started = Date()
    public private(set) var entries: [Entry] = []
    /// What is typed in this chat's composer and not yet sent. Each chat keeps its own.
    public var draft = ""
    /// How many answers have finished, so the list of chats can mark one that finished
    /// while another was shown.
    public private(set) var finishedAnswers = 0

    /// Nothing has been said in this chat yet.
    public var isEmpty: Bool { entries.isEmpty && queued.isEmpty && !isWorking }

    /// What the chat is called in the list: its first message, on one line.
    public var title: String {
        guard let first = entries.first(where: { $0.kind == .user }) ?? queued.first.map({ Entry(kind: .user, text: $0.text) }) else {
            return "New Chat"
        }
        let line = first.text.split(whereSeparator: \.isNewline).first.map(String.init) ?? first.text
        return line.count > 60 ? String(line.prefix(60)).trimmingCharacters(in: .whitespaces) + "…" : line
    }
    /// True from sending a message until the assistant has finished answering it.
    public private(set) var isWorking = false {
        didSet {
            guard oldValue, !isWorking else { return }
            // The answer is over, however it ended (finished, stopped, the line lost, a key
            // refused): agents it left working have nobody to report to, so they stop, and
            // nothing they made is handed over or answered into a later conversation.
            answersEnded &+= 1
            sceneWork?.cancel()
            sceneWork = nil
            sceneReview = nil
            waitingForScene.removeAll()
            cancelRecording()
            dismissQuestion()
            for team in teams where team.isWorking { team.stopAll() }
            onIdle?()
            if let ending = turnEnding() { onTurnEnded?(ending) }
        }
    }

    /// How an answer the person did not stop ended, for a notification while they are away.
    public enum TurnEnd: Equatable {
        /// It finished; the text is the last thing it said, if it said anything.
        case answered(String)
        /// It is waiting on the person to answer what it asked.
        case asking(String)
        /// It stopped on a problem, or on the provider wanting a sign-in.
        case failed(String)
    }

    /// Called when an answer ends on its own or stops on a problem, and when it asks the person
    /// something: not when the person pressed Stop, started over or closed the window.
    @ObservationIgnored public var onTurnEnded: ((TurnEnd) -> Void)?
    /// Called when a message goes out, so whoever notifies can ask leave to while the person
    /// is here rather than when they have gone.
    @ObservationIgnored public var onTurnStarted: (() -> Void)?
    /// Where the answer in progress began in `entries`, and the presses of Stop and
    /// conversations before it, so its end can tell whether the person ended it.
    @ObservationIgnored private var turnMark: (entry: Int, stops: Int, chat: Int)?
    /// The problem that ended the answer in progress (`report`), if one did. A tool call that
    /// failed is a `.problem` entry too, but the model goes on from it, so it is not this.
    @ObservationIgnored private var turnProblem: String?

    /// What the answer that just ended came to, unless the person ended it. An answer that
    /// ends with more messages queued says nothing yet: the chat goes on with the next, and the
    /// last of them is what is told.
    private func turnEnding() -> TurnEnd? {
        guard let mark = turnMark else { return nil }
        let problem = turnProblem
        turnMark = nil
        turnProblem = nil
        guard mark.stops == stops, mark.chat == chat, mark.entry <= entries.count else { return nil }
        if let problem { return .failed(problem) }
        guard holdsQueue || queued.isEmpty else { return nil }
        return .answered(entries[mark.entry...].last { $0.kind == .assistant }?.text ?? "")
    }

    /// Whether this chat is actively building on the main document rather than paused on a
    /// question for the person or solely waiting on side-by-side variation agents (which
    /// show their own working state on their Viewer slots).
    public var isBuildingDocument: Bool {
        isWorking
            && waitingQuestion == nil
            && !teams.contains { $0.mode == .variations && $0.isWorking }
    }
    /// Called when an answer ends, however it ends, and after each tool call: how an agent's
    /// run follows the conversation it owns.
    @ObservationIgnored var onIdle: (() -> Void)?
    @ObservationIgnored var onProgress: (() -> Void)?
    /// The teams of agents this chat started, oldest first.
    public private(set) var teams: [AgentTeam] = []
    @ObservationIgnored private var agentsMade = 0
    /// Counts presses of Stop, so work handed to agents before one knows it came.
    @ObservationIgnored private var stops = 0
    /// Counts answers that have ended, so a call left waiting on agents knows its answer has.
    @ObservationIgnored private var answersEnded = 0
    /// Whether a message says what is selected. An agent's does not: nobody is looking at
    /// its copy, and what its last batch left selected is not something anyone pointed at.
    @ObservationIgnored private var notesSelection = true
    /// Whether the model is given the tool for asking the person (`QuestionTool`). Off where
    /// nobody is there to answer: an agent on its copy, a run with no window.
    @ObservationIgnored public var asksQuestions = true
    /// The question the answer in progress is waiting on, if it is.
    public private(set) var waitingQuestion: AssistantQuestion.ID?
    /// The call that question answers.
    @ObservationIgnored private var questionCall: String?
    /// Agents whose variations were discarded when one was applied, with what to say to a
    /// call that still names one.
    @ObservationIgnored private var discarded: [AgentRun.ID: String] = [:]
    /// A variation applied that the model has not been told of yet.
    @ObservationIgnored private var appliedNote: AppliedNote?
    /// The variation whose applying the model was told of in the answer to a call it was
    /// waiting on, by its id.
    @ObservationIgnored private var toldOfApply: String?
    /// What the assistant is busy with, shown while it works.
    public private(set) var status = ""
    /// The model that is actually answering, once it has said so. This is how the
    /// Default choice gets a name.
    public private(set) var answeringModel: String?
    /// Messages sent while an answer was in progress, in the order they go out.
    public private(set) var queued: [Queued] = []
    /// How many pictures and videos are still being read.
    public private(set) var attaching = 0
    /// Something the composer should say, such as a file that could not be read.
    public var composerNotice: String?
    /// Current context window occupancy for this conversation, reported by the transport or
    /// estimated after a turn when a provider/local server omits token usage.
    public private(set) var contextUsage: ContextUsage?
    /// Whether the designer dismissed the high-context warning banner for this chat.
    public var dismissedContextWarning = false
    /// Character length of the system prompt sent when this chat connected, for fallback estimation.
    @ObservationIgnored private var connectedSystemPromptLength = 0
    /// A scene-first conversation gets reference sections on demand. Reset with the transport.
    private enum ReferenceState { case none, scenes, full }
    @ObservationIgnored private var referenceState: ReferenceState = .full
    /// The model the next conversation uses. Changing it starts a new conversation.
    public var model: Model = .standard {
        didSet { if model != oldValue, !followingSettings { newChat() } }
    }

    /// How hard the model thinks. Unlike the model, it can change in the middle of a
    /// conversation: it applies from the next message.
    public var effort: Effort = .standard {
        didSet {
            // Before the conversation has started, `start` carries it instead.
            guard effort != oldValue, transport != nil, starting == nil else { return }
            transport?.send(["type": "effort", "effort": effort == .standard ? NSNull() : effort.rawValue])
        }
    }

    /// Whether answers are asked for fast: the same model, quicker, at a premium (Claude's
    /// fast mode, OpenAI's Fast tier). Like the thinking level it can change mid-conversation.
    public var fast = false {
        didSet {
            guard fast != oldValue else { return }
            fastState = nil
            guard transport != nil, starting == nil else { return }
            transport?.send(["type": "fast", "on": fast])
        }
    }

    /// Whether the model may hand work to agents (`AgentTools`). On `ChatTransport` this can
    /// toggle mid-chat; on `ProcessTransport` it applies when a conversation starts.
    public var agents = false {
        didSet {
            guard agents != oldValue, transport != nil, starting == nil else { return }
            transport?.send(["type": "agents", "on": agents])
        }
    }
    /// Whether Multi-Agent subagents use medium effort when the lead is at high/xhigh/max,
    /// speeding up parallel ideation variations.
    public var fastWorkers = false
    /// How many variations the next message asks for: the app then tells the model to fan out
    /// to that many agents. Zero leaves it to the model. Used up by the message it goes with.
    public var variations = 0
    public var force3D = false
    /// Brief summary carried over when branching into a new chat (e.g., switching models),
    /// sent once with the first message and then cleared.
    @ObservationIgnored public var carriedContext: String?
    /// The person's message being answered, as it went: agents started in answer to it get
    /// it word for word, with what was attached and selected (`AgentTeam.Request`).
    @ObservationIgnored public internal(set) var request: AgentTeam.Request?

    /// What the line last said about fast answers: whether they are on, and why not.
    public private(set) var fastState: FastState?

    public struct FastState: Equatable {
        public var isOn: Bool
        /// Why not, in the line's own word: the Agent SDK's reason, `cooldown`, or `tier:<name>`.
        public var reason: String?
    }

    /// What to tell the person when fast answers were asked for and are not what they get.
    public var fastNotice: String? {
        guard fast else { return nil }
        switch model.provider {
        case .gemini: return "Gemini has no fast mode here, so it answers at its usual speed."
        case .openRouter: return "OpenRouter has no fast mode here, so it answers at its usual speed."
        case .openCode: return "OpenCode Go has no fast mode here, so it answers at its usual speed."
        case .local: return nil
        case .claude, .openAI: break
        }
        guard let state = fastState, !state.isOn else { return nil }
        switch state.reason {
        case "pending": return nil
        case "model_not_allowed": return "This model has no fast mode, so it answers at its usual speed. Opus and Fable have one."
        case "extra_usage_disabled": return "Fast mode is billed as extra usage, which is off for this Claude account."
        case "free": return "Fast mode is not part of this Claude plan."
        case "cooldown": return "Fast mode is resting after a rate limit. Answers come at the usual speed for now."
        case "network_error": return "Claude could not check fast mode, so it answers at its usual speed."
        case let reason? where reason.hasPrefix("tier:"):
            return "OpenAI answered at its usual speed, not fast."
        case let reason?: return "Fast mode is not available (\(reason.replacingOccurrences(of: "_", with: " "))), so answers come at the usual speed."
        case nil: return "Fast mode is not available, so answers come at the usual speed."
        }
    }

    @ObservationIgnored let store: DocumentStore
    /// Tests give a transport of their own; otherwise the model's provider says which.
    @ObservationIgnored private let makeTransport: (() -> AssistantTransport)?
    @ObservationIgnored private var transport: AssistantTransport?
    /// How the model's credentials stand now (`AssistantProvider.credentials`); tests give
    /// their own. Nil means the line never needs restarting for them.
    @ObservationIgnored private let credentials: (Model) -> String?
    /// What `credentials` said when the open line was made.
    @ObservationIgnored private var transportCredentials: String?
    /// The model the open line was started on. `followSettings` can move `model` off it while
    /// the line stays open; `connect` then replaces the line, so the model shown is the one
    /// that answers.
    @ObservationIgnored private var transportModel: Model?
    @ObservationIgnored private var starting: Task<Bool, Never>?
    /// Counts messages sent, so the end of one's setup never touches a later one's.
    @ObservationIgnored private var sends = 0
    /// Counts conversations, so work begun for an earlier one can tell it is stale.
    @ObservationIgnored private var chat = 0
    /// The document before the first edit of the answer in progress, and its undo steps.
    @ObservationIgnored private var turnBefore: PaperModel.Document?
    @ObservationIgnored private var turnSteps = 0
    /// How many operations or steps of the call being written have arrived so far.
    @ObservationIgnored private var itemsWritten = 0
    /// Batches being built as the model writes them, by the call's id. They share one
    /// store transaction, so all that is built from them is one undo step.
    @ObservationIgnored private var liveEdits: [String: AssistantToolbox.LiveEdit] = [:]
    @ObservationIgnored private var liveStart: PaperModel.Document?
    /// The refs this chat's batches gave. Each chat has its own, so a ref one chat made is
    /// never what another chat's batch means by the same word.
    @ObservationIgnored private var refs = AgentRefs()
    /// Whether another chat was building when this one began, and how many holds the store
    /// had seen then: together they say whether anyone else built while this one did.
    @ObservationIgnored private var sharedLive = false
    @ObservationIgnored private var liveHoldMark = 0
    /// Whether changes are applied while the model writes them, or only once the call arrives.
    @ObservationIgnored public var buildsLive = true
    /// Whether the harness prepends compact document state on Turn 1 and manual-edit deltas
    /// on follow-up turns so the model can skip redundant `get_document` round-trips.
    @ObservationIgnored public var includesDocumentContext = true
    /// Document snapshot at the end of the assistant's previous answer, for detecting manual edits.
    @ObservationIgnored private var lastAssistantDocument: PaperModel.Document?
    @ObservationIgnored private var sceneReview: SceneReview?
    @ObservationIgnored private var sentTurns = 0
    @ObservationIgnored private var timing = AssistantTiming()
    /// The clock timings are read from; tests set their own.
    @ObservationIgnored var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    /// Where the settings are read that say how the model's provider signs in (an account
    /// or a key); tests set their own.
    @ObservationIgnored var defaults: UserDefaults = .standard
    /// The chat, model and instructions last warmed up, so typing on does not ask again.
    @ObservationIgnored private var warmed: WarmKey?
    /// The warm-up being read, to give up if the chat is.
    @ObservationIgnored private var warming: Task<Void, Never>?
    /// When the thought being written began; nil when none is.
    @ObservationIgnored private var thoughtBegan: TimeInterval?
    /// Set by Stop: the queue then waits for the person instead of going out by itself.
    @ObservationIgnored private var holdsQueue = false
    /// Set while `followSettings` corrects the model, which keeps the conversation shown.
    @ObservationIgnored private var followingSettings = false
    /// Watches the settings, so a model the menu stopped offering is corrected at once.
    @ObservationIgnored private var settingsObserver: (any NSObjectProtocol)?

    public init(
        store: DocumentStore, model: Model = .standard,
        makeTransport: (() -> AssistantTransport)? = nil,
        credentials: ((Model) -> String?)? = nil
    ) {
        self.model = model
        self.store = store
        self.makeTransport = makeTransport
        // A test's own transport answers on no credentials unless the test says it does.
        self.credentials = credentials ?? (makeTransport == nil ? { AssistantProvider.credentials(for: $0) } : { _ in nil })
        settingsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.followSettings() }
        }
    }

    /// Puts the chat on a model its provider's menu offers (`AssistantSettings.offered`) when
    /// how that provider signs in changed: an id only Codex or Antigravity listed is not one
    /// the public API knows, nor the reverse. The conversation shown stays; the line, opened
    /// with the old sign-in, is replaced at the next message (`connect`), which says it starts
    /// over. That holds even if the sign-in is switched back before then: the line is replaced
    /// whenever the model shown is not the one it was started on. A line still open on the same
    /// sign-in keeps its model, as does an answer under way, and a session whose credentials
    /// are not tracked (a test's own transport).
    func followSettings() {
        guard !isWorking, let now = credentials(model) else { return }
        guard transport == nil || now != transportCredentials else { return }
        let offered = AssistantSettings.offered(model, defaults)
        guard offered != model else { return }
        followingSettings = true
        model = offered
        followingSettings = false
    }

    // MARK: Agents

    /// A conversation set as this one is (its model, how hard it thinks, how fast, the line
    /// it talks over), about another store: an agent's, on its copy of the document.
    func child(store: DocumentStore) -> AssistantSession {
        let workerModel: Model = fastWorkers && (model == .opus || model == .fable) ? .sonnet : model
        let session = AssistantSession(store: store, model: workerModel, makeTransport: makeTransport, credentials: credentials)
        if fastWorkers, [.high, .xhigh, .max].contains(effort) {
            session.effort = .medium
        } else {
            session.effort = effort
        }
        session.fast = fast
        session.defaults = defaults
        session.notesSelection = false
        // Nobody watches an agent's conversation, so nobody could answer.
        session.asksQuestions = false
        // AgentTeam injects the starting document context directly into the brief once.
        session.includesDocumentContext = false
        return session
    }

    /// Starts agents on copies of the document as it is now, one for each brief (at most
    /// `AgentTeam.most`), and shows them in the chat. They are on their way when this returns.
    @discardableResult
    public func startTeam(
        _ briefs: [AgentTeam.Brief], mode: AgentTeam.Mode = .variations, whenIdle: ((AgentTeam) -> Void)? = nil
    ) async -> AgentTeam {
        let team = makeTeam(briefs, mode: mode, whenIdle: whenIdle)
        await team.start()
        return team
    }

    /// Makes a team and shows it, without starting it: from here on Stop reaches it.
    private func makeTeam(
        _ briefs: [AgentTeam.Brief], mode: AgentTeam.Mode, whenIdle: ((AgentTeam) -> Void)?
    ) -> AgentTeam {
        let team = AgentTeam(parent: store, lead: self, briefs: briefs, mode: mode, firstNumber: agentsMade + 1)
        // Listening before any of them starts: they can all stop before the last has begun.
        if let whenIdle { team.onIdle = { [weak team] in team.map(whenIdle) } }
        agentsMade += team.runs.count
        teams.append(team)
        // A variation applied from elsewhere (an outside agent's, another chat's) settles
        // the document, and this chat's variations go.
        if mode == .variations {
            store.variationHolders[ObjectIdentifier(self)] = { [weak self] applied in
                guard let self else { return false }
                self.variationAppliedElsewhere(applied)
                return true
            }
        }
        let names = team.runs.count == 1 ? "1 agent" : "\(team.runs.count) agents"
        entries.append(Entry(kind: .agents, text: "Started \(names)", team: team))
        return team
    }

    /// A call that hands work to agents: starts it, and answers the call when they finish.
    private func delegate(_ name: String, input: [String: Any], call: String) {
        func refuse(_ text: String) {
            entries.append(Entry(kind: .problem, text: text))
            answer(call, AssistantToolResult(text: text, isError: true, summary: text))
        }
        let chat = self.chat
        if name == AgentTools.message {
            guard let id = input["id"] as? String, let (team, run) = agent(id) else {
                let id = input["id"] as? String ?? ""
                return refuse(discarded[id] ?? "There is no agent with the id \(id).")
            }
            guard run.state != .working else { return refuse("\(run.name) is still working.") }
            // Its part is a component of the document now, placed perhaps and cabled: what
            // the agent did next on its copy would not reach it.
            if let part = team.parts[run.id] {
                return refuse("\(run.name)'s part is already the component \"\(part)\" in the document. Change it there with edit_document (enter_component steps into a component), or start a new agent.")
            }
            let text = (input["message"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return refuse("message_agent needs a message.") }
            status = "\(run.name) is working…"
            let stops = self.stops
            let ended = answersEnded
            // Busy from now, not from when its message goes out: a second follow-up sent with
            // this one is refused instead of taking this one's answer.
            run.reserve()
            run.onIdle = { [weak self, weak team, weak run] in
                guard let self, let team, let run else { return }
                team.watch(run)
                guard chat == self.chat, ended == self.answersEnded else { return }
                // The person applied a variation while this one was being refined.
                if let chosen = team.chosenRun { return self.answer(call, self.appliedMeanwhile(team, chosen)) }
                if let other = team.supersededBy { return self.answer(call, self.discardedMeanwhile(other)) }
                // A part that could not be handed over before may be ready now.
                let parts = stops == self.stops ? self.handOver(team, [run]) : [:]
                self.answer(call, Self.report([run], parts: parts))
            }
            Task {
                // Stopped or closed since it was reserved: the call is answered, and the
                // follow-up must not go out after all.
                guard run.state == .working else { return }
                await team.message(run, text)
            }
            return
        }
        let briefs = (input["agents"] as? [[String: Any]] ?? []).compactMap { item -> AgentTeam.Brief? in
            let brief = (item["brief"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return brief.isEmpty ? nil : AgentTeam.Brief(name: item["name"] as? String ?? "", brief: brief)
        }
        guard !briefs.isEmpty else { return refuse("run_agents needs at least one agent with a brief.") }
        status = briefs.count == 1 ? "1 agent is working…" : "\(min(briefs.count, AgentTeam.most)) agents are working…"
        let stops = self.stops
        let ended = answersEnded
        var answered = false
        let finish = { [weak self] (team: AgentTeam) in
            guard let self, !answered else { return }
            answered = true
            team.onIdle = nil
            guard chat == self.chat, ended == self.answersEnded else { return }
            // The person applied one before the rest had finished: that is the answer.
            if let chosen = team.chosenRun { return self.answer(call, self.appliedMeanwhile(team, chosen)) }
            // Or one from elsewhere, which discarded all of these.
            if let other = team.supersededBy { return self.answer(call, self.discardedMeanwhile(other)) }
            // Stopped, nothing more goes into the document: what was built stays on the cards.
            let parts = stops == self.stops ? self.handOver(team, team.runs) : [:]
            var report = Self.report(team.runs, parts: parts)
            if briefs.count > team.runs.count {
                report.text += "\nOnly \(AgentTeam.most) agents work at once: the other briefs were not started."
            }
            self.answer(call, report)
        }
        let mode = AgentTeam.Mode(rawValue: input["mode"] as? String ?? "") ?? .variations
        // Made now, so a Stop that comes before the agents have begun still finds them.
        let team = makeTeam(briefs, mode: mode, whenIdle: finish)
        Task {
            await team.start()
            // None of them may ever have got going, as when no line could open.
            if !team.isWorking { finish(team) }
        }
    }

    /// What agents made, for the lead: each one's id, state and own account, then their
    /// pictures in the same order.
    /// Adds each finished agent's part to the document as a component, as one change of the
    /// answer in progress. What became of each, by the agent's id; empty for variations.
    private func handOver(_ team: AgentTeam, _ runs: [AgentRun]) -> [AgentRun.ID: String] {
        guard team.mode == .parts else { return [:] }
        var said: [AgentRun.ID: String] = [:]
        let before = store.fullDocument
        store.holdTransaction()
        for run in runs where run.state == .done {
            do {
                let name = try team.merge(run)
                said[run.id] = "Its part is now the component \"\(name)\" in the document: place it with insert_component."
            } catch {
                said[run.id] = "Its part was not added to the document: \(error.text)."
            }
        }
        store.releaseTransaction(AssistantToolbox(store: store).editName)
        if store.fullDocument != before {
            if turnBefore == nil { turnBefore = before }
            turnSteps += 1
        }
        return said
    }

    static func report(_ runs: [AgentRun], parts: [AgentRun.ID: String] = [:]) -> AssistantToolResult {
        var lines: [String] = []
        var images: [Data] = []
        for run in runs {
            var line = "\(run.id) \"\(run.name)\": \(run.state.rawValue)"
            if run.state == .failed, let problem = run.problem { line += " (\(problem))" }
            if !run.hasChanges { line += ", changed nothing" }
            if let picture = run.picture, run.hasChanges {
                images.append(picture)
                line += ". Picture \(images.count)."
            }
            if !run.summary.isEmpty { line += "\n  " + run.summary.replacingOccurrences(of: "\n", with: "\n  ") }
            if let part = parts[run.id] { line += "\n  " + part }
            lines.append(line)
        }
        let done = runs.count { $0.state == .done }
        let summary = runs.count == 1 ? "\(runs[0].name) \(runs[0].state == .done ? "finished" : runs[0].state.rawValue)"
            : "\(done) of \(runs.count) agents finished"
        return AssistantToolResult(text: lines.joined(separator: "\n"), images: images, isError: done == 0, summary: summary)
    }

    /// Puts an agent's prototype in place of the document, for the lead.
    private func adopt(_ input: [String: Any]) -> AssistantToolResult {
        guard let id = input["id"] as? String, let (team, run) = agent(id) else {
            let id = input["id"] as? String ?? ""
            let text = discarded[id] ?? "There is no agent with the id \(id)."
            return AssistantToolResult(text: text, isError: true, summary: text)
        }
        guard run.state != .working else {
            return AssistantToolResult(text: "\(run.name) is still working.", isError: true, summary: "\(run.name) is still working")
        }
        // Adopting replaces the whole document. What the person, or another chat, changed
        // since the agents took their copies would go with it, and nobody asked for that.
        guard !team.documentMoved else {
            let text = "The document has changed since the agents took their copies, so adopting \(run.name) would discard those changes. Do not adopt: tell the person, who can press Apply on its card if that is what they want."
            return AssistantToolResult(text: text, isError: true, summary: "Did not adopt \(run.name): the document has changed since")
        }
        let variations = team.mode == .variations
        team.apply(run, actionName: AssistantToolbox(store: store).editName, byLead: true)
        let rest = variations ? " The other variations are discarded: from here on there is only this document." : ""
        return AssistantToolResult(
            text: "The document is now \(run.id)'s prototype.\(rest) \(nowTheDocument)",
            summary: "Adopted \(run.name)"
        )
    }

    /// The document as it stands, for a model that knew another: its ids are new.
    private var nowTheDocument: String {
        let described = AssistantToolbox.json(AssistantToolbox(store: store).describe())
        return described.utf8.count <= 10_000
            ? "Its current state (new ids):\n\(described)"
            : "Read it with get_document before editing it: its ids are not the ones you knew."
    }

    // MARK: Settling on a variation

    /// A variation applied that the model has not been told of yet.
    private struct AppliedNote {
        /// Who applied what, as the note begins: "The person applied Calm (agent-2)".
        var applied: String
        /// The same, taken back: "The person applied Calm (agent-2) and then took it back with Undo".
        var undone: String
        /// What went with it: "The other variations … are discarded".
        var gone: String
        /// The document it replaced, and the one it made, with that one's revision.
        var before: PaperModel.Document
        var result: PaperModel.Document
        var resultRevision: Int
        /// What the model had last seen of the document before it was applied, from which
        /// the edits the designer made by hand are told if it is taken back.
        var baseline: PaperModel.Document?
    }

    /// One variation was applied, by the person or by the lead: it is the document now. The
    /// team's other agents, and every other team of variations of this chat, are gone, and
    /// nothing the model asks of them afterwards reaches them.
    func variationApplied(
        _ team: AgentTeam, _ run: AgentRun, others: [AgentRun], before: PaperModel.Document, byLead: Bool
    ) {
        let baseline = appliedNote?.baseline ?? lastAssistantDocument
        discarded[run.id] = "\(run.name) (\(run.id)) was applied: its prototype is the document now. Change the document itself with edit_document."
        let gone = "was discarded when \(run.name) (\(run.id)) was applied. That prototype is the document now, and the only one: work on it with edit_document."
        for other in others { discarded[other.id] = "\(other.name) (\(other.id)) \(gone)" }
        teams.removeAll { $0 === team }
        discardVariations(gone: gone, for: run.id, said: "\(run.name) (\(run.id)), a variation of another set, was applied")
        // The lead applied it itself, or was told in the answer to a call it was waiting on.
        let told = byLead || toldOfApply == run.id
        appliedNote = told ? nil : AppliedNote(
            applied: "The person applied \(run.name) (\(run.id))",
            undone: "The person applied \(run.name) (\(run.id)) and then took it back with Undo",
            gone: "The other variations and the document they began from are discarded, and their agents are gone.",
            before: before, result: store.fullDocument, resultRevision: store.documentRevision,
            baseline: baseline
        )
        toldOfApply = nil
        // What the document gained is the variation, not edits the designer made by hand.
        lastAssistantDocument = store.fullDocument
    }

    /// A variation of the same document from elsewhere (an outside agent's, another chat's)
    /// was applied: every team of variations of this chat goes, as when one of its own is.
    func variationAppliedElsewhere(_ applied: AppliedVariation) {
        guard teams.contains(where: { $0.mode == .variations }) else { return }
        let baseline = appliedNote?.baseline ?? lastAssistantDocument
        let what = "\"\(applied.name)\", a variation \(applied.maker) made"
        discardVariations(
            gone: "was discarded when \(what) was applied. That prototype is the document now, and the only one: work on it with edit_document.",
            for: applied.id, said: "\(what), was applied"
        )
        let told = toldOfApply == applied.id
        appliedNote = told ? nil : AppliedNote(
            applied: "\(what), was applied in place of your variations",
            undone: "\(what), was applied in place of your variations and then taken back with Undo",
            gone: "Your variations are discarded, and their agents are gone.",
            before: applied.before, result: applied.result, resultRevision: applied.resultRevision,
            baseline: baseline
        )
        toldOfApply = nil
        lastAssistantDocument = store.fullDocument
    }

    /// Lets go of every team of variations left, once another variation was applied. A call
    /// still waiting on one is answered with what was applied (`discardedMeanwhile`).
    private func discardVariations(gone: String, for id: String, said: String) {
        for old in teams where old.mode == .variations {
            for other in old.runs { discarded[other.id] = "\(other.name) (\(other.id)) \(gone)" }
            old.discard(for: id, said: said)
        }
        teams.removeAll { $0.mode == .variations }
    }

    /// What a call still waiting on a team's agents is answered once the person has applied one.
    private func appliedMeanwhile(_ team: AgentTeam, _ run: AgentRun) -> AssistantToolResult {
        toldOfApply = run.id
        return AssistantToolResult(
            text: "The person applied \(run.name) (\(run.id)) without waiting for the rest. Its prototype is the document now; the other variations and the document they began from are discarded, and their agents are gone. Everything from here on is about this document only. \(nowTheDocument)",
            summary: "The person applied \(run.name)"
        )
    }

    /// What a call still waiting on a team's agents is answered when a variation from
    /// elsewhere was applied and discarded them all.
    private func discardedMeanwhile(_ other: (id: String, said: String)) -> AssistantToolResult {
        toldOfApply = other.id
        return AssistantToolResult(
            text: "While these agents worked, \(other.said): its prototype is the document now. These variations are discarded and their agents are gone. Everything from here on is about this document only. \(nowTheDocument)",
            summary: "Variations discarded: another was applied"
        )
    }

    /// The note that tells the model which variation was applied: with the next message, or
    /// with the next result it gets if it is in the middle of an answer. Said as the document
    /// stands now, which may have moved on since.
    private func takeAppliedNote() -> String? {
        guard let note = appliedNote else { return nil }
        appliedNote = nil
        // Still exactly what applying made.
        if store.documentRevision == note.resultRevision || store.fullDocument == note.result {
            lastAssistantDocument = store.fullDocument
            return "[\(note.applied): its prototype is the document now. \(note.gone) Everything from here on is about this document only: do not offer the others again or start new variations unless asked. \(nowTheDocument)]"
        }
        // Applied and then undone: the document is the one the variations began from again,
        // and what the designer did by hand before is told from where the model last saw it.
        if store.fullDocument == note.before {
            lastAssistantDocument = note.baseline
            return "[\(note.undone): the document is as it was before the variations. \(note.gone) Work on this document only.]"
        }
        // Undone and edited, or edited on top of it: which, the undo history does not say.
        lastAssistantDocument = store.fullDocument
        return "[\(note.applied) earlier, and the document has changed since: it may have been undone, or edited. \(note.gone) Call get_document before editing: the ids you knew may be gone.]"
    }

    /// Adds the note of a variation applied, if one is waiting, to what the model is sent as
    /// a call's result, so a model in the middle of an answer does not go on with ids that
    /// are gone.
    private func withAppliedNote(_ text: String, _ note: String?) -> String {
        guard let note else { return text }
        return text + "\n\n" + note
    }

    // MARK: Questions

    static let asking = "Waiting for your answer…"

    /// Shows what the model asks and leaves its call waiting for the person.
    private func ask(_ input: [String: Any], call: String) {
        guard asksQuestions else { return sendResult(call, QuestionTool.nobody) }
        // Stop or Steer was pressed and the answer is winding down: nobody is waiting to be
        // asked, and the status must still say it is stopping, which a second Stop relies on.
        guard status != Self.stopping, status != Self.redirecting else {
            return sendResult(call, "Stopped by the user.", isError: true)
        }
        guard waitingQuestion == nil else {
            return sendResult(call, "A question is already waiting for the person. Ask everything in one ask_user call.", isError: true)
        }
        let question: AssistantQuestion
        do {
            question = try AssistantQuestion.parse(input)
        } catch {
            return sendResult(call, error.text, isError: true)
        }
        entries.append(Entry(kind: .question, text: question.items.map(\.question).joined(separator: "\n"), question: question))
        waitingQuestion = question.id
        questionCall = call
        timing.enter(.asking, at: now())
        status = Self.asking
        onTurnEnded?(.asking(question.items.first?.question ?? ""))
    }

    /// The person's answers to the question that is waiting, one for each thing asked, in
    /// order. The model's answer goes on from them. `attached` is what the person pointed at
    /// or attached with an answer they typed: its note and its pictures go back with it.
    public func answer(_ id: AssistantQuestion.ID, _ answers: [String], attached: AssistantMessage? = nil) {
        guard let (index, question) = waiting(id) else { return }
        let said = question.items.indices.map { item -> String in
            let answer = item < answers.count ? answers[item].trimmingCharacters(in: .whitespacesAndNewlines) : ""
            return answer.isEmpty ? "No answer: decide for yourself" : answer
        }
        settle(index, .answered(said), question.result(said), attached: attached)
    }

    /// What the person typed while a question with several parts waited: one reply to them
    /// all, sent once rather than copied as the answer to each.
    func reply(_ id: AssistantQuestion.ID, _ text: String, attached: AssistantMessage? = nil) {
        guard let (index, _) = waiting(id) else { return }
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        settle(index, .replied(text), AssistantQuestion.reply(text), attached: attached)
    }

    /// The entry of the question `id`, if it is the one waiting.
    private func waiting(_ id: AssistantQuestion.ID) -> (Int, AssistantQuestion)? {
        guard waitingQuestion == id, questionCall != nil,
              let index = entries.lastIndex(where: { $0.question?.id == id }),
              let question = entries[index].question else { return nil }
        return (index, question)
    }

    /// Answers the waiting call with what the person said, and with what went with it: the
    /// note on what they attached, each picture's label (a video's stills carry their times
    /// there, as in a message), and a variation applied while the question waited, which the
    /// model would otherwise not hear of.
    private func settle(_ index: Int, _ state: AssistantQuestion.State, _ text: String, attached: AssistantMessage?) {
        guard let call = questionCall else { return }
        entries[index].question?.state = state
        waitingQuestion = nil
        questionCall = nil
        var lines = [text]
        let note = attached?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !note.isEmpty { lines.append(note) }
        lines += attached?.pictures.map(\.label) ?? []
        if let applied = takeAppliedNote() { lines.append(applied) }
        sendResult(call, lines.joined(separator: "\n"), images: attached?.pictures.map(\.data) ?? [])
    }

    /// The question that is waiting, as it was asked.
    public var openQuestion: AssistantQuestion? {
        guard let id = waitingQuestion else { return nil }
        return entries.last { $0.question?.id == id }?.question
    }

    /// The answer the question was part of is over: nothing is waiting on it any more. The
    /// line answers the call itself when it is stopped.
    private func dismissQuestion() {
        guard let id = waitingQuestion else { return }
        waitingQuestion = nil
        questionCall = nil
        if let index = entries.lastIndex(where: { $0.question?.id == id }) { entries[index].question?.state = .dismissed }
    }

    private func sendResult(_ call: String, _ text: String, isError: Bool = false, images: [Data] = []) {
        var result: [String: Any] = ["type": "tool_result", "id": call, "text": text, "isError": isError]
        if !images.isEmpty {
            result["images"] = images.map { $0.base64EncodedString() }
            result["imageMediaTypes"] = images.map(AssistantToolResult.mediaType(for:))
        }
        transport?.send(result)
        // A call refused while a question still waits leaves the answer waiting on the person.
        guard waitingQuestion == nil else {
            timing.enter(.asking, at: now())
            return
        }
        timing.enter(.waiting, at: now())
        if isWorking, status != Self.stopping, status != Self.redirecting { status = "Working…" }
    }

    @ObservationIgnored private var recording: Task<Void, Never>?

    private func cancelRecording() {
        recording?.cancel()
        recording = nil
    }

    private func record(_ input: [String: Any], call: String) {
        guard recording == nil else {
            answer(call, AssistantToolResult(text: "Wait for the current recording.", isError: true, summary: "Already recording"), symbol: "video")
            return
        }
        let reviewing = input["review"] != nil
        status = reviewing ? "Reviewing recording…" : "Recording prototype…"
        let latest = entries.last { $0.clip != nil }?.clip
        let plan = withOwnRefs { Result { () throws -> AssistantRecording? in
            if reviewing { return nil }
            return try AssistantRecording(store: store, input: input)
        } }
        recording = Task { [weak self] in
            do {
                let result: AssistantToolResult
                let clip: AssistantClip?
                if let capture = try plan.get() {
                    (result, clip) = try await capture.run()
                } else if let latest {
                    result = try await latest.review(input)
                    clip = nil
                } else {
                    throw AssistantToolbox.Problem("Record the prototype first. This chat has no recording to review.")
                }
                guard let self, !Task.isCancelled else { return }
                // Bound disk use. Older actions still have their last frame.
                if clip != nil {
                    let older = entries.indices.filter { entries[$0].clip != nil }.dropLast(2)
                    for index in older { entries[index].clip = nil }
                }
                recording = nil
                answer(call, result, symbol: "video", picture: result.images.last, clip: clip)
                onProgress?()
            } catch {
                guard let self, !Task.isCancelled else { return }
                recording = nil
                let reason = (error as? AssistantToolbox.Problem)?.message ?? error.localizedDescription
                answer(call, AssistantToolResult(text: reason, isError: true, summary: "Could not record · \(reason)"), symbol: "video")
            }
        }
    }

    /// Answers a call the line is waiting on.
    private func answer(_ call: String, _ result: AssistantToolResult, symbol: String = "person.2",
                        picture: Data? = nil, clip: AssistantClip? = nil) {
        if !result.isError || entries.last?.text != result.summary {
            entries.append(Entry(kind: result.isError ? .problem : .action, text: result.summary, symbol: symbol,
                                 picture: picture, clip: clip))
        }
        let text = withAppliedNote(result.text, isWorking ? takeAppliedNote() : nil)
        sendResult(call, text, isError: result.isError, images: result.images)
    }

    /// The agent the lead or the person means by an id such as `agent-2`.
    func agent(_ id: String) -> (team: AgentTeam, run: AgentRun)? {
        for team in teams.reversed() {
            if let run = team.run(id) { return (team, run) }
        }
        return nil
    }

    // MARK: Talking

    /// Sends what the person typed, with what they pointed at (by default everything held in
    /// `store.assistantReferences`, which is then emptied). While an answer is in progress
    /// the message waits its turn. Returns once it is on its way; the answer arrives later.
    public func send(_ text: String, references: [AssistantReference]? = nil) async {
        if enqueue(text, references: references) { await sendNext() }
    }

    /// The part of `send` that waits for nothing: the message is in `queued` (or has
    /// answered the open question) when this returns. True when `sendNext` is to follow.
    /// For a caller that counts what waits, which `send` would only tell once it had begun.
    func enqueue(_ text: String, references: [AssistantReference]? = nil, fromPhone: Bool = false) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let attached = references ?? store.assistantReferences
        guard !trimmed.isEmpty else { return false }
        // A question is waiting: what is typed is the answer to it, not a new message. What
        // was attached goes with the answer, and is used up by it as by a message.
        if let question = openQuestion {
            if references == nil { store.assistantReferences = [] }
            composerNotice = nil
            let with = attached.isEmpty ? nil : AssistantMessage.make("", references: attached, selection: false, store: store)
            // One question takes it as its answer; several take it once, as a reply to them all.
            if question.items.count == 1 {
                answer(question.id, [trimmed], attached: with)
            } else {
                reply(question.id, trimmed, attached: with)
            }
            return false
        }
        if references == nil { store.assistantReferences = [] }
        composerNotice = nil
        queued.append(Queued(
            text: trimmed, references: attached, chips: attached.compactMap { $0.chip(in: store) },
            variations: agents ? min(max(variations, 0), AgentTeam.most) : 0, force3D: !fromPhone && force3D
        ))
        variations = 0
        if !fromPhone { force3D = false }
        holdsQueue = false
        return true
    }

    /// Mid-flight steering: interrupts the current answer (keeping live edits built so far)
    /// and immediately sends the designer's course correction as the next turn.
    public func steer(_ text: String, references: [AssistantReference]? = nil) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if !isWorking {
            await send(trimmed, references: references)
            return
        }
        let attached = references ?? store.assistantReferences
        if references == nil { store.assistantReferences = [] }
        composerNotice = nil
        let item = Queued(
            text: trimmed, references: attached, chips: attached.compactMap { $0.chip(in: store) },
            variations: agents ? min(max(variations, 0), AgentTeam.most) : 0, force3D: force3D
        )
        variations = 0
        force3D = false
        queued.insert(item, at: 0)
        // Stop in-flight work, but keep holdsQueue = false so the steering message dispatches
        // immediately as soon as the interrupted turn settles.
        stop()
        holdsQueue = false
        if !isWorking {
            await sendNext()
        } else {
            status = Self.redirecting
        }
    }

    /// Sends the first waiting message, if nothing is being answered.
    public func sendNext() async {
        guard !isWorking, !queued.isEmpty else { return }
        // Before the line is opened: a model Settings no longer offers is not sent.
        followSettings()
        let next = queued.removeFirst()
        holdsQueue = false
        // Written now, so it names what is selected and the current document state as the message goes out.
        var contextParts: [String] = []
        if let carried = carriedContext, !carried.isEmpty {
            contextParts.append(carried)
            carriedContext = nil
        }
        if let applied = takeAppliedNote() { contextParts.append(applied) }
        if includesDocumentContext,
           let docContext = AssistantMessage.documentContext(store: store, previous: lastAssistantDocument, isFirstTurn: sentTurns == 0) {
            contextParts.append(docContext)
        }
        let direction = SceneDirection.direction(for: next.text, forced: next.force3D, store: store)
        if next.force3D {
            contextParts.append("[The designer selected 3D for this message. Use Tango’s editable Scene tools and preserve unrelated views.]")
        }
        sceneReview = direction.map { _ in SceneReview() }
        if let direction {
            contextParts.append(direction.note)
            if !agents && store.document.screen.children.isEmpty {
                contextParts.append(AssistantPrompt.sceneCreation)
            }
        }
        let combinedContext = contextParts.isEmpty ? nil : contextParts.joined(separator: "\n")
        let message = AssistantMessage.make(
            next.text, references: next.references, selection: notesSelection, documentContext: combinedContext, store: store
        )
        if let sceneReview, message.pictures.count == 1 {
            sceneReview.reference = SceneDiagnostics.metrics(message.pictures[0].data)
        }
        request = AgentTeam.Request(
            text: next.text, references: next.references,
            selection: notesSelection ? AssistantMessage.selectionNote(of: store) : ""
        )
        request?.force3D = next.force3D
        // Baseline for manual-edit deltas starts from what this turn saw, so if the turn is
        // stopped or steered before `done`, prior designer edits are not reported twice.
        lastAssistantDocument = store.fullDocument
        sentTurns += 1
        turnMark = (entries.count, stops, chat)
        turnProblem = nil
        entries.append(Entry(kind: .user, text: next.text, chips: next.chips))
        isWorking = true
        onTurnStarted?()
        status = waitingStatus
        timing = AssistantTiming(waitingFor: model.provider.waitName)
        timing.enter(.waiting, at: now())
        turnBefore = nil
        turnSteps = 0
        let chat = self.chat
        sends &+= 1
        let send = sends
        guard await connect() else {
            // A new chat may have begun, and be working, while this one was still starting;
            // or, stopped while starting, a message sent since is on its way.
            if chat == self.chat, send == sends {
                isWorking = false
                status = ""
            }
            return
        }
        guard chat == self.chat, send == sends else { return }
        var text = next.variations > 1 ? AgentTools.directive(variations: next.variations) + "\n" + message.text : message.text
        if referenceState != .full {
            let guide: String
            if direction == nil || agents {
                guide = AssistantPrompt.reference(
                    registry: store.registry, components: store.fullDocument.components,
                    compact: model.provider == .local && AssistantSettings.localCompact(),
                    asking: asksQuestions ? QuestionTool.prompt : AssistantPrompt.plainAsking, recording: true
                )
                referenceState = .full
            } else if referenceState == .none {
                guide = AssistantPrompt.scenes
                referenceState = .scenes
            } else {
                guide = ""
            }
            if !guide.isEmpty {
                text = "[Tango reference for this request]\n" + guide + "\n[End reference]\n" + text
                connectedSystemPromptLength += guide.count
            }
        }
        var sent: [String: Any] = ["type": "user", "text": text]
        if !message.pictures.isEmpty {
            sent["images"] = message.pictures.map {
                ["label": $0.label, "data": $0.data.base64EncodedString(), "mediaType": "image/jpeg"]
            }
        }
        transport?.send(sent)
    }

    /// Takes a waiting message back out of the queue.
    public func unqueue(_ id: Queued.ID) {
        queued.removeAll { $0.id == id }
    }

    /// Reads pictures and videos and holds them for the next message.
    public func attach(_ urls: [URL]) async {
        for url in urls {
            guard AssistantMediaLoader.canLoad(url) else {
                composerNotice = "\(url.lastPathComponent) is not a picture or a video."
                continue
            }
            attaching += 1
            defer { attaching -= 1 }
            do {
                let media = try await AssistantMediaLoader.load(url)
                store.assistantReferences.append(AssistantReference(.media(media)))
            } catch {
                composerNotice = error.localizedDescription
            }
        }
    }

    /// Holds a picture, such as one pasted or dropped, for the next message.
    public func attach(_ image: NSImage, name: String = "Pasted picture") {
        guard let media = AssistantMediaLoader.picture(image, name: name) else {
            composerNotice = "That picture could not be read."
            return
        }
        store.assistantReferences.append(AssistantReference(.media(media)))
    }

    /// Stops the answer in progress.
    public func stop() {
        cancelRecording()
        stops &+= 1
        endThought()
        dismissQuestion()
        for team in teams { team.stopAll() }
        guard isWorking else { return }
        holdsQueue = true
        if starting != nil {
            // Still finding Node or installing: nothing has gone to the model yet, and the
            // message waiting for the line must not go once it opens.
            starting?.cancel()
            starting = nil
            transport?.onMessage = nil
            transport?.onClose = nil
            transport?.stop()
            transport = nil
            isWorking = false
            status = ""
            return
        }
        // Asked twice: the model did not stop when asked, so the line is closed. The
        // transcript stays; the next message opens a new line.
        if status == Self.stopping {
            settleLive()
            lastAssistantDocument = store.fullDocument
            transport?.onMessage = nil
            transport?.onClose = nil
            transport?.stop()
            transport = nil
            isWorking = false
            status = ""
            return
        }
        lastAssistantDocument = store.fullDocument
        transport?.send(["type": "interrupt"])
        status = Self.stopping
    }

    static let stopping = "Stopping…"
    static let redirecting = "Redirecting…"


    /// Closes the line to the model and stops what it was doing, keeping the transcript: the
    /// window closed. A message sent afterwards opens a new line, which starts the
    /// conversation over with the model.
    public func close() {
        for team in teams { team.close() }
        endThought()
        coolDown()
        chat += 1
        starting?.cancel()
        starting = nil
        settleLive()
        lastAssistantDocument = store.fullDocument
        transport?.onMessage = nil
        transport?.onClose = nil
        transport?.stop()
        transport = nil
        if isWorking {
            isWorking = false
            status = ""
        }
    }

    /// Only the line is stopped here. A batch still being built is settled by `close` or
    /// `newChat`, which everything that lets a chat go calls first: settling ends an undo
    /// step, which must not happen at whatever moment the last reference is let go.
    isolated deinit {
        if let settingsObserver { NotificationCenter.default.removeObserver(settingsObserver) }
        warming?.cancel()
        stopLine()
    }

    /// Whether a batch is being built, holding the store's transaction open.
    var isBuilding: Bool { liveStart != nil || !liveEdits.isEmpty }

    /// Stops the line to the model and nothing else: no batch is settled and no undo step
    /// ends. For letting a chat go when `close` was not called first.
    func stopLine() {
        cancelRecording()
        for team in teams { team.close() }
        starting?.cancel()
        starting = nil
        transport?.onMessage = nil
        transport?.onClose = nil
        transport?.stop()
        transport = nil
    }

    /// Whether this session talks over direct HTTP (`ChatTransport`), where tools can toggle mid-chat.
    var supportsDynamicTools: Bool {
        if let transport { return transport is ChatTransport }
        return !AssistantSettings.usesAccount(model.provider, defaults)
    }

    /// Compact summary of the last few turns, carried into a branched chat when switching
    /// models or enabling Multi-Agent so the designer never loses context.
    func conversationSummary(maxTurns: Int = 4) -> String? {
        let relevant = entries.filter { $0.kind == .user || $0.kind == .assistant }.suffix(maxTurns * 2)
        guard !relevant.isEmpty else { return nil }
        let lines = relevant.map { entry -> String in
            let speaker = entry.kind == .user ? "Designer" : "Assistant"
            let clean = entry.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let clipped = clean.count > 240 ? String(clean.prefix(240)) + "…" : clean
            return "- \(speaker): \(clipped)"
        }
        return "[Context carried over from the previous chat:\n" + lines.joined(separator: "\n") + "]"
    }

    /// Forgets the conversation. The document keeps every change made so far.
    public func newChat() {
        for team in teams { team.close() }
        teams = []
        discarded = [:]
        appliedNote = nil
        toldOfApply = nil
        waitingQuestion = nil
        questionCall = nil
        thoughtBegan = nil
        coolDown()
        chat += 1
        starting?.cancel()
        starting = nil
        settleLive()
        lastAssistantDocument = store.fullDocument
        transport?.onMessage = nil
        transport?.onClose = nil
        transport?.stop()
        transport = nil
        entries = []
        queued = []
        isWorking = false
        status = ""
        answeringModel = nil
        fastState = nil
        contextUsage = nil
        dismissedContextWarning = false
        connectedSystemPromptLength = 0
        turnBefore = nil
        turnSteps = 0
        lastAssistantDocument = nil
        sentTurns = 0
        sceneReview = nil
        force3D = false
    }

    // MARK: Taking an answer back

    /// Whether an answer's changes can be undone from the chat: only while the document is
    /// still exactly as that answer left it.
    public func canUndo(_ entry: Entry) -> Bool {
        guard let changes = entry.changes, !isWorking, store.undoManager?.canUndo == true else { return false }
        if let revision = changes.afterRevision, store.documentRevision == revision { return true }
        return store.fullDocument == changes.after
    }

    public func canRedo(_ entry: Entry) -> Bool {
        guard let changes = entry.changes, !isWorking, store.undoManager?.canRedo == true else { return false }
        if let revision = changes.afterRevision, store.documentRevision == revision { return false }
        return store.fullDocument == changes.before
    }

    /// Undoes everything one answer changed, a step at a time until the document is as it was.
    public func undoChanges(_ entry: Entry) {
        guard canUndo(entry), let changes = entry.changes, let manager = store.undoManager else { return }
        var steps = 0
        while store.fullDocument != changes.before, steps < changes.steps, manager.canUndo {
            manager.undo()
            steps += 1
        }
    }

    public func redoChanges(_ entry: Entry) {
        guard canRedo(entry), let changes = entry.changes, let manager = store.undoManager else { return }
        var steps = 0
        while store.fullDocument != changes.after, steps < changes.steps, manager.canRedo {
            manager.redo()
            steps += 1
        }
    }

    // MARK: The line to the model

    /// The instructions a chat starts with. A warm-up must send exactly these, or the server
    /// has read the wrong start.
    private func systemPrompt(agents: Bool) -> String {
        AssistantPrompt.system(
            registry: store.registry, components: store.fullDocument.components, agents: agents,
            compact: model.provider == .local && AssistantSettings.localCompact(), questions: asksQuestions
        )
    }

    /// While the person types the first message to a local model, has the server read the
    /// instructions, which is most of the wait for its first word. Once per chat and set of
    /// instructions; after the first message the server already has them.
    public func warmUp() {
        guard model.provider == .local, transport == nil, starting == nil, !isWorking, entries.isEmpty else { return }
        // Asked on every keystroke, so what the instructions are made from is compared
        // before they are written out.
        let key = WarmKey(
            chat: chat, model: model.id, agents: agents, compact: AssistantSettings.localCompact(),
            components: store.fullDocument.components, library: store.registry.library.count
        )
        guard warmed != key else { return }
        warmed = key
        warming?.cancel()
        let line = makeTransport?() ?? AssistantProvider.transport(for: model)
        warming = line.warm(systemPrompt: systemPrompt(agents: agents), agents: agents, questions: asksQuestions)
    }

    /// Gives up a warm-up still running, when its chat, model or window is let go, so the
    /// server is not kept reading instructions no one will send.
    private func coolDown() {
        warming?.cancel()
        warming = nil
        warmed = nil
    }

    /// What a chat's instructions are made from, to warm them once.
    struct WarmKey: Equatable {
        var chat: Int
        var model: String
        var agents: Bool
        var compact: Bool
        var components: [ComponentDefinition]
        var library: Int
    }

    private func connect() async -> Bool {
        if transport != nil, starting == nil {
            guard credentials(model) != transportCredentials || model != transportModel else { return true }
            // Settings changed how the provider signs in since the line opened (and with it,
            // perhaps, the model `followSettings` shows): the program holds what it started
            // with, so it is replaced, and the model shown starts the conversation over.
            transport?.onMessage = nil
            transport?.onClose = nil
            transport?.stop()
            transport = nil
            entries.insert(
                Entry(kind: .notice, text: "\(model.provider.name)'s sign-in changed in Settings, so it starts this conversation over."),
                at: max(entries.count - 1, 0)
            )
        }
        if let starting { return await starting.value }
        let transport = makeTransport?() ?? AssistantProvider.transport(for: model)
        self.transport = transport
        transportCredentials = credentials(model)
        transportModel = model
        transport.onMessage = { [weak self] message in self?.receive(message) }
        transport.onClose = { [weak self, weak transport] problem in
            guard let self, self.transport === transport else { return }
            self.transport = nil
            self.settleLive()
            self.lastAssistantDocument = self.store.fullDocument
            // The program's own error came first: its exit code adds nothing to it.
            let onlyTheExit = problem?.hasPrefix("The agent stopped (code") == true && self.entries.last?.kind == .problem
            if let problem, !onlyTheExit { self.report(problem) }
            if self.isWorking, problem == nil { self.report("The agent stopped before it finished.") }
            self.isWorking = false
            self.status = ""
        }
        let leads = agents
        // A transport keeps this prompt across turns. Art direction travels with each message.
        let deferred = !leads && sceneReview != nil && store.document.screen.children.isEmpty
        referenceState = deferred ? .none : .full
        let prompt = deferred
            ? AssistantPrompt.introduction(agents: leads, questions: asksQuestions) + "\n" +
                (asksQuestions ? QuestionTool.prompt : AssistantPrompt.plainAsking)
            : systemPrompt(agents: leads)
        connectedSystemPromptLength = prompt.count
        let model = self.model.rawValue
        let task = Task { [weak self] in
            do {
                try await transport.start { message in
                    self?.status = message
                }
                guard !Task.isCancelled, let self, self.transport === transport else { return false }
                var start: [String: Any] = ["type": "start", "systemPrompt": prompt]
                if !model.isEmpty { start["model"] = model }
                // Read now, not when connecting began: it may have been changed meanwhile.
                if self.effort != .standard { start["effort"] = self.effort.rawValue }
                if self.fast { start["fast"] = true }
                if leads { start["agents"] = true }
                if self.asksQuestions { start["questions"] = true }
                transport.send(start)
                self.status = self.waitingStatus
                return true
            } catch {
                guard let self, self.transport === transport else { return false }
                self.transport = nil
                self.report(error.localizedDescription)
                return false
            }
        }
        starting = task
        let connected = await task.value
        if starting == task { starting = nil }
        return connected
    }

    @ObservationIgnored private var sceneWork: Task<Void, Never>?
    @ObservationIgnored private var waitingForScene: [[String: Any]] = []

    private func receive(_ message: [String: Any]) {
        if sceneWork != nil {
            waitingForScene.append(message)
            return
        }
        guard message["type"] as? String == "tool_call", let id = message["id"] as? String,
              let name = message["name"] as? String, let input = message["input"] as? [String: Any],
              let plan = ScenePreparation.Plan.work(name, input) else {
            process(message)
            return
        }
        endThought()
        timing.enter(name == "view_prototype" || name == "inspect_prototype" || AssistantToolbox.diagnosticNames.contains(name) ? .looking : .applying, at: now())
        guard status != Self.stopping, status != Self.redirecting else {
            transport?.send(["type": "tool_result", "id": id, "text": "Scene work interrupted.", "isError": true])
            return
        }
        let stopped = stops, scope = store.scope
        sceneWork = Task { [weak self] in
            let prepared = await plan.prepare()
            guard let self, !Task.isCancelled else { return }
            if stopped != self.stops || scope != self.store.scope {
                self.settleLive()
                self.transport?.send(["type": "tool_result", "id": id, "text": "Scene edit interrupted or editing scope changed.", "isError": true])
            } else {
                var toolbox = AssistantToolbox(store: self.store)
                toolbox.preparation = prepared
                var reply = self.performTool(name, input: input, message: message, toolbox: toolbox)
                if self.stops == stopped { await reply.result.finishShots() }
                guard !Task.isCancelled else { return }
                if self.stops == stopped {
                    self.finishTool(reply.result, name: name, id: id, appliedSince: reply.note, stepSummary: reply.summary)
                } else {
                    self.transport?.send(["type": "tool_result", "id": id, "text": "Scene preview interrupted.", "isError": true])
                }
            }
            self.sceneWork = nil
            let queued = self.waitingForScene
            self.waitingForScene.removeAll()
            for next in queued { self.receive(next) }
        }
    }

    private func process(_ message: [String: Any]) {
        switch message["type"] as? String {
        case "text":
            guard let delta = message["delta"] as? String else { return }
            endThought()
            timing.enter(.answering, at: now())
            if let last = entries.indices.last, entries[last].kind == .assistant {
                entries[last].text += delta
            } else if !delta.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                entries.append(Entry(kind: .assistant, text: delta))
            }
            status = ""
        case "thinking":
            timing.enter(.thinking, at: now())
            // Asked to stop: a second Stop closes the line only while this still says so.
            if status != Self.stopping { status = "Thinking…" }
        case "thought":
            // Thoughts that arrive after Stop are not shown: the answer is being given up.
            guard status != Self.stopping, let delta = message["delta"] as? String, !delta.isEmpty else { return }
            if thoughtBegan != nil, let last = entries.indices.last, entries[last].kind == .thought {
                entries[last].text += delta
            } else {
                // A thought starts once it has words: blank lines before it are not one.
                guard !delta.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                endThought()
                thoughtBegan = now()
                entries.append(Entry(kind: .thought, text: String(delta.drop { $0.isNewline })))
            }
            timing.enter(.thinking, at: now())
            status = "Thinking…"
        case "tool_start":
            endThought()
            // The call is being written: say so now rather than when it is finished.
            let name = message["name"] as? String ?? ""
            timing.enter(name == "edit_document" ? .writingChanges : .planning, at: now())
            itemsWritten = 0
            status = AssistantProgress.starting(name)
            if name == "edit_document", buildsLive, let useId = message["useId"] as? String { beginLive(useId) }
        case "tool_item":
            guard let item = message["item"] as? [String: Any] else { return }
            itemsWritten += 1
            let toolbox = AssistantToolbox(store: store)
            let live = (message["useId"] as? String).flatMap { liveEdits[$0] }
            status = withOwnRefs {
                // Built as it is written, so the person watches the prototype take shape.
                if let live {
                    // Keep this operation and its dependants in order for the
                    // completed call, where preparation can suspend safely.
                    if ScenePreparation.Plan([item]) != nil { live.defersSceneWork = true }
                    if !live.defersSceneWork { toolbox.apply(item, to: live) }
                }
                return AssistantProgress.line(
                    tool: message["name"] as? String ?? "", item: item, count: itemsWritten,
                    resolve: { toolbox.name(for: $0, in: live) }
                )
            }
        case "tool_abandoned":
            // A call the model wrote that never arrived: what was built from it goes.
            guard let useId = message["useId"] as? String, let live = liveEdits.removeValue(forKey: useId) else { return }
            // Going back to where it began would also take what another chat built meanwhile.
            if liveEdits.isEmpty, !othersBuilding { store.restore(live.startingSnapshot) }
            closeLiveTransaction()
        case "tool_call":
            guard let id = message["id"] as? String, let name = message["name"] as? String else { return }
            // A line that sends calls whole, with no start, ends the thought here.
            endThought()
            let input = message["input"] as? [String: Any] ?? [:]
            timing.enter(["view_prototype", "interact_prototype", "record_prototype"].contains(name) ? .looking : .applying, at: now())
            if name == "record_prototype" {
                record(input, call: id)
                return
            }
            // A question is answered when the person has answered it.
            if name == QuestionTool.name {
                ask(input, call: id)
                return
            }
            // Work handed to agents is answered when they have finished, not now.
            if agents, name == AgentTools.run || name == AgentTools.message {
                timing.enter(.agents, at: now())
                delegate(name, input: input, call: id)
                return
            }
            let reply = performTool(name, input: input, message: message, toolbox: AssistantToolbox(store: store))
            finishTool(reply.result, name: name, id: id, appliedSince: reply.note, stepSummary: reply.summary)
        case "model":
            answeringModel = (message["model"] as? String).map(Model.name(of:))
        case "fast":
            fastState = FastState(isOn: message["state"] as? String == "on", reason: message["reason"] as? String)
        case "usage":
            let openRouter = AssistantSettings.openRouterModels(defaults)
            if let parsed = AssistantContextWindow.parse(
                message,
                model: model,
                answeringModel: answeringModel,
                previousLimit: contextUsage?.limit,
                openRouterModels: openRouter
            ) {
                contextUsage = parsed
            }
        case "error":
            report(message["message"] as? String ?? "Something went wrong.")
        case "done":
            endThought()
            settleLive()
            isWorking = false
            finishedAnswers += 1
            status = ""
            // When the transport did not report exact token usage (for example a local server),
            // compute a clearly labeled fallback estimate so the context ring remains informative.
            if contextUsage == nil || contextUsage?.isEstimated == true {
                let estimated = AssistantContextWindow.estimate(
                    systemPromptLength: connectedSystemPromptLength,
                    entries: entries
                )
                let limit = AssistantContextWindow.limit(
                    for: model,
                    answeringModel: answeringModel,
                    openRouterModels: AssistantSettings.openRouterModels(defaults)
                )
                contextUsage = ContextUsage(used: estimated, limit: limit, isEstimated: true)
            }
            if let before = turnBefore, before != store.fullDocument {
                let summary = editSummary(from: before)
                entries.append(Entry(
                    kind: .changes, text: turnSteps == 1 ? "Changed the prototype" : "Changed the prototype in \(turnSteps) steps",
                    changes: Changes(
                        steps: turnSteps, before: before, after: store.fullDocument,
                        afterRevision: store.documentRevision, summary: summary
                    )
                ))
            }
            if let took = timing.finish(at: now()), let last = entries.indices.last,
               [.changes, .assistant].contains(entries[last].kind) {
                entries[last].timing = took
            }
            timing = AssistantTiming(waitingFor: model.provider.waitName)
            turnBefore = nil
            turnSteps = 0
            lastAssistantDocument = store.fullDocument
            if !holdsQueue, !queued.isEmpty { Task { await sendNext() } }
        default:
            break
        }
    }

    private func performTool(_ name: String, input: [String: Any], message: [String: Any], toolbox: AssistantToolbox)
        -> (result: AssistantToolResult, note: String?, summary: EditSummary?) {
        // A variation applied while this answer went on is told with this call's result.
        // Taken before the call runs, so it speaks of the document the call found.
        let appliedSince = takeAppliedNote()
        var toolbox = toolbox
        toolbox.sceneReview = sceneReview
        let result: AssistantToolResult
        var stepSummary: EditSummary?
        if name == "edit_document", let useId = message["useId"] as? String,
           let live = liveEdits.removeValue(forKey: useId) {
            let stepBefore = live.startingSnapshot.wholeDocument
            result = withOwnRefs {
                finishLive(live, toolbox: toolbox, operations: input["operations"] as? [[String: Any]] ?? [], preview: input["preview"])
            }
            if !result.isError, stepBefore != store.fullDocument {
                stepSummary = editSummary(from: stepBefore)
            }
            lastAssistantDocument = store.fullDocument
        } else if name == "undo" || name == "redo" {
            // Undo and redo must run outside `holdTransaction()` / `releaseTransaction()`:
            // wrapping them in a transaction would register a new "Assistant Edit" step on
            // release, clearing the redo stack and scrambling Cmd-Z history.
            settleLive()
            result = withOwnRefs { toolbox.call(name, input: input) }
            if let before = turnBefore, store.fullDocument == before {
                turnBefore = nil
                turnSteps = 0
            }
            lastAssistantDocument = store.fullDocument
        } else {
            let before = store.fullDocument
            // Held like a batch built as it streams, so a chat building meanwhile
            // knows this one changed the document too.
            store.holdTransaction()
            result = agents && name == AgentTools.adopt
                ? adopt(input) : withOwnRefs { toolbox.call(name, input: input) }
            store.releaseTransaction(AssistantToolbox(store: store).editName)
            if store.fullDocument != before {
                if turnBefore == nil { turnBefore = before }
                turnSteps += 1
                if !result.isError { stepSummary = editSummary(from: before) }
            }
            lastAssistantDocument = store.fullDocument
        }
        return (result, appliedSince, stepSummary)
    }

    private func finishTool(_ result: AssistantToolResult, name: String, id: String, appliedSince: String?, stepSummary: EditSummary?) {
        // Reading is not worth a line of its own every time; changes are.
        if name != "get_document" || entries.last?.text != result.summary {
            entries.append(Entry(
                kind: result.isError ? .problem : .action, text: result.summary,
                symbol: Self.symbol(of: name), picture: result.images.last,
                editSummary: stepSummary
            ))
        }
        var answer: [String: Any] = [
            "type": "tool_result", "id": id, "text": withAppliedNote(result.text, appliedSince), "isError": result.isError,
        ]
        if !result.images.isEmpty {
            answer["images"] = result.images.map { $0.base64EncodedString() }
            answer["imageMediaTypes"] = result.images.map(AssistantToolResult.mediaType(for:))
        }
        transport?.send(answer)
        timing.enter(.waiting, at: now())
        status = "Working…"
        onProgress?()
    }

    // MARK: Thoughts

    /// What is said before the first word. A model on this Mac reads the whole request
    /// before it can think, which is most of the wait.
    var waitingStatus: String {
        model.provider == .local ? "Reading the request…" : "Thinking…"
    }

    /// Closes the thought being written, if one is, with how long it took.
    private func endThought() {
        guard let began = thoughtBegan else { return }
        thoughtBegan = nil
        guard let index = entries.lastIndex(where: { $0.kind == .thought }) else { return }
        entries[index].text = entries[index].text.trimmingCharacters(in: .whitespacesAndNewlines)
        entries[index].seconds = max(0, now() - began)
    }

    // MARK: Building as the model writes

    private func beginLive(_ useId: String) {
        let toolbox = AssistantToolbox(store: store)
        let live = toolbox.beginEdit()
        if liveStart == nil {
            if turnBefore == nil { turnBefore = store.fullDocument }
            liveStart = store.fullDocument
            sharedLive = store.transactionHolders > 0
            store.holdTransaction()
            liveHoldMark = store.holdsBegun
        }
        liveEdits[useId] = live
    }

    /// The call arrived whole. What streamed was built already; anything the stream missed
    /// is applied now. If the call is not what streamed, the batch is built again from it.
    private func finishLive(
        _ live: AssistantToolbox.LiveEdit, toolbox: AssistantToolbox, operations: [[String: Any]], preview: Any? = nil
    ) -> AssistantToolResult {
        let built = live.operations
        // While another chat builds too, building again from the start would take its work
        // with it, so what streamed stands and only what follows it is added.
        let matches = othersBuilding || operations.count >= built.count
            && zip(built, operations).allSatisfy { NSDictionary(dictionary: $0).isEqual(to: $1) }
        var result: AssistantToolResult
        if matches {
            for operation in operations.dropFirst(built.count) { toolbox.apply(operation, to: live) }
            result = toolbox.finishEdit(live)
        } else {
            store.restore(live.startingSnapshot)
            let fresh = toolbox.beginEdit()
            for operation in operations { toolbox.apply(operation, to: fresh) }
            result = toolbox.finishEdit(fresh)
        }
        closeLiveTransaction()
        if let preview, !result.isError {
            result = toolbox.attachingPreview(preview, to: result)
        }
        return result
    }

    /// Ends the answer's live building: what was built stays (Stop keeps it), laid out, as
    /// one undo step.
    private func settleLive() {
        let toolbox = AssistantToolbox(store: store)
        withOwnRefs {
            for live in liveEdits.values where !live.operations.isEmpty { _ = toolbox.finishEdit(live) }
        }
        liveEdits = [:]
        closeLiveTransaction()
        lastAssistantDocument = store.fullDocument
    }

    /// Whether another chat has built in the document while this one was building: then
    /// going back to where this one began would take that chat's work too.
    private var othersBuilding: Bool {
        guard liveStart != nil else { return store.transactionHolders > 0 }
        return sharedLive || store.holdsBegun != liveHoldMark || store.transactionHolders > 1
    }

    /// Runs the toolbox with this chat's refs in place of whatever the store holds, so
    /// chats (and outside agents) never read each other's refs.
    private func withOwnRefs<T>(_ body: () -> T) -> T {
        let shared = store.agentRefs
        store.agentRefs = refs
        defer {
            refs = store.agentRefs
            store.agentRefs = shared
        }
        return body()
    }

    private func closeLiveTransaction() {
        guard liveEdits.isEmpty, let start = liveStart else { return }
        liveStart = nil
        store.releaseTransaction(AssistantToolbox(store: store).editName)
        if store.fullDocument != start { turnSteps += 1 }
    }

    static func symbol(of tool: String) -> String {
        switch tool {
        case "get_document", "inspect_prototype": "doc.text.magnifyingglass"
        case "view_prototype": "eye"
        case "interact_prototype": "hand.tap"
        case "undo": "arrow.uturn.backward"
        case "redo": "arrow.uturn.forward"
        default: "wand.and.stars"
        }
    }

    /// Whether what went wrong is the model's provider refusing who is asking: signed out
    /// (Claude Code, Codex, Antigravity or OpenCode), or a key it does not take
    /// (`authentication_error`, `invalid x-api-key`, a 401). A program that is not installed
    /// is not, nor an OpenCode account without Go: signing in cannot help those.
    static func isSignInProblem(_ problem: String) -> Bool {
        let lowered = problem.lowercased()
        if lowered.contains("was not found on this mac") { return false }
        if lowered.contains("no opencode go subscription") { return false }
        let phrases = [
            "auth login", "/login", "authenticate", "authentication_error", "authentication required",
            "invalid api key", "invalid x-api-key", "not logged in", "not signed in on this mac", "unauthorized",
            // Codex, signed out, asks for its own sign-in.
            "codex login",
        ]
        if phrases.contains(where: { lowered.contains($0) }) { return true }
        // A 401 status, not any number with 401 in it.
        return lowered.firstMatch(of: /(^|[^0-9])401([^0-9]|$)/) != nil
    }

    /// What the chat says when the program a provider answers through is signed out.
    static func signedOutText(for provider: AssistantProvider) -> String {
        switch provider {
        case .claude:
            return "Claude is not signed in on this Mac. Sign in with your Claude account, then send your message again."
        default:
            let program = provider.accountProgram ?? provider.name
            let account = (provider.accountName ?? "\(provider.name) Account").replacingOccurrences(of: " Account", with: " account")
            return "\(program) is not signed in on this Mac. Sign in with your \(account), then send your message again."
        }
    }

    /// The button a sign-in entry offers, naming the program it opens.
    static func signInTitle(for provider: AssistantProvider) -> String {
        switch provider {
        case .openAI: "Sign In to Codex…"
        case .gemini: "Sign In to Antigravity…"
        case .openCode: "Sign In to OpenCode…"
        default: "Sign In to Claude…"
        }
    }

    /// The sign-in button for this chat's model.
    var signInTitle: String { Self.signInTitle(for: model.provider) }

    private func report(_ problem: String) {
        endThought()
        let signedOut = Self.isSignInProblem(problem)
        // A problem comes from the line that is open or was just closed, so what it was opened
        // with says whose refusal it is, not how Settings stand now. `transportCredentials`
        // outlives the line for that (`onClose` and a failed start clear `transport` first);
        // a session whose credentials are not tracked reads the setting.
        let onAccount: Bool = if let opened = transportCredentials {
            opened == "account"
        } else {
            model.provider.hasAccountSignIn && AssistantSettings.usesAccount(model.provider, defaults)
        }
        let shown: Entry = if signedOut, model.provider == .claude, !onAccount {
            Entry(kind: .problem, text: "Claude refused the API key. Check it in Settings (Command-comma).")
        } else if signedOut, onAccount {
            Entry(kind: .signIn, text: Self.signedOutText(for: model.provider))
        } else {
            // OpenAI's and Gemini's keys refused say so already (`AIService.problem`).
            Entry(kind: .problem, text: problem)
        }
        // The first problem is what the answer ended on; the line's exit after it adds nothing.
        if turnMark != nil, turnProblem == nil { turnProblem = shown.text }
        entries.append(shown)
        if signedOut, model.provider == .claude, !onAccount {
            // The line was opened with that key: the next message opens one with whatever
            // key is saved by then.
            settleLive()
            transport?.onMessage = nil
            transport?.onClose = nil
            transport?.stop()
            transport = nil
            isWorking = false
            status = ""
        }
    }

    // MARK: Signing in

    /// How the program a provider answers through is signed in to from Terminal: the
    /// program's name, the arguments that sign in, and what to run by hand when it is not
    /// installed. Antigravity has no sign-in command: `agy` started with nothing asks how to
    /// sign in (Google's docs, antigravity.google/docs/install).
    static func signInCommand(for provider: AssistantProvider) -> (program: String, arguments: [String], byHand: String) {
        switch provider {
        case .openAI:
            ("codex", ["login"], "Install Codex, then run `codex login` in Terminal to sign in with your ChatGPT account.")
        case .gemini:
            ("agy", [], "Install Antigravity's command line program, then run `agy` in Terminal and sign in with your Google account.")
        case .openCode:
            ("opencode", ["auth", "login"], "Install OpenCode, then run `opencode auth login` in Terminal to sign in with your OpenCode account.")
        default:
            ("claude", ["auth", "login"], "Run `claude auth login` in Terminal to sign in.")
        }
    }

    /// What to run in Terminal to see what a provider's program says of its sign-in, when
    /// Tango could not tell. agy has no such command: started with nothing, it asks how to
    /// sign in.
    static func statusCommand(for provider: AssistantProvider) -> String {
        switch provider {
        case .openAI: "codex login status"
        case .gemini: "agy"
        case .openCode: "opencode auth list"
        default: "claude auth status"
        }
    }

    /// Opens Terminal on the sign-in of the program the model's provider answers through
    /// (Claude Code, Codex or Antigravity), which finishes in the browser.
    public func signIn() {
        let provider = model.provider
        let byHand = Self.signInCommand(for: provider).byHand
        Task {
            guard let launch = await Self.signInLaunch(for: provider) else {
                entries.append(Entry(kind: .problem, text: byHand))
                return
            }
            do {
                try Self.openSignIn(launch)
            } catch {
                entries.append(Entry(kind: .problem, text: byHand))
                return
            }
            // The next message starts fresh, so it picks up the new login.
            let kept = entries, waiting = queued
            newChat()
            queued = waiting
            entries = kept + [Entry(kind: .notice, text: "Finish signing in in Terminal and your browser, then send your message again.")]
        }
    }

    /// What Terminal runs to sign a provider's program in, found as Settings' check finds it:
    /// Claude Code the agent's SDK installed or the person did (`WelcomeAIStatus.findClaude`),
    /// and Codex, `agy` or `opencode` on the PATH or where their installers put them. Nil when the
    /// program is not on this Mac. Settings' Sign In button runs the same.
    static func signInLaunch(for provider: AssistantProvider) async -> (program: URL, arguments: [String], script: String)? {
        let command = signInCommand(for: provider)
        let found = provider == .openAI || provider == .gemini || provider == .openCode
            ? await ProcessTransport.findProgram(command.program)
            : await WelcomeAIStatus.findClaude()
        guard let program = found else { return nil }
        // Installed with npm, the program is a script Node runs, and a Terminal script may
        // not have the PATH the person's shell sets up: it is started with the one found.
        let environment = ProcessTransport.programEnvironment(program, node: try? await ProcessTransport.findNode())
        return (
            URL(fileURLWithPath: "/usr/bin/env"),
            ["PATH=\(environment["PATH"] ?? "/usr/bin:/bin")", program.path] + command.arguments,
            "Sign In to \(provider == .claude ? "Claude" : provider.accountProgram ?? provider.name).command"
        )
    }

    /// Writes the sign-in into a Terminal script in the app's Assistant folder and opens it.
    static func openSignIn(_ launch: (program: URL, arguments: [String], script: String)) throws {
        let text = ProcessTransport.signInScript(program: launch.program, arguments: launch.arguments)
        let script = try writeSignInScript(text, named: launch.script, in: ProcessTransport.directory)
        NSWorkspace.shared.open(script)
    }

    /// Writes a Terminal script named `name` into `directory`, made first if need be (only
    /// Claude's sidecar install makes the app's Assistant folder, so a Mac that has used only
    /// Codex or Antigravity has none), and makes it runnable.
    static func writeSignInScript(_ text: String, named name: String, in directory: URL) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let script = directory.appendingPathComponent(name)
        try text.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return script
    }
}
