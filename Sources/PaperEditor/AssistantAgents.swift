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
    init(parent: DocumentStore, lead: AssistantSession, briefs: [Brief], firstNumber: Int = 1) {
        self.parent = parent
        base = parent.fullDocument
        runs = briefs.prefix(Self.most).enumerated().map { index, brief in
            let store = parent.privateCopy()
            return AgentRun(
                id: "agent-\(firstNumber + index)", name: brief.name.isEmpty ? "Agent \(firstNumber + index)" : brief.name,
                brief: brief.brief, store: store, session: lead.child(store: store)
            )
        }
        for run in runs {
            run.onIdle = { [weak self] in
                guard let self, !self.isWorking else { return }
                self.onIdle?()
            }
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
        let sends = runs.map { run in Task { await run.send(Self.message(for: run.brief, among: count)) } }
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
    static func message(for brief: String, among count: Int) -> String {
        """
        You are one of \(count) agents working at the same time, each on a private copy of this prototype. \
        Nobody can answer questions while you work, so decide for yourself and build it whole. \
        Look at the prototype when you are done and fix what is off. \
        End with two or three sentences on what you built and how it differs from the starting point.

        Your brief:
        \(brief)
        """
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
