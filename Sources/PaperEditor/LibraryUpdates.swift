import CryptoKit
import Foundation
import PaperModel
import PaperGallery

extension ComponentDefinition {
    /// Only treat text as a file reference when its destination consumes an asset.
    /// Discovery, revision hashing and collision renaming use the same slots.
    private var assetSlots: [NodeID: String] {
        var slots: [NodeID: String] = [:]
        for node in graph.nodes where node.kind == "playSound" { slots[node.id] = "sound" }
        for cable in graph.connections {
            let to = graph.resolved(cable.to, output: false)
            guard let target = graph.node(to.node) else { continue }
            let media = target.kind == PatchKind.view && (to.port == "image" || to.port == "video")
            guard media || (target.kind == "playSound" && to.port == "sound") else { continue }
            let from = graph.resolved(cable.from, output: true)
            guard from.port == "value", let source = graph.node(from.node) else { continue }
            switch source.kind {
            case PatchKind.componentInput, "value": slots[source.id] = "value"
            case "receive": slots[source.id] = "libraryDefault"
            default: break
            }
        }
        return slots
    }

    func files(among assets: [String: Data]) -> Set<String> {
        guard !assets.isEmpty else { return [] }
        var names = DocumentFragment.assetNames(in: [root], among: Set(assets.keys))
        let slots = assetSlots
        for node in graph.nodes {
            if let key = slots[node.id], case let .text(name)? = node.inputs[key], assets[name] != nil {
                names.insert(name)
            }
        }
        return names
    }

    mutating func renameAssets(_ renamed: [String: String]) {
        root = DocumentFragment.renaming(root, renamed)
        let slots = assetSlots
        for (index, node) in graph.nodes.enumerated() {
            if let key = slots[node.id], case let .text(name)? = node.inputs[key], let local = renamed[name] {
                graph.nodes[index].inputs[key] = .text(local)
            }
        }
    }

    func fingerprint(assets: [String: Data]) throws -> String {
        var definition = self
        definition.origin = nil
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var hash = SHA256()
        hash.update(data: try encoder.encode(definition))
        for file in files(among: assets).sorted() {
            if let data = assets[file] { hash.update(data: Data(SHA256.hash(data: data))) }
        }
        return Data(hash.finalize()).base64EncodedString()
    }
}

extension LibrarySnapshot {
    /// Prepare a private copy. Same-named assets are never overwritten, even on update.
    func adopting(_ item: ComponentDefinition, assets: inout [String: Data]) -> ComponentDefinition {
        var copy = item
        var renamed: [String: String] = [:]
        for file in item.files(among: package.assets).sorted() {
            guard let data = package.assets[file] else { continue }
            let local = DocumentStore.addAsset(data, named: file, into: &assets)
            if local != file { renamed[file] = local }
        }
        if !renamed.isEmpty { copy.renameAssets(renamed) }
        if let revision = revisions[item.id], let local = try? copy.fingerprint(assets: assets) {
            copy.origin = LibraryOrigin(libraryID: id, revision: revision, localRevision: local)
        }
        return copy
    }

    func owns(_ item: ComponentDefinition) -> Bool {
        if let origin = item.origin { return origin.libraryID == id }
        return item.library == name && revisions[item.id] != nil
    }

    func changed(in store: DocumentStore) -> [ComponentDefinition] {
        store.fullDocument.components.filter { item in
            guard owns(item) else { return false }
            if let origin = item.origin { return revisions[item.id] != origin.revision }
            return offered.first(where: { $0.id == item.id }) != item
        }
    }

    func details(from old: ComponentDefinition, to new: ComponentDefinition, store: DocumentStore) -> String {
        var changes: [String] = []
        if old.name != new.name { changes.append("Renamed to \(new.name)") }
        for input in new.inputs {
            if let previous = old.inputs.first(where: { $0.id == input.id }) {
                if previous.name != input.name { changes.append("\(previous.name) → \(input.name)") }
                if previous.defaultValue != input.defaultValue {
                    changes.append("\(input.name) default: \(previous.defaultValue.summary) → \(input.defaultValue.summary)")
                }
            } else { changes.append("Added \(input.name)") }
        }
        if old.root != new.root { changes.append("Views changed") }
        if old.graph != new.graph { changes.append("Patches changed") }
        if new.files(among: package.assets).contains(where: { package.assets[$0] != store.assets[$0] }) {
            changes.append("Assets changed")
        }
        if changes.isEmpty { changes.append("Library details changed") }
        return changes.joined(separator: " · ")
    }

    /// Validate before settling. Settling a broken published port could otherwise discard wiring.
    func conflict(_ current: ComponentDefinition, store: DocumentStore) -> String? {
        guard let incoming = offered.first(where: { $0.id == current.id }) else {
            return "\(current.name) was removed from the library."
        }
        if let origin = current.origin, (try? current.fingerprint(assets: store.assets)) != origin.localRevision {
            return "\(current.name) has local edits. Preserve or revert those edits before updating."
        }
        for (old, new) in [(current.inputs, incoming.inputs), (current.outputs, incoming.outputs)] {
            for port in old {
                guard let match = new.first(where: { $0.id == port.id }), match.type == port.type,
                      match.repeatsComponent == port.repeatsComponent,
                      match.options.isEmpty || (!port.options.isEmpty && Set(port.options).isSubset(of: match.options)) else {
                    return "\(current.name) → \(port.name) was removed or changed incompatibly."
                }
            }
        }
        return nil
    }

    func requiresReview(_ dependencies: Set<ComponentID>, in store: DocumentStore) -> Bool {
        !dependencies.isEmpty && changed(in: store).contains { dependencies.contains($0.id) }
    }

    func apply(to store: DocumentStore) throws {
        guard !store.inTransaction, store.scope == nil else {
            throw DesignSystem.Problem.invalid("Finish editing the component or current operation before updating.")
        }
        let changes = changed(in: store)
        guard !changes.isEmpty else { return }
        var document = store.fullDocument
        var assets = store.assets
        for current in changes {
            if let problem = conflict(current, store: store) { throw DesignSystem.Problem.invalid(problem) }
            guard let index = document.components.firstIndex(where: { $0.id == current.id }),
                  let definition = offered.first(where: { $0.id == current.id }) else { continue }
            for dependency in package.document.componentsUsed(by: definition) where document.component(dependency) == nil {
                guard let inner = definitions.first(where: { $0.id == dependency }) else {
                    throw DesignSystem.Problem.invalid("Missing dependency for \(current.name).")
                }
                document.adopt(adopting(inner, assets: &assets))
            }
            document.components[index] = adopting(definition, assets: &assets)
        }
        try document.validateLibrary()
        store.applyLibrary(document, files: assets, name: name)
    }
}

extension DocumentStore {
    var designLibraries: [LibrarySnapshot] {
        designSystems.enabled.filter { $0.id != fullDocument.designSystem?.id }
    }

    func source(of definition: ComponentDefinition) -> LibrarySnapshot? {
        designLibraries.first { $0.owns(definition) }
    }

    // Keep existing instances pinned. New parents and templates must not silently
    // bind to an older definition whose published interface may differ.
    func requiredUpdate(for item: ComponentDefinition) -> LibrarySnapshot? {
        guard fullDocument.component(item.id) == nil, let library = source(of: item),
              library.requiresReview(library.package.document.componentsUsed(by: item), in: self) else { return nil }
        return library
    }

    func requiredUpdate(for template: ViewTemplate) -> LibrarySnapshot? {
        designLibraries.first {
            $0.name == template.libraryName && $0.requiresReview(Set(template.components.map(\.id)), in: self)
        }
    }

    var libraryTemplates: [ViewTemplate] { designLibraries.flatMap(\.templates) }
}
