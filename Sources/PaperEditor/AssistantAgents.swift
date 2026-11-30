import AppKit
import Foundation
import Observation
import PaperModel

/// One agent of a team: a conversation of its own with the same model, building on a
/// private copy of the document. Nothing it does reaches the open document until its work
/// is applied.
@Observable
public final class AgentRun: Identifiable {
    public enum State: String, Equatable {
        case working, done, failed, stopped
    }

    /// What the lead and the person call it: `agent-1`, counted through the chat.
    public let id: String
    public let name: String
    /// What it was asked to build, in the lead's words.
    public let brief: String
    /// Its copy of the document, with no window and no undo.
    @ObservationIgnored public let store: DocumentStore
    public let session: AssistantSession
    public private(set) var state = State.working
    /// The prototype as its copy shows it now.
    public private(set) var picture: Data?
    @ObservationIgnored private var pictured: PaperModel.Document?
    @ObservationIgnored private var wasStopped = false
    /// Called when it stops working, however that came about.
    @ObservationIgnored var onIdle: (() -> Void)?

    init(id: String, name: String, brief: String, store: DocumentStore, session: AssistantSession) {
        self.id = id
        self.name = name
        self.brief = brief
        self.store = store
        self.session = session
        session.onProgress = { [weak self] in self?.takePicture() }
        session.onIdle = { [weak self] in self?.settle() }
        takePicture()
    }

    /// What it last said: its own account of what it built.
    public var summary: String {
        session.entries.last { $0.kind == .assistant }?.text ?? ""
    }

    /// What went wrong, when it failed.
    public var problem: String? {
        session.entries.last { $0.kind == .problem || $0.kind == .signIn }?.text
    }

    /// Whether its copy differs from the document the team began with.
    public private(set) var hasChanges = false

    func send(_ text: String) async {
        wasStopped = false
        state = .working
        await session.send(text, references: [])
        // The line never opened: nothing will say it stopped.
        if !session.isWorking, state == .working { settle() }
    }

    public func stop() {
        guard state == .working else { return }
        wasStopped = true
        session.stop()
        // Asked twice, a line that has not stopped is closed.
        if session.isWorking { session.stop() }
        if state == .working { settle() }
    }

    func close() {
        session.onIdle = nil
        session.onProgress = nil
        if state == .working { state = .stopped }
        session.close()
    }

    private func settle() {
        takePicture()
        let last = session.entries.last { $0.kind != .changes && $0.kind != .action }
        if wasStopped {
            state = .stopped
        } else if last?.kind == .problem || last?.kind == .signIn {
            state = .failed
        } else {
            state = .done
        }
        onIdle?()
    }

    private func takePicture() {
        let document = store.runtimeDocument
        guard document != pictured else { return }
        hasChanges = pictured != nil
        pictured = document
        picture = ViewerSnapshot.png(of: document, assets: store.assets, registry: store.registry)
    }
}

/// The agents one request fanned out to, each on its own copy of the document as it was
/// when they began. Their work is compared, and one of them applied, or opened beside.
@Observable
public final class AgentTeam: Identifiable, Equatable {
    public struct Brief: Equatable {
        public var name: String
        public var brief: String

        public init(name: String, brief: String) {
            self.name = name
            self.brief = brief
        }
    }

    /// What the agents are for.
    public enum Mode: String, Equatable {
        /// Each makes its own version of the whole prototype; one is chosen.
        case variations
        /// Each builds one piece, which comes back as a component for the lead to place.
        case parts
    }

    public let mode: Mode
    /// The component each agent's part became in the open document, by the agent's id.
    public private(set) var parts: [AgentRun.ID: String] = [:]

    /// How many agents work at once, in one team.
    public static let most = 6

    public let id = UUID()
    public private(set) var runs: [AgentRun] = []
    /// The run whose work was put into the open document, if any.
    public private(set) var applied: AgentRun.ID?
    @ObservationIgnored let parent: DocumentStore
    /// The open document when the team began.
    @ObservationIgnored let base: PaperModel.Document
    /// Called each time every run has stopped working.
    @ObservationIgnored var onIdle: (() -> Void)?

    public static func == (a: AgentTeam, b: AgentTeam) -> Bool { a === b }

    /// Makes the agents, each with a copy of `parent` as it is now and a conversation set as
    /// `lead` is (its model, how hard it thinks, how fast). Briefs past `most` are left out.
    init(parent: DocumentStore, lead: AssistantSession, briefs: [Brief], mode: Mode = .variations, firstNumber: Int = 1) {
        self.mode = mode
        self.parent = parent
        base = parent.fullDocument
        runs = briefs.prefix(Self.most).enumerated().map { index, brief in
            let store = parent.privateCopy()
            return AgentRun(
                id: "agent-\(firstNumber + index)", name: brief.name.isEmpty ? "Agent \(firstNumber + index)" : brief.name,
                brief: brief.brief, store: store, session: lead.child(store: store)
            )
        }
        for run in runs { watch(run) }
    }

    /// Follows a run, so the team says when the last of them has stopped.
    func watch(_ run: AgentRun) {
        run.onIdle = { [weak self] in
            guard let self, !self.isWorking else { return }
            self.onIdle?()
        }
    }

    public var isWorking: Bool { runs.contains { $0.state == .working } }

    public func run(_ id: AgentRun.ID) -> AgentRun? { runs.first { $0.id == id } }

    /// Whether the open document has changed since the agents took their copies.
    public var documentMoved: Bool { parent.fullDocument != base && applied == nil }

    /// Sends every agent its brief. Returns once they are on their way.
    func start() async {
        let count = runs.count
        // Each line opens beside the others: none waits for another's setup.
        let mode = self.mode
        let sends = runs.map { run in
            Task { await run.send(Self.message(for: run.brief, among: count, part: mode == .parts ? run.name : nil)) }
        }
        for send in sends { await send.value }
    }

    /// A follow-up to one agent, which goes on from where its copy stands.
    func message(_ run: AgentRun, _ text: String) async {
        await run.send(text)
    }

    public func stopAll() {
        for run in runs { run.stop() }
    }

    /// Lets go of every agent's line. Their copies and pictures stay.
    func close() {
        onIdle = nil
        for run in runs { run.close() }
    }

    /// What an agent is told: its brief, and that it works alone on a copy.
    static func message(for brief: String, among count: Int, part: String? = nil) -> String {
        let opening = """
            You are one of \(count) agents working at the same time, each on a private copy of this prototype. \
            Nobody can answer questions while you work, so decide for yourself and build it whole. \
            Look at the prototype when you are done and fix what is off.
            """
        guard let part else {
            return """
                \(opening) \
                End with two or three sentences on what you built and how it differs from the starting point.

                Your brief:
                \(brief)
                """
        }
        return """
            \(opening)

            You build one part of a larger prototype; the other agents build the other parts. \
            Build yours as one view named "\(part)", added directly to the screen, with every \
            view of it nested inside and its patches working. Leave everything that was already \
            there as it is. When you finish, that view is lifted out as a component named \
            "\(part)" and handed to the lead, which places it: a cable from your part to \
            anything outside it becomes a port the component publishes, so publish what the \
            lead will need to drive it or to hear from it. \
            End with two or three sentences on what you built and the ports it publishes.

            Your brief:
            \(brief)
            """
    }

    // MARK: Parts

    /// Why an agent's part could not be handed over.
    struct MergeProblem: Error, Equatable {
        var text: String
    }

    /// Lifts what an agent added to its copy out as a component and adds that component to
    /// the open document, with the components and files it is made of. Returns its name
    /// there. The open document's views are not touched: the lead places the component.
    @discardableResult
    func merge(_ run: AgentRun) throws(MergeProblem) -> String {
        if let name = parts[run.id] { return name }
        let copy = run.store
        while copy.scope != nil { copy.exitComponent() }
        // What it added: the views that are new, under a view that was there before.
        let known = Set(base.screen.flattened.map(\.id))
        var added: [LayerID: [LayerID]] = [:]
        func walk(_ layer: Layer) {
            for child in layer.children {
                if known.contains(child.id) { walk(child) } else { added[layer.id, default: []].append(child.id) }
            }
        }
        walk(copy.fullDocument.screen)
        guard let chosen = added.max(by: { $0.value.count < $1.value.count })?.value else {
            throw MergeProblem(text: "it added no view")
        }
        copy.selectedLayers = Set(chosen)
        guard let id = copy.createComponentFromSelection(named: run.name), var definition = copy.fullDocument.component(id) else {
            throw MergeProblem(text: "what it added is not something a component can hold (a screen cannot go inside one)")
        }
        // The components it is made of that the open document does not have yet.
        var inner: [ComponentDefinition] = []
        var wanted = definition.root.flattened.compactMap { $0.component?.id }
        while let next = wanted.popLast() {
            guard parent.fullDocument.component(next) == nil, !inner.contains(where: { $0.id == next }),
                  let found = copy.fullDocument.component(next) else { continue }
            inner.append(found)
            wanted += found.root.flattened.compactMap { $0.component?.id }
        }
        definition.name = parent.uniqueComponentName(run.name)
        var assets = parent.assets
        for (name, data) in copy.assets where assets[name] == nil { assets[name] = data }
        if assets.count != parent.assets.count { parent.assets = assets }
        let all = inner + [definition]
        parent.apply("Add Agent’s Component") { $0.components.append(contentsOf: all) }
        parts[run.id] = definition.name
        return definition.name
    }

    // MARK: Taking an agent's work

    /// Puts an agent's document in place of the open one, as one undo step (or as part of a
    /// transaction already open, such as the lead's answer).
    public func apply(_ run: AgentRun, actionName: String = "Apply Agent’s Work") {
        parent.transaction(actionName) {
            parent.restore(run.store.snapshot, actionName: actionName)
        }
        applied = run.id
    }

    /// Opens an agent's document as a new untitled document, as the gallery opens an example.
    public func open(_ run: AgentRun) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Agent-\(UUID().uuidString.prefix(8))")
        let name = run.name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        let url = folder.appendingPathComponent("\(name).\(DocumentPackage.fileExtension)")
        defer { try? FileManager.default.removeItem(at: folder) }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try run.store.package.write(to: url)
            _ = try NSDocumentController.shared.duplicateDocument(withContentsOf: url, copying: false, displayName: run.name)
        } catch {
            NSApp.presentError(error)
        }
    }
}

/// What the lead of a chat is given when it may hand work to agents: three tools, and how
/// to use them. Only the built-in assistant has them; outside agents (the MCP server) do not.
enum AgentTools {
    static let run = "run_agents"
    static let message = "message_agent"
    static let adopt = "adopt_agent"
    static let names: Set<String> = [run, message, adopt]

    static let tools: [(name: String, description: String, parameters: Any)] = [
        (
            run,
            "Start up to \(AgentTeam.most) agents that work at the same time, each on a private copy of the prototype as it is now. Returns when all have finished, with each agent's id, what it says it built, and a picture of its prototype. The person sees a card for each while it works.",
            [
                "type": "object",
                "properties": [
                    "agents": [
                        "type": "array",
                        "description": "One for each agent, at most \(AgentTeam.most).",
                        "items": [
                            "type": "object",
                            "properties": [
                                "name": ["type": "string", "description": "Two or three words the person will know it by, such as \"Bold Editorial\"."],
                                "brief": ["type": "string", "description": "Everything this agent needs: it sees the prototype but none of this conversation."],
                            ],
                            "required": ["name", "brief"],
                        ] as [String: Any],
                    ] as [String: Any],
                    "mode": [
                        "type": "string", "enum": ["variations", "parts"],
                        "description": "variations (the default): each agent makes its own version of the whole prototype, to choose between. parts: each agent builds one piece, named by its `name`, which comes back as a component in the document for you to place with insert_component.",
                    ] as [String: Any],
                ],
                "required": ["agents"],
            ] as [String: Any]
        ),
        (
            message,
            "Send one agent a follow-up, such as a refinement of what it built. It goes on from its own copy. Returns when it has finished, with what it says and a new picture.",
            [
                "type": "object",
                "properties": [
                    "id": ["type": "string", "description": "The agent's id, such as agent-2."],
                    "message": ["type": "string"],
                ],
                "required": ["id", "message"],
            ] as [String: Any]
        ),
        (
            adopt,
            "Put one agent's prototype in place of the person's document, as part of this answer's undo step.",
            [
                "type": "object",
                "properties": ["id": ["type": "string", "description": "The agent's id, such as agent-2."]],
                "required": ["id"],
            ] as [String: Any]
        ),
    ]

    /// What the lead is told about them, as a section of its instructions.
    static let prompt = """
        # Agents

        Multi-Agent is on: you can hand work to agents. An agent is another instance of you \
        with the same tools for building, working at the same time as the others on a private \
        copy of the prototype as it is at that moment. Nothing an agent builds reaches the \
        person's document unless you adopt it or they press Apply on its card. This costs the \
        person more, and they chose it, so use it where it helps and build small things yourself.

        - `run_agents` when the person asks for several takes, options, variations or \
        directions; when a request is open enough that seeing alternatives side by side would \
        help them choose (a new screen, a restyle, a different interaction); or to try several \
        ways of solving something hard and keep the one that works. Not for a specific change \
        with one obvious answer.
        - Briefs differ on purpose. Give each agent a direction of its own (layout, hierarchy, \
        color and type, motion, how it responds to touch), not the same request reworded. A \
        brief stands alone: say what to build, what to keep as it is, and what would make it \
        good. Name each agent by its direction.
        - `run_agents` with `mode: "parts"` splits one large build: when what is asked for has \
        several pieces that stand on their own (a player bar, a chart, a card stack, a tab \
        bar), give each to an agent. Each piece comes back as a component in the document, \
        named as you named its agent; you then place each with `insert_component` and cable \
        the ports they publish. Say in each brief the size it should be, the look they share \
        (colors, type, corner radii), and which values it must take in or give out, so the \
        pieces fit. Build the screen they go on yourself, before or after. Not worth it for \
        fewer than three pieces or for pieces that depend on each other's insides.
        - Agents start from the document as it is when you call `run_agents`, so make any \
        edits they all share first. Do not edit the document while they work.
        - When they finish, look at the pictures. `message_agent` sends one a follow-up, to fix \
        what is off or push a promising take further; several of these can be asked for at once.
        - Unless the person asked you to choose, do not adopt: say in a line each how the takes \
        differ and which you would pick and why, and let them apply one from its card. \
        `adopt_agent` when they asked you to pick the best, or told you which. After adopting \
        you can go on editing the document yourself.
        """

    /// What the app writes before a message when the person asked for a number of variations.
    static func directive(variations: Int) -> String {
        "[The person asked for \(variations) variations of this: call run_agents with \(variations) agents, each taking the request in a different direction.]"
    }
}
