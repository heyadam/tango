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
    /// Its copy as it was handed over, which is what it has changed or not.
    @ObservationIgnored private let started: PaperModel.Document
    @ObservationIgnored private var wasStopped = false
    /// Its line was let go with its chat: nothing more is sent to it.
    @ObservationIgnored private var isClosed = false
    /// Throttles sidebar thumbnail updates while working so 6 parallel agents do not
    /// continuously re-render headless snapshots on the main thread.
    @ObservationIgnored private var lastPictureAt: TimeInterval = 0
    @ObservationIgnored private var pendingPicture: Task<Void, Never>?
    /// Called when it stops working, however that came about.
    @ObservationIgnored var onIdle: (() -> Void)?

    init(
        id: String, name: String, brief: String, store: DocumentStore, session: AssistantSession,
        initialPicture: Data? = nil
    ) {
        self.id = id
        self.name = name
        self.brief = brief
        self.store = store
        self.session = session
        started = store.fullDocument
        session.onProgress = { [weak self] in self?.schedulePicture() }
        session.onIdle = { [weak self] in self?.settle() }
        if let initialPicture {
            pictured = store.runtimeDocument
            picture = initialPicture
        } else {
            takePicture()
        }
    }

    /// What it last said: its own account of what it built.
    /// Only of its latest answer: one that ended without a word says nothing, not what an
    /// earlier answer said.
    public var summary: String {
        let entries = session.entries
        let asked = entries.lastIndex { $0.kind == .user } ?? entries.startIndex
        return entries[asked...].last { $0.kind == .assistant }?.text ?? ""
    }

    /// What went wrong, when it failed.
    public var problem: String? {
        session.entries.last { $0.kind == .problem || $0.kind == .signIn }?.text
    }

    /// Whether its copy differs from the document the team began with.
    public private(set) var hasChanges = false

    /// Marks it busy before its message goes out, so nothing else is sent to it meanwhile.
    func reserve() {
        wasStopped = false
        state = .working
    }

    /// Sends it a message, with what the person attached to theirs when it is its first.
    func send(_ text: String, references: [AssistantReference] = []) async {
        guard !isClosed else { return }
        wasStopped = false
        state = .working
        await session.send(text, references: references)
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
        isClosed = true
        pendingPicture?.cancel()
        pendingPicture = nil
        session.onIdle = nil
        session.onProgress = nil
        if state == .working { state = .stopped }
        session.close()
    }

    private func settle() {
        pendingPicture?.cancel()
        pendingPicture = nil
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

    /// Updates the card thumbnail at most every 0.75 s while the agent is still working.
    private func schedulePicture() {
        hasChanges = store.fullDocument != started
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = now - lastPictureAt
        if elapsed >= 0.75 {
            takePicture()
            return
        }
        guard pendingPicture == nil else { return }
        let wait = max(0.05, 0.75 - elapsed)
        pendingPicture = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled, let self, !self.isClosed else { return }
            self.pendingPicture = nil
            self.takePicture()
        }
    }

    private func takePicture() {
        // Against where it began, so what it added and took away again is no change.
        hasChanges = store.fullDocument != started
        let document = store.runtimeDocument
        guard document != pictured else { return }
        pictured = document
        lastPictureAt = ProcessInfo.processInfo.systemUptime
        picture = ViewerSnapshot.jpeg(of: document, assets: store.assets, registry: store.registry)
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

    /// The person's message the lead was answering when it fanned out: their own words, what
    /// they attached, and what was selected as it went. Every agent gets it beside its brief,
    /// so it works from what the person said and showed, not only the lead's retelling.
    public struct Request: Equatable {
        public var text: String
        public var references: [AssistantReference]
        /// The selection note as the lead's message carried it; empty when nothing was selected.
        public var selection: String
        public var force3D = false

        public init(text: String, references: [AssistantReference] = [], selection: String = "") {
            self.text = text
            self.references = references
            self.selection = selection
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
    /// The run whose work is what the open document holds now, if any: not one that was
    /// applied and then undone, or edited over. A chosen variation too stops being this once
    /// the document moves on, though the team stays settled on it.
    public var applied: AgentRun.ID? {
        guard let taken else { return nil }
        if parent.documentRevision == taken.resultRevision { return taken.id }
        return parent.fullDocument == taken.result ? taken.id : nil
    }

    /// Whether Apply would change nothing: this run's work, as it stands, is the document.
    public func isApplied(_ run: AgentRun) -> Bool {
        guard applied == run.id, let taken else { return false }
        if run.store.documentRevision == taken.sourceRevision { return true }
        return run.store.fullDocument == taken.source
    }

    /// The last work taken: whose, its copy then, the document it made, and their revisions
    /// so SwiftUI body evaluations avoid deep `Document ==` comparisons on every tick.
    private var taken: (id: AgentRun.ID, source: PaperModel.Document, sourceRevision: Int, result: PaperModel.Document, resultRevision: Int)?
    /// The variation that was applied. From then it is the document: the team's other
    /// variations are discarded with their agents, and this one's agent is let go too.
    public private(set) var chosen: AgentRun.ID?
    /// How many variations were discarded, when one of these or another was applied.
    public private(set) var discardedCount = 0
    /// The variation applied in place of all of this team's, when it came from elsewhere
    /// (another team, an outside agent): its id, and how the model is told of it.
    @ObservationIgnored private(set) var supersededBy: (id: String, said: String)?
    /// Nothing more can be done with the team: one was applied, or all were discarded.
    public var isSettled: Bool { chosen != nil || discardedCount > 0 }
    var chosenRun: AgentRun? { chosen.flatMap(run) }
    /// The chat that started the team, which is told when one of its variations is applied.
    @ObservationIgnored private weak var lead: AssistantSession?
    /// The person's message the team was started for, sent to every agent with its brief.
    @ObservationIgnored let request: Request?
    @ObservationIgnored let parent: DocumentStore
    /// The open document when the team began.
    @ObservationIgnored let base: PaperModel.Document
    @ObservationIgnored let baseRevision: Int
    /// Called each time every run has stopped working.
    @ObservationIgnored var onIdle: (() -> Void)?

    public static func == (a: AgentTeam, b: AgentTeam) -> Bool { a === b }

    /// Makes the agents, each with a copy of `parent` as it is now and a conversation set as
    /// `lead` is (its model, how hard it thinks, how fast). Briefs past `most` are left out.
    init(parent: DocumentStore, lead: AssistantSession, briefs: [Brief], mode: Mode = .variations, firstNumber: Int = 1) {
        self.mode = mode
        self.parent = parent
        self.lead = lead
        request = lead.request
        base = parent.fullDocument
        baseRevision = parent.documentRevision
        // Render the unmodified starting document once and share it across all agents instead
        // of freezing the main thread with up to 6 identical snapshots before work begins.
        let initialPicture = briefs.isEmpty ? nil
            : ViewerSnapshot.jpeg(of: parent.runtimeDocument, assets: parent.assets, registry: parent.registry)
        runs = briefs.prefix(Self.most).enumerated().map { index, brief in
            let store = parent.privateCopy()
            return AgentRun(
                id: "agent-\(firstNumber + index)", name: brief.name.isEmpty ? "Agent \(firstNumber + index)" : brief.name,
                brief: brief.brief, store: store, session: lead.child(store: store), initialPicture: initialPicture
            )
        }
        for run in runs { watch(run) }
        showInViewer()
    }

    // MARK: In the Viewer

    /// Who the team's slots in the Viewer belong to.
    private var deckOwner: String { "agents-\(id.uuidString)" }

    /// The id of a run's slot in the document's Viewer.
    func slotID(of run: AgentRun) -> String { "\(deckOwner)-\(run.id)" }

    /// Puts each variation in the document's Viewer window, running beside the document's
    /// own prototype from the moment its agent starts, in place of an earlier team's. The
    /// Viewer is shown if it was put away. Parts are pieces of one build, with nothing to
    /// compare, and get none.
    private func showInViewer() {
        guard mode == .variations, !runs.isEmpty else { return }
        let deck = parent.viewerDeck
        deck.removeOwned()
        for run in runs {
            // Each starts on the screen the document is being previewed from.
            run.store.previewScreen = parent.previewScreen
            deck.add(ViewerSlot(
                id: slotID(of: run), title: run.name, store: run.store, owner: deckOwner,
                status: { [weak run] in
                    guard let run else { return nil }
                    switch run.state {
                    case .working: return run.session.status.isEmpty ? "Working…" : run.session.status
                    case .failed: return "Could not finish"
                    case .stopped: return "Stopped"
                    case .done: return nil
                    }
                },
                isWorking: { [weak run] in run?.state == .working },
                action: ViewerSlot.Action(
                    title: "Apply",
                    help: "Put this prototype in place of the document and discard the other variations. One Undo takes it back.",
                    isEnabled: { [weak self, weak run] in
                        guard let self, let run else { return false }
                        return run.state != .working && run.hasChanges && !self.isApplied(run)
                    },
                    run: { [weak self, weak run] in
                        guard let self, let run else { return }
                        self.apply(run)
                    }
                )
            ))
        }
        parent.showsViewer = true
    }

    /// Whether a run's prototype can be shown in the Viewer: its slot is there, open or
    /// closed by the person.
    public func canShowInViewer(_ run: AgentRun) -> Bool { parent.viewerDeck.has(id: slotID(of: run)) }

    /// Brings a run's prototype back into the Viewer if the person closed it there, and
    /// the Viewer back if it was put away.
    public func showInViewer(_ run: AgentRun) {
        guard parent.viewerDeck.show(id: slotID(of: run)) else { return }
        // Asked for by the person: an attached Viewer behind another sidebar tab comes forward.
        parent.setViewerVisible(true)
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
    public var documentMoved: Bool {
        guard applied == nil else { return false }
        if parent.documentRevision == baseRevision { return false }
        return parent.fullDocument != base
    }

    /// Sends every agent its brief. Returns once they are on their way.
    func start() async {
        let count = runs.count
        // Each line opens beside the others: none waits for another's setup.
        let mode = self.mode
        let request = self.request
        // Share the starting document snapshot once so subagents start editing on Turn 1
        // instead of each spending a full LLM round-trip calling get_document.
        let context = AssistantMessage.documentContext(store: parent, previous: nil, isFirstTurn: true)
        // One stopped before it began stays stopped.
        let sends = runs.filter { $0.state == .working }.map { run in
            Task {
                run.session.force3D = request?.force3D == true && mode == .variations
                await run.send(
                    Self.message(for: run.brief, among: count, part: mode == .parts ? run.name : nil, context: context, request: request),
                    references: request?.references ?? []
                )
            }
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

    /// Lets go of every agent's line and takes their prototypes out of the Viewer. Their
    /// copies and pictures stay.
    func close() {
        onIdle = nil
        for run in runs { run.close() }
        parent.viewerDeck.removeAll(owner: deckOwner)
    }

    /// What an agent is told: its brief, the person's own message, how to make it good, and
    /// that it works alone on a copy.
    static func message(
        for brief: String, among count: Int, part: String? = nil, context: String? = nil, request: Request? = nil
    ) -> String {
        let contextBlock = context.map { "\n\n\($0)" } ?? ""
        let opening = """
            You are one of \(count) agents working at the same time, each on a private copy of this prototype. \
            Nobody can answer questions while you work, so decide for yourself and build it whole.
            """
        let ending = part == nil
            ? "End with two or three sentences on what you built and how it differs from the starting point."
            : "End with two or three sentences on what you built and the ports it publishes."
        let partBlock = part.map { part in
            """


            You build one part of a larger prototype; the other agents build the other parts. \
            Build yours as one view named "\(part)", added directly to the screen, with every \
            view of it nested inside and its patches working. Leave everything that was already \
            there as it is. When you finish, that view is lifted out as a component named \
            "\(part)" and handed to the lead, which places it: a cable from your part to \
            anything outside it becomes a port the component publishes, so publish what the \
            lead will need to drive it or to hear from it.
            """
        } ?? ""
        return """
            \(opening)\(partBlock)

            \(request?.force3D == true && part == nil ? "Review the rendered scene and verify targeted corrections." : craft)

            \(ending)\(contextBlock)\(asked(request))

            Your brief (your direction among the \(count)):
            \(brief)
            """
    }

    /// The person's message as they sent it, with what was selected then. What they attached
    /// goes with the agent's message as it went with theirs.
    static func asked(_ request: Request?) -> String {
        guard let request else { return "" }
        let selection = request.selection.isEmpty ? "" : "\n\(request.selection)"
        let attached = request.references.isEmpty
            ? ""
            : "\nWhat they attached comes with this message: \"this\" and \"these\" in their words mean it."
        return """


            What the person asked, in their own words (the brief below is how the lead split it up; \
            where the two differ, their words win):
            "\(request.text)"\(selection)\(attached)
            """
    }

    /// How an agent makes its work good, and when it stops.
    static let craft = """
        How to make it good:
        - Finish a few things well rather than touching everything. One clear focal point per \
        screen, a steady spacing rhythm (multiples of 4 or 8), type in a few sizes and weights, \
        color used with restraint, and real-looking content.
        - Motion: move things with springs. Drive movement, appearing, pressing and screen \
        changes from a `spring` (tune its `response` and `damping`) into `transition` patches, \
        not from a fixed-duration `easing` or a linear ramp: springs settle naturally and \
        follow a touch that interrupts them. Keep `easing` for what does not move, such as a \
        color fading.
        - Do not build a status bar: no clock, signal, Wi-Fi or battery row at the top of the \
        screen. Leave that space clear.
        - Check once. When it is built, look at it once (`preview` on your last edit, or one \
        `interact_prototype` that tries the main interaction), fix what is clearly wrong in one \
        more edit, and finish. Do not keep polishing after that.
        """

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
        let screen = copy.fullDocument.screen
        walk(screen)
        // Its part is what it added to the screen, as it was asked to. Only when it added
        // nothing there is it whatever view gained the most, the same one every time.
        let elsewhere = added.max { a, b in
            a.value.count != b.value.count ? a.value.count < b.value.count : "\(a.key)" > "\(b.key)"
        }?.value
        guard let chosen = added[screen.id] ?? elsewhere else {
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
        var all = inner + [definition]
        let renamed = bringFiles(from: copy)
        if !renamed.isEmpty {
            for index in all.indices {
                Self.rename(renamed, in: &all[index].root)
                Self.rename(renamed, in: &all[index].graph)
            }
        }
        parent.apply("Add Agent’s Component") { $0.components.append(contentsOf: all) }
        parts[run.id] = definition.name
        return definition.name
    }

    // MARK: Taking an agent's work

    /// Puts an agent's document in place of the open one, as one undo step (or as part of a
    /// transaction already open, such as the lead's answer).
    ///
    /// The open document keeps its own files and gains the agent's: Undo puts back the
    /// document only, and what it brings back must still find the files it shows, such as
    /// a picture imported after the agents took their copies.
    ///
    /// Applying a variation settles on it: the others are discarded (`commit`).
    public func apply(_ run: AgentRun, actionName: String = "Apply Agent’s Work", byLead: Bool = false) {
        guard !isSettled else { return }
        let before = parent.fullDocument
        let source = run.store.fullDocument
        var document = source
        let renamed = bringFiles(from: run.store)
        if !renamed.isEmpty {
            Self.rename(renamed, in: &document.screen)
            Self.rename(renamed, in: &document.graph)
            for index in document.components.indices {
                Self.rename(renamed, in: &document.components[index].root)
                Self.rename(renamed, in: &document.components[index].graph)
            }
        }
        let replacement = document
        // The whole document is replaced, so from outside any component the person had
        // stepped into: an edit made inside one goes to that component alone.
        while parent.scope != nil { parent.exitComponent() }
        let sourceRevision = run.store.documentRevision
        parent.apply(actionName) { $0 = replacement }
        taken = (run.id, source, sourceRevision, parent.fullDocument, parent.documentRevision)
        if mode == .variations { commit(to: run, before: before, byLead: byLead) }
    }

    /// Settles on one variation, now that it is the document: every agent stops and its
    /// line is let go, the variations leave the Viewer, and only the chosen one's card
    /// stays. Undo still brings back the document as it was; the variations do not come back.
    private func commit(to run: AgentRun, before: PaperModel.Document, byLead: Bool) {
        chosen = run.id
        // A call of the lead's still waiting on these is answered as they stop.
        stopAll()
        let others = runs.filter { $0 !== run }
        close()
        discardedCount = others.count
        runs = [run]
        lead?.variationApplied(self, run, others: others, before: before, byLead: byLead)
        // Variations of the same document held elsewhere (an outside agent's, another chat's)
        // go too: the person settled on this one.
        parent.variationApplied(AppliedVariation(
            id: run.id, name: run.name, maker: "another chat",
            before: before, result: parent.fullDocument, resultRevision: parent.documentRevision
        ), by: lead)
    }

    /// Lets every variation go, when another variation was applied: `id` is that one's, and
    /// `said` how a call of the lead's still waiting on these is told of it as they stop.
    func discard(for id: String, said: String) {
        guard !isSettled else { return }
        supersededBy = (id, said)
        stopAll()
        close()
        discardedCount = runs.count
        runs = []
    }

    /// Copies an agent's files among the open document's. One whose name is taken there by
    /// a different file is kept under a name of its own; those are returned, old name to new.
    private func bringFiles(from copy: DocumentStore) -> [String: String] {
        var renamed: [String: String] = [:]
        for (name, data) in copy.assets.sorted(by: { $0.key < $1.key }) {
            let kept = parent.addAsset(data, named: name)
            if kept != name { renamed[name] = kept }
        }
        return renamed
    }

    /// Points everything that names a file by an old name at its new one.
    private static func rename(_ names: [String: String], in layer: inout Layer) {
        DocumentFragment.renameSceneFiles(in: &layer, names)
        for (property, value) in layer.properties {
            if case let .text(text) = value, let name = names[text] { layer.properties[property] = .text(name) }
        }
        // What a use of a component gives its inputs, which goes over the component's own.
        for (port, value) in layer.component?.inputs ?? [:] {
            if case let .text(text) = value, let name = names[text] { layer.component?.inputs[port] = .text(name) }
        }
        for index in layer.children.indices { rename(names, in: &layer.children[index]) }
    }

    private static func rename(_ names: [String: String], in graph: inout Graph) {
        for index in graph.nodes.indices {
            for (port, value) in graph.nodes[index].inputs {
                if case let .text(text) = value, let name = names[text] { graph.nodes[index].inputs[port] = .text(name) }
            }
        }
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
            "Start up to \(AgentTeam.most) agents that work at the same time, each on a private copy of the prototype as it is now. Returns when all have finished, with each agent's id, what it says it built, and a picture of its prototype. The person sees a card for each while it works, and with variations each agent's prototype running live in their Viewer beside their own, where a touch on one is mirrored to the others.",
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
            "Put one agent's prototype in place of the person's document, as part of this answer's undo step. With variations this settles on it: the other variations are discarded and cannot be adopted or messaged afterwards.",
            [
                "type": "object",
                "properties": ["id": ["type": "string", "description": "The agent's id, such as agent-2."]],
                "required": ["id"],
            ] as [String: Any]
        ),
    ]

    /// What the lead is told about them, as a section of its instructions. With `questions`
    /// (someone is there to answer `ask_user`) it asks before fanning out on its own judgment.
    static func prompt(questions: Bool) -> String {
        body + (questions ? askFirst : "")
    }

    /// Variations cost the person more and take longer than one edit, so a fan-out they did not
    /// ask for is offered first, against polishing the one prototype they have.
    static let askFirst = """

        - Ask before you fan out on your own judgment. When the person did not ask for \
        variations, options, takes or directions, and did not set a count (the app's note \
        says so when they did), but the request is open enough that you would run variations \
        (a restyle, "make it better", more polish, a new screen), call `ask_user` first \
        with one question, header "Approach", and two options: "N variations" (with the \
        number you would run, usually 3, and in its description the directions you have in \
        mind) and "Polish this one" (you improve the prototype they have, yourself). Put the \
        one you would pick first. Then do what they chose; on "Polish this one" make the \
        changes yourself without `run_agents`. Do not ask when they asked for variations or \
        set a count, nor for a specific change with one obvious answer: build that directly.
        """

    static let body = """
        # Agents

        Multi-Agent is on: you can hand work to agents. An agent is another instance of you \
        with the same tools for building, working at the same time as the others on a private \
        copy of the prototype as it is at that moment. Nothing an agent builds reaches the \
        person's document unless you adopt it or they press Apply on its card. Applying or \
        adopting a variation settles on it: it becomes the document, and the other variations \
        and their agents are discarded for good. This costs the \
        person more, and they chose it, so use it where it helps and build small things yourself.

        - `run_agents` when the person asks for several takes, options, variations or \
        directions; when a request is open enough that seeing alternatives side by side would \
        help them choose (a new screen, a restyle, a different interaction); or to try several \
        ways of solving something hard and keep the one that works. Not for a specific change \
        with one obvious answer.
        - Briefs differ on purpose. Give each agent a direction of its own (layout, hierarchy, \
        color and type, motion, how it responds to touch), not the same request reworded. \
        Every agent already gets the person's message word for word with what they attached \
        and selected, the document, and the app's guidance on craft (springs for motion, no \
        status bar, one check), so keep a brief short: the direction, what to keep as it is, \
        and anything from earlier in this conversation it needs. Name each agent by its \
        direction.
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
        what is off or push a promising take further.
        - Unless the person asked you to choose, do not adopt: say in a line each how the takes \
        differ and which you would pick and why, and let them apply one from its card. The \
        variations are already running side by side in their Viewer, so point them at what to \
        try there (a tap, a drag) to feel the difference; never tell them to open one. \
        `adopt_agent` when they asked you to pick the best, or told you which. After one is \
        adopted or applied, everything the person asks is about that document: edit it \
        yourself, and do not bring the other takes back or start new ones unless they ask.
        """

    /// What the app writes before a message when the person asked for a number of variations.
    static func directive(variations: Int) -> String {
        "[The person asked for \(variations) variations of this: call run_agents with \(variations) agents, each taking the request in a different direction. Do not ask first.]"
    }
}
