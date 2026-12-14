import AppKit
import PaperEngine
import PaperModel

/// A piece of a document that can be copied: layers, patches, the cables into them, and
/// the components the layers use.
public struct DocumentFragment: Codable, Sendable {
    public var layers: [Layer] = []
    public var nodes: [PatchNode] = []
    public var connections: [Connection] = []
    public var components: [ComponentDefinition] = []
    /// The document's files the copied views show (pictures, movies, models), so they
    /// come along into another document. Absent in what older versions copied.
    public var assets: [String: Data]?

    public var isEmpty: Bool { layers.isEmpty && nodes.isEmpty }

    /// The properties whose text names a file of the document. Only these: a label that
    /// happens to read `photo.png` is words, not a reference.
    static let assetProperties: [LayerProperty] = [.image, .video]

    static let sceneFiles = ["model", "texture", "normalMap", "armMap", "emissionMap", "heightMap", "scatterMask"]

    /// The asset names `layers` refer to: a picture or movie property, a shader texture or a scene model.
    static func assetNames(in layers: [Layer], among names: Set<String>) -> Set<String> {
        var found: Set<String> = []
        func visit(_ layer: Layer) {
            for property in assetProperties {
                if case let .text(text)? = layer.properties[property], names.contains(text) { found.insert(text) }
            }
            if let shader = layer.shader {
                for input in ShaderSource.uniforms(of: shader) where input.kind == .texture {
                    if case let .text(name)? = shader.inputs[input.name], names.contains(name) { found.insert(name) }
                }
            }
            if let sky = layer.scene?.environmentFile, names.contains(sky) { found.insert(sky) }
            for object in layer.scene?.objects ?? [] {
                for key in sceneFiles {
                    if case let .text(file)? = object.values[key], names.contains(file) { found.insert(file) }
                }
                if let model = object.model, names.contains(model) { found.insert(model) }
            }
            layer.children.forEach(visit)
        }
        layers.forEach(visit)
        return found
    }

    static func renamingSound(in node: PatchNode, _ renamed: [String: String]) -> PatchNode {
        guard node.kind == "playSound", case let .text(name)? = node.inputs["sound"], let new = renamed[name] else { return node }
        var copy = node
        copy.inputs["sound"] = .text(new)
        return copy
    }

    /// Every reference to an asset in `renamed` changed to its new name.
    static func renaming(_ layer: Layer, _ renamed: [String: String]) -> Layer {
        var copy = layer
        for property in assetProperties {
            if case let .text(text)? = copy.properties[property], let new = renamed[text] { copy.properties[property] = .text(new) }
        }
        if var shader = copy.shader {
            for input in ShaderSource.uniforms(of: shader) where input.kind == .texture {
                if case let .text(name)? = shader.inputs[input.name], let new = renamed[name] {
                    shader.inputs[input.name] = .text(new)
                }
            }
            copy.shader = shader
        }
        if var scene = copy.scene {
            if let sky = scene.environmentFile, let new = renamed[sky] { scene.values["environment"] = .text(new) }
            for index in scene.objects.indices {
                for key in sceneFiles {
                    if case let .text(file)? = scene.objects[index].values[key], let new = renamed[file] {
                        scene.objects[index].values[key] = .text(new)
                    }
                }
                if let model = scene.objects[index].model, let new = renamed[model] { scene.objects[index].model = new }
            }
            copy.scene = scene
        }
        copy.children = copy.children.map { renaming($0, renamed) }
        return copy
    }
}

extension DocumentStore {
    static let pasteboardType = NSPasteboard.PasteboardType("com.tango.fragment")

    /// The selected layers (outermost ones only) with the patches bound to them.
    public func fragmentOfSelectedLayers() -> DocumentFragment {
        fragment(ofLayers: selectedLayers, with: [])
    }

    /// The selected patches. A view's patch is the view, so the view comes along with
    /// everything bound to it. Other patches bound to a view (an Interaction) stay behind
    /// unless their view is copied too.
    public func fragmentOfSelectedPatches() -> DocumentFragment {
        let chosen = document.graph.nodes.filter { selectedNodes.contains($0.id) }
        let views = Set(chosen.filter { $0.kind == PatchKind.view }.compactMap(\.layerID))
        return fragment(ofLayers: views, with: chosen.filter { $0.layerID == nil })
    }

    private func fragment(ofLayers ids: Set<LayerID>, with free: [PatchNode]) -> DocumentFragment {
        let screen = document.screen
        // The screen itself is never copied, so it does not hide the views in it either.
        let candidates = ids.subtracting([screen.id])
        let chosen = candidates.filter { id in
            !screen.path(to: id).dropLast().contains { candidates.contains($0.id) }
        }
        let layers = screen.flattened.filter { chosen.contains($0.id) }
        let inside = Set(layers.flatMap { $0.flattened.map(\.id) })
        // What is attached to a copied view comes along, and so does what is kept in one:
        // the patches that give a container its behavior, and that it publishes from.
        let nodes = document.graph.nodes.filter { node in
            node.layerID.map(inside.contains) ?? node.home.map(inside.contains) ?? false
        }
        let taken = Set(nodes.map(\.id))
        return fragment(layers: layers, nodes: nodes + free.filter { !taken.contains($0.id) })
    }

    private func fragment(layers: [Layer], nodes: [PatchNode]) -> DocumentFragment {
        let ids = Set(nodes.map(\.id))
        var used: Set<ComponentID> = []
        func collect(_ layer: Layer) {
            if let use = layer.component, let definition = fullDocument.component(use.id), !used.contains(use.id) {
                used.insert(use.id)
                used.formUnion(fullDocument.componentsUsed(by: definition))
            }
            layer.children.forEach(collect)
        }
        layers.forEach(collect)
        let components = fullDocument.components.filter { used.contains($0.id) }
        var named = DocumentFragment.assetNames(in: layers + components.map(\.root), among: Set(assets.keys))
        let soundNodes = nodes + components.flatMap { $0.graph.nodes }
        for node in soundNodes where node.kind == "playSound" {
            if case let .text(name)? = node.inputs["sound"], assets[name] != nil { named.insert(name) }
        }
        return DocumentFragment(
            layers: layers, nodes: nodes,
            connections: document.graph.connections.filter { ids.contains($0.to.node) },
            components: components,
            assets: named.isEmpty ? nil : assets.filter { named.contains($0.key) }
        )
    }

    /// Deep-clones a single view (its subtree, attached/homed patches, internal cables, and
    /// referenced components) into `parent` (or its current parent if nil), returning the new
    /// view's id without disturbing the person's selection.
    @discardableResult
    public func duplicateView(_ id: LayerID, into targetParent: LayerID? = nil, named name: String? = nil) -> LayerID? {
        guard id != document.screen.id, let original = document.layer(id) else { return nil }
        let destination = targetParent ?? document.screen.parent(of: id)?.id ?? document.screen.id
        guard document.layer(destination)?.kind.canHaveChildren == true else { return nil }
        let fragment = fragment(ofLayers: [id], with: [])
        guard !fragment.isEmpty else { return nil }
        let previousSelection = selectedNodes
        let beforeIDs = Set(document.screen.flattened.map(\.id))
        guard insert(fragment, actionName: "Duplicate View") else { return nil }
        let createdID = document.screen.flattened.first { !beforeIDs.contains($0.id) && $0.name == original.name }?.id
            ?? document.screen.flattened.first { !beforeIDs.contains($0.id) }?.id
        guard let createdID else {
            selectedNodes = previousSelection
            return nil
        }
        if document.screen.parent(of: createdID)?.id != destination {
            moveView(createdID, toParent: destination, at: nil)
        }
        if let name, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            renameLayer(createdID, to: name)
        }
        selectedNodes = previousSelection
        return createdID
    }

    /// Adds a copy of `fragment` to what is being edited, with fresh ids, and selects it.
    /// Cables from patches outside the fragment are kept when those patches exist here.
    @discardableResult
    public func insert(_ fragment: DocumentFragment, actionName: String = "Paste") -> Bool {
        var fragment = fragment
        // What cannot be pasted here (a component into itself) changes nothing, files included.
        guard !fragment.isEmpty, fragment.components.allSatisfy(canInsert) else { return false }
        // Files the views show come along; one whose name is taken here by other bytes
        // comes under a new name, and the copied views say that name.
        var added: [String] = []
        let before = Set(assets.keys)
        if let carried = fragment.assets, !carried.isEmpty {
            var renamed: [String: String] = [:]
            for (name, data) in carried.sorted(by: { $0.key < $1.key }) {
                let given = addAsset(data, named: name)
                if given != name { renamed[name] = given }
                added.append(given)
            }
            if !renamed.isEmpty {
                fragment.layers = fragment.layers.map { DocumentFragment.renaming($0, renamed) }
                fragment.nodes = fragment.nodes.map { DocumentFragment.renamingSound(in: $0, renamed) }
                for index in fragment.components.indices {
                    fragment.components[index].graph.nodes = fragment.components[index].graph.nodes.map {
                        DocumentFragment.renamingSound(in: $0, renamed)
                    }
                    fragment.components[index].root = DocumentFragment.renaming(fragment.components[index].root, renamed)
                }
            }
        }
        guard let copied = insertCopy(fragment, into: containerForNewViews.id, home: openView, actionName: actionName) else {
            // Refused after all: the files brought for it go again.
            for name in added where !before.contains(name) { assets[name] = nil }
            return false
        }
        for name in Set(added).subtracting(before) {
            if let data = assets[name] { registerUndoWithStep { self.registerUndoOfAsset(name, data: data) } }
        }
        // Only what shows at this level is selected: the copied views (not the views
        // inside them) and the patches kept here, never those kept inside a copied view.
        let tops = Set(copied.layers)
        let made = Set(copied.nodes)
        let document = self.document
        let level = openContainer
        let shown = document.graph.nodes.filter { made.contains($0.id) && document.shows($0, in: level) }
        if !tops.isEmpty { selectedLayers = tops }
        if !shown.isEmpty { selectedNodes = Set(shown.map(\.id)) }
        return true
    }

    /// Adds a copy of `fragment` with fresh ids, selecting nothing, and says what was made:
    /// the copies of its top views and of its patches. A view whose original is here lands
    /// beside it; one from elsewhere goes into `container`, and a patch kept nowhere in the
    /// fragment is kept in `home`. One undo step.
    func insertCopy(
        _ fragment: DocumentFragment, into container: LayerID, home: LayerID?, actionName: String
    ) -> (layers: [LayerID], nodes: [NodeID])? {
        guard !fragment.isEmpty else { return nil }
        let screen = document.screen
        var layerIDs: [LayerID: LayerID] = [:]
        func copy(_ layer: Layer) -> Layer {
            var clone = layer
            clone.id = LayerID()
            layerIDs[layer.id] = clone.id
            clone.children = layer.children.map(copy)
            return clone
        }
        // A copy lands beside the original when the original is here, else on the screen.
        var placements: [(layer: Layer, parent: LayerID)] = []
        for layer in fragment.layers {
            var clone = copy(layer)
            let parent = screen.parent(of: layer.id)
            let nudge = (parent?.arrangement ?? .view) == .view ? 16.0 : 0
            let position = clone.value(.position).pointValue
            clone.set(.position, .point(Point2(x: position.x + nudge, y: position.y + nudge)))
            // One from elsewhere goes where new views go; a screen stays a screen.
            placements.append((clone, parent?.id ?? (layer.isPage ? screen.id : container)))
        }

        var nodeIDs: [NodeID: NodeID] = [:]
        var nodes: [PatchNode] = []
        for node in fragment.nodes {
            var clone = node
            clone.id = NodeID()
            if let layer = node.layerID {
                // Bound patches come along only with their layer.
                guard let mapped = layerIDs[layer] else { continue }
                clone.layerID = mapped
            }
            if node.layerID == nil { clone.home = node.home.flatMap { layerIDs[$0] } ?? home }
            clone.position = Point2(x: node.position.x + 24, y: node.position.y + 24)
            nodeIDs[node.id] = clone.id
            nodes.append(clone)
        }
        // What a copied view published points at the copies inside it.
        for index in nodes.indices where nodes[index].published != nil {
            let kept = (nodes[index].published ?? []).compactMap { port -> PublishedPort? in
                guard let inner = nodeIDs[port.inner.node] else { return nil }
                // The port keeps its id: cables on it and a port published from it further
                // out are copied with that id.
                var copy = port
                copy.inner.node = inner
                return copy
            }
            nodes[index].published = kept.isEmpty ? nil : kept
        }
        let existing = Set(document.graph.nodes.map(\.id))
        let connections = fragment.connections.compactMap { connection -> Connection? in
            guard let to = nodeIDs[connection.to.node] else { return nil }
            let from = nodeIDs[connection.from.node] ?? (existing.contains(connection.from.node) ? connection.from.node : nil)
            guard let from else { return nil }
            return Connection(
                from: PortRef(node: from, port: connection.from.port), to: PortRef(node: to, port: connection.to.port)
            )
        }
        let usable = fragment.components.filter(canInsert)
        guard usable.count == fragment.components.count else { return nil }

        apply(actionName) { document in
            for component in usable { document.adopt(component) }
            for placement in placements { document.screen.insert(placement.layer, into: placement.parent) }
            for node in nodes { document.graph.add(node) }
            for connection in connections { document.graph.connect(from: connection.from, to: connection.to) }
        }
        return (placements.map(\.layer.id), nodes.map(\.id))
    }

    public func duplicateSelectedLayers() { insert(fragmentOfSelectedLayers(), actionName: "Duplicate") }
    public func duplicateSelectedPatches() { insert(fragmentOfSelectedPatches(), actionName: "Duplicate") }

    // MARK: Pasteboard

    /// Puts `fragment` on the pasteboard. False when there was nothing to put there.
    @discardableResult
    func copyToPasteboard(_ fragment: DocumentFragment) -> Bool {
        guard !fragment.isEmpty, let data = try? JSONEncoder().encode(fragment) else { return false }
        let pasteboard = self.pasteboard
        pasteboard.clearContents()
        pasteboard.setData(data, forType: Self.pasteboardType)
        // Best-effort plain-text copy: the com.tango.fragment item above is what Paste reads.
        if let text = DocumentFragment.plainText(of: fragment) {
            pasteboard.setString(text, forType: .string)
        }
        return true
    }

    /// Cut: copies the selected patches and deletes them, but only when something was
    /// copied. A patch bound to a view (an Interaction) cannot be copied without its view,
    /// and is not deleted as if it had been. False when nothing happened.
    @discardableResult
    func cutSelectedPatches() -> Bool {
        let fragment = fragmentOfSelectedPatches()
        guard copyToPasteboard(fragment) else { return false }
        // Only what went to the pasteboard is deleted: a patch bound to a view left behind
        // (or the screen's own patch) stays.
        let copiedViews = Set(fragment.layers.map(\.id))
        let copiedNodes = Set(fragment.nodes.map(\.id))
        let doomed = selectedNodes.filter { id in
            guard let node = document.graph.node(id) else { return false }
            if node.kind == PatchKind.view { return node.layerID.map(copiedViews.contains) ?? false }
            return copiedNodes.contains(id)
        }
        deletePatches(doomed)
        return true
    }

    @discardableResult
    func pasteFromPasteboard() -> Bool {
        guard let data = pasteboard.data(forType: Self.pasteboardType),
              let fragment = try? JSONDecoder().decode(DocumentFragment.self, from: data)
        else { return false }
        return insert(fragment)
    }

    /// Moves a layer to a new place among its siblings. `index` counts from the back.
    public func moveLayer(_ id: LayerID, in parent: LayerID, to index: Int) {
        guard let container = document.layer(parent),
              let current = container.children.firstIndex(where: { $0.id == id })
        else { return }
        let target = min(max(index > current ? index - 1 : index, 0), container.children.count - 1)
        guard target != current else { return }
        apply("Reorder View") { document in
            document.screen.update(parent) { parent in
                let layer = parent.children.remove(at: current)
                parent.children.insert(layer, at: target)
            }
        }
    }
}


extension DocumentFragment {
    /// The largest plain-text copy written beside the fragment. A bigger selection is copied
    /// for Paste only, so Copy stays quick and clipboard history stays small.
    static let plainTextLimit = 1 << 20

    /// What a redacted input reads in the plain-text copy.
    static let redacted = Value.text("<redacted>")

    /// Pretty-printed JSON of `fragment` for text editors and prompts: no assets, and no
    /// input that usually carries a key (`isSecretInput`), since every app and clipboard
    /// history can read plain text. Nil when it would pass `plainTextLimit`.
    static func plainText(of fragment: DocumentFragment) -> String? {
        var shown = fragment
        shown.assets = nil
        for index in shown.nodes.indices {
            for (port, value) in shown.nodes[index].inputs {
                guard case let .text(text) = value, !text.isEmpty else { continue }
                if isSecretInput(port) {
                    shown.nodes[index].inputs[port] = redacted
                } else if port == "url", let query = text.firstIndex(of: "?") {
                    shown.nodes[index].inputs[port] = .text(text[..<query] + "?<redacted>")
                }
            }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(shown), data.count <= plainTextLimit else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Inputs left out of the plain-text copy: a Network Request's headers and query, and
    /// any input whose name says it holds a credential. A plain `key` (Key Press's key, an
    /// object's key) is not one.
    static func isSecretInput(_ port: String) -> Bool {
        let name = port.lowercased().filter { $0.isLetter }
        if name == "headers" || name == "query" { return true }
        return ["apikey", "accesskey", "token", "secret", "password", "authorization"].contains { name.contains($0) }
    }
}

