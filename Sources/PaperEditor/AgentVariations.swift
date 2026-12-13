import Foundation
import PaperModel

/// A variation that was applied to a document, as the others holding variations of that
/// document are told of it.
struct AppliedVariation {
    /// Its id where it was made (`agent-2`, `var-1`) and its name.
    var id: String
    var name: String
    /// Who made it, as a model with variations of its own is told: "an outside agent".
    var maker: String
    /// The document it replaced, and the one it made, with that one's revision.
    var before: PaperModel.Document
    var result: PaperModel.Document
    var resultRevision: Int
}

extension DocumentStore {
    /// Tells everyone else with variations of this document that one was applied, so theirs
    /// are discarded too: the person settled on one, wherever it came from.
    func variationApplied(_ applied: AppliedVariation, by holder: AnyObject?) {
        let own = holder.map(ObjectIdentifier.init)
        for (key, tell) in variationHolders where key != own {
            if !tell(applied) { variationHolders.removeValue(forKey: key) }
        }
    }
}

/// Manages live side-by-side variations created by external MCP agents inside an open
/// document's floating `ViewerDeck` (with mirrored touches and one-click Apply).
public final class AgentVariationStore {
    public struct Entry {
        public let id: String
        public let title: String
        public let store: DocumentStore
        weak var parent: DocumentStore?
    }

    public struct Problem: Error, LocalizedError {
        public let message: String
        public init(_ message: String) { self.message = message }
        public var errorDescription: String? { message }
    }

    /// Shared variation store across `AgentService` restarts so live ViewerDeck cards keep
    /// working when the MCP listener toggles off and on.
    public static let shared = AgentVariationStore()

    static let deckOwner = "mcp"
    private var entries: [String: Entry] = [:]
    private var order: [String] = []
    private var nextID = 1

    public init() {}

    /// Creates a new live variation cloned from `parent`, mounts it in `parent.viewerDeck`,
    /// and ensures the Viewer panel is visible.
    public func create(title: String, in parent: DocumentStore) throws -> Entry {
        prune()
        let activeForParent = entries.values.filter { $0.parent === parent }
        guard activeForParent.count < AgentTeam.most else {
            throw Problem("At most \(AgentTeam.most) live variations can be open on one document at once. Call clear_variations first.")
        }
        let id = "var-\(nextID)"
        nextID += 1
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayTitle = cleanTitle.isEmpty ? "Variation \(nextID - 1)" : cleanTitle
        let copy = parent.privateCopy()
        copy.previewScreen = parent.previewScreen
        let entry = Entry(id: id, title: displayTitle, store: copy, parent: parent)
        entries[id] = entry
        order.append(id)
        // A variation of a chat's applied to the same document settles it: these go.
        parent.variationHolders[ObjectIdentifier(self)] = { [weak self, weak parent] _ in
            guard let self, let parent else { return false }
            self.clear(in: parent)
            return true
        }

        let slotID = "\(Self.deckOwner)-\(id)"
        copy.noteExternalAgentActivity()
        parent.viewerDeck.add(ViewerSlot(
            id: slotID,
            title: displayTitle,
            store: copy,
            owner: Self.deckOwner,
            isWorking: { [weak copy] in copy?.isExternallyActive == true },
            action: ViewerSlot.Action(
                title: "Apply",
                help: "Put this variation in place of the document and discard the others. One Undo takes it back.",
                isEnabled: { [weak parent, weak copy] in
                    guard let parent, let copy else { return false }
                    return parent.fullDocument != copy.fullDocument
                },
                run: { [weak self] in
                    _ = try? self?.apply(id)
                }
            )
        ))
        parent.showsViewer = true
        return entry
    }

    /// Finds an active variation by id.
    public func find(_ id: String) throws -> Entry {
        prune()
        guard let entry = entries[id], entry.parent != nil else {
            let known = order.compactMap { entries[$0]?.id }.joined(separator: ", ")
            throw Problem("No live variation \"\(id)\". \(known.isEmpty ? "Create one with create_variation." : "Active variations: \(known).")")
        }
        return entry
    }

    /// Lists active variations belonging to `parent`.
    public func list(for parent: DocumentStore) -> [Entry] {
        prune()
        return order.compactMap { entries[$0] }.filter { $0.parent === parent }
    }

    /// Applies a variation's document and assets into its parent document as one undo step.
    /// That settles on it: the document's other variations are discarded with it, and their
    /// places in the Viewer go, and so do the variations of the document's chats. Undo brings
    /// back the document, not the variations.
    @discardableResult
    public func apply(_ id: String) throws -> Entry {
        let entry = try find(id)
        guard let parent = entry.parent else {
            throw Problem("The document for variation \"\(id)\" is no longer open.")
        }
        let before = parent.fullDocument
        var document = entry.store.fullDocument
        let renamed = bringFiles(from: entry.store, into: parent)
        if !renamed.isEmpty {
            Self.rename(renamed, in: &document.screen)
            Self.rename(renamed, in: &document.graph)
            for index in document.components.indices {
                Self.rename(renamed, in: &document.components[index].root)
                Self.rename(renamed, in: &document.components[index].graph)
            }
        }
        while parent.scope != nil { parent.exitComponent() }
        let replacement = document
        parent.apply("Apply Variation “\(entry.title)”") { $0 = replacement }
        clear(in: parent)
        parent.variationApplied(AppliedVariation(
            id: entry.id, name: entry.title, maker: "an outside agent",
            before: before, result: parent.fullDocument, resultRevision: parent.documentRevision
        ), by: self)
        return entry
    }

    /// Removes all MCP variation slots from `parent`'s Viewer Deck.
    @discardableResult
    public func clear(in parent: DocumentStore) -> Int {
        prune()
        let matching = order.filter { entries[$0]?.parent === parent }
        for id in matching { entries.removeValue(forKey: id) }
        order.removeAll { matching.contains($0) }
        parent.viewerDeck.removeAll(owner: Self.deckOwner)
        return matching.count
    }

    private func prune() {
        let dead = entries.filter { $0.value.parent == nil }.map(\.key)
        for id in dead { entries.removeValue(forKey: id) }
        order.removeAll { entries[$0] == nil }
    }

    private func bringFiles(from copy: DocumentStore, into parent: DocumentStore) -> [String: String] {
        var renamed: [String: String] = [:]
        for (name, data) in copy.assets.sorted(by: { $0.key < $1.key }) {
            let kept = parent.addAsset(data, named: name)
            if kept != name { renamed[name] = kept }
        }
        return renamed
    }

    private static func rename(_ names: [String: String], in layer: inout Layer) {
        DocumentFragment.renameSceneFiles(in: &layer, names)
        for (property, value) in layer.properties {
            if case let .text(text) = value, let name = names[text] { layer.properties[property] = .text(name) }
        }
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
}
