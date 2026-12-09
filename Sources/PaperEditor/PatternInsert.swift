import Foundation
import PaperEngine
import PaperGallery
import PaperModel

/// Inserting a gallery pattern into an open document (spec 7.11). A pattern is a whole
/// prototype made for one screen, so it comes in as a new screen after the others, named
/// after it: the views it holds, the patches kept at its top level, its comments and its
/// design tools. A pattern with screens of its own (Screens and Flows) brings each of them
/// as a screen, with the flows between them. Everything gets fresh ids, and it is one undo
/// step, files included.
extension DocumentStore {
    /// Reads the pattern's file and inserts it. Returns the screens it made.
    @discardableResult
    public func insertPattern(_ item: GalleryItem) throws -> [LayerID] {
        insertPattern(try item.load(), title: item.title)
    }

    /// Inserts `package` as new screens and selects them. Inside a component the editor goes
    /// back out first: a component has no screens. Returns the screens made (none when the
    /// pattern holds no views).
    @discardableResult
    public func insertPattern(_ package: DocumentPackage, title: String) -> [LayerID] {
        insertPattern(package, title: title) { makeScreen(name: $0) }
    }

    @discardableResult
    func insertPattern(
        _ package: DocumentPackage,
        title: String,
        createScreen: (String) -> LayerID?
    ) -> [LayerID] {
        let pattern = package.document
        let root = pattern.screen
        guard !root.children.isEmpty else { return [] }
        while scope != nil { exitComponent() }
        var made: [LayerID: LayerID] = [:]
        transaction("Insert \(title)") {
            let before = fullDocument
            let hadCanvas = showsCanvas
            // The pattern's own screens, or the pattern itself as one.
            let sources = root.pages.isEmpty ? [root] : root.pages
            let shouldAdoptSize = document.screen.children.isEmpty
                && document.screen.properties[.size] == nil
                && document.graph.nodes.allSatisfy({ $0.layerID == document.screen.id })
            for source in sources {
                let name = source.id == root.id ? title : source.name
                guard let page = createScreen(uniqueLayerName(name)) else { break }
                made[source.id] = page
            }
            guard made.count == sources.count else {
                apply("Insert \(title)") { $0 = before }
                showsCanvas = hadCanvas
                made.removeAll()
                return
            }
            let (renamed, relocatedExisting) = bringAssets(package.assets)
            if !relocatedExisting.isEmpty {
                apply("Insert \(title)") { doc in
                    doc.screen = Self.renamingAllAssets(doc.screen, relocatedExisting)
                    doc.graph.nodes = doc.graph.nodes.map { DocumentFragment.renamingSound(in: $0, relocatedExisting) }
                    for index in doc.components.indices {
                        doc.components[index].root = Self.renamingAllAssets(doc.components[index].root, relocatedExisting)
                        doc.components[index].graph.nodes = doc.components[index].graph.nodes.map { DocumentFragment.renamingSound(in: $0, relocatedExisting) }
                    }
                }
            }
            // Adopt the pattern's device size when inserting into an unsized blank document.
            if shouldAdoptSize, let patternSize = root.properties[.size] {
                apply("Insert \(title)") { $0.screen.properties[.size] = patternSize }
            }
            place(pattern, onto: made, renamed: renamed, actionName: "Insert \(title)")
        }
        let screens = (root.pages.isEmpty ? [root] : root.pages).compactMap { made[$0.id] }
        guard !screens.isEmpty, screens.allSatisfy({ document.layer($0) != nil }) else { return [] }
        showOnCanvas(Set(screens), title: title)
        return screens
    }

    /// Adds the pattern's files. Returns `(incoming, relocatedExisting)` where `incoming` maps
    /// pattern asset names moved to avoid collisions and `relocatedExisting` maps case-colliding
    /// destination keys moved off canonical `web.` names so runtime lookups keep exact keys.
    private func bringAssets(_ carried: [String: Data]) -> (incoming: [String: String], relocatedExisting: [String: String]) {
        var incoming: [String: String] = [:]
        var relocatedExisting: [String: String] = [:]
        let carriedKeys = Set(carried.keys)
        for (name, data) in carried.sorted(by: { $0.key < $1.key }) {
            if WebAssetNames.isWebAsset(name) {
                // `web.` asset keys are ASCII; non-ASCII APFS normalization collisions are out of scope here.
                let existing = assets[name] != nil
                    ? name
                    : assets.keys.first { $0.caseInsensitiveCompare(name) == .orderedSame }
                if existing == nil {
                    assets[name] = data
                    registerUndoWithStep { self.registerUndoOfAsset(name, data: data) }
                } else if existing == name {
                    continue
                } else if let existing, let existingData = assets[existing] {
                    if existingData == data {
                        assets.removeValue(forKey: existing)
                        assets[name] = data
                        relocatedExisting[existing] = name
                        registerUndoWithStep {
                            self.registerUndoOfRelocatedAsset(existing: existing, existingData: existingData, moved: nil, canonical: name, data: data)
                        }
                    } else {
                        let moved = uniqueAssetName(for: existing, avoiding: carriedKeys)
                        assets.removeValue(forKey: existing)
                        assets[moved] = existingData
                        assets[name] = data
                        relocatedExisting[existing] = moved
                        registerUndoWithStep {
                            self.registerUndoOfRelocatedAsset(existing: existing, existingData: existingData, moved: moved, canonical: name, data: data)
                        }
                    }
                }
            } else {
                let before = Set(assets.keys)
                let given = addAsset(data, named: name)
                if given != name { incoming[name] = given }
                if !before.contains(given) { registerUndoWithStep { self.registerUndoOfAsset(given, data: data) } }
            }
        }
        return (incoming, relocatedExisting)
    }

    private func uniqueAssetName(for file: String, avoiding extra: Set<String> = []) -> String {
        let url = URL(fileURLWithPath: file)
        let stem = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension.isEmpty ? "" : ".\(url.pathExtension)"
        var count = 2
        while true {
            let candidate = "\(stem) \(count)\(ext)"
            let conflictsWithAssets = assets.keys.contains { $0.caseInsensitiveCompare(candidate) == .orderedSame }
            let conflictsWithExtra = extra.contains { $0.caseInsensitiveCompare(candidate) == .orderedSame }
            if !conflictsWithAssets, !conflictsWithExtra { return candidate }
            count += 1
        }
    }

    private func registerUndoOfRelocatedAsset(
        existing: String, existingData: Data, moved: String?, canonical: String, data: Data
    ) {
        undoManager?.registerUndo(withTarget: self) { store in
            MainActor.assumeIsolated {
                store.assets[canonical] = nil
                if let moved { store.assets[moved] = nil }
                store.assets[existing] = existingData
                store.undoManager?.registerUndo(withTarget: store) { store in
                    MainActor.assumeIsolated {
                        store.assets.removeValue(forKey: existing)
                        if let moved { store.assets[moved] = existingData }
                        store.assets[canonical] = data
                        store.registerUndoOfRelocatedAsset(
                            existing: existing, existingData: existingData, moved: moved, canonical: canonical, data: data
                        )
                    }
                }
            }
        }
    }

    /// The one change that fills the screens `made` (pattern screen to new screen here) with
    /// a fresh copy of the pattern. Patches and comments that land at the top level of this
    /// graph move together under what was already there.
    private func place(_ pattern: Document, onto made: [LayerID: LayerID], renamed: [String: String], actionName: String) {
        let root = pattern.screen
        let paged = !root.pages.isEmpty
        let target = document
        // The pattern's root is a new screen, or (when it has screens) this document's root.
        var layerIDs = made
        if paged { layerIDs[root.id] = target.screen.id }
        func copy(_ layer: Layer) -> Layer {
            var clone = layer
            clone.id = LayerID()
            layerIDs[layer.id] = clone.id
            clone.children = layer.children.map(copy)
            return clone
        }
        let sources = paged ? root.pages : [root]
        var contents: [LayerID: Layer] = [:]
        for source in sources {
            guard let page = made[source.id], var screen = target.layer(page) else { continue }
            let renamedSource = Self.renamingAllAssets(source, renamed)
            if paged {
                // A screen keeps all it is (fill, arrangement, a shader) under its new name.
                let name = screen.name
                screen = renamedSource
                screen.id = page
                screen.name = name
            } else {
                for property in Self.screenProperties {
                    if let value = renamedSource.properties[property] { screen.properties[property] = value }
                }
            }
            screen.children = renamedSource.children.map(copy)
            contents[page] = screen
        }
        // What floats over a pattern's screens floats over these too.
        let floating = paged ? root.children.filter { !$0.isPage }.map {
            copy(Self.renamingAllAssets($0, renamed))
        } : []

        // Patches kept at the pattern's top level are kept in its screen, or at the top here.
        let top: LayerID? = paged ? nil : made[root.id]
        func home(_ old: LayerID?) -> LayerID? {
            guard let old, old != root.id else { return top }
            return layerIDs[old] ?? top
        }
        let viewNodes = Dictionary(
            target.graph.nodes.filter { $0.kind == PatchKind.view }.compactMap { node in node.layerID.map { ($0, node.id) } },
            uniquingKeysWith: { first, _ in first }
        )
        var nodeIDs: [NodeID: NodeID] = [:]
        var replaced: [PatchNode] = []
        var added: [PatchNode] = []
        for node in pattern.graph.nodes {
            var clone = DocumentFragment.renamingSound(in: node, renamed)
            if let layer = node.layerID {
                guard let mapped = layerIDs[layer] else { continue }
                if node.kind == PatchKind.view, let existing = viewNodes[mapped] {
                    // A new screen already has its patch here; this document's root keeps its own.
                    nodeIDs[node.id] = existing
                    if mapped != target.screen.id {
                        // A pattern's screen brings its patch as it was; a pattern's root only
                        // where its patch stood and what it published, not the root's ports.
                        var kept = paged ? clone : (target.graph.node(existing) ?? clone)
                        kept.id = existing
                        kept.layerID = mapped
                        kept.home = nil
                        kept.position = node.position
                        kept.published = node.published
                        replaced.append(kept)
                    }
                    continue
                }
                clone.layerID = mapped
                clone.home = node.home == nil ? nil : home(node.home)
            } else {
                clone.home = home(node.home)
            }
            clone.id = NodeID()
            nodeIDs[node.id] = clone.id
            added.append(clone)
        }
        func republish(_ node: PatchNode) -> PatchNode {
            guard let published = node.published else { return node }
            var copy = node
            let kept = published.compactMap { port -> PublishedPort? in
                guard let inner = nodeIDs[port.inner.node] else { return nil }
                var moved = port
                moved.inner.node = inner
                return moved
            }
            copy.published = kept.isEmpty ? nil : kept
            return copy
        }
        replaced = replaced.map(republish)
        added = added.map(republish)
        let targetRootNodeID = viewNodes[target.screen.id]
        let connections = pattern.graph.connections.compactMap { connection -> Connection? in
            guard let from = nodeIDs[connection.from.node], let to = nodeIDs[connection.to.node] else { return nil }
            // Preserve existing cables into the destination device root: conflicting pattern root cables drop on paged insert.
            if paged, to == targetRootNodeID,
               target.graph.connection(into: PortRef(node: to, port: connection.to.port)) != nil {
                return nil
            }
            return Connection(from: PortRef(node: from, port: connection.from.port), to: PortRef(node: to, port: connection.to.port))
        }
        var comments = pattern.graph.comments.map { comment -> GraphComment in
            var copy = comment
            copy.id = UUID()
            copy.home = home(comment.home)
            return copy
        }
        var names = Set(target.graph.tools.map(\.name))
        let tools = pattern.graph.tools.map { tool -> DesignTool in
            let name = Self.unique(tool.name, among: names)
            names.insert(name)
            let originals = Dictionary(
                tool.originals.compactMap { key, value in nodeIDs[key].map { ($0, value) } }, uniquingKeysWith: { first, _ in first }
            )
            return DesignTool(name: name, controls: tool.controls.compactMap { nodeIDs[$0] }, originals: originals)
        }
        let components = pattern.components.map { component -> ComponentDefinition in
            var copy = component
            copy.root = Self.renamingAllAssets(copy.root, renamed)
            copy.graph.nodes = copy.graph.nodes.map { DocumentFragment.renamingSound(in: $0, renamed) }
            return copy
        }

        // What shows at the top level here moves as one block under what was there.
        let screensHere = Set(made.values)
        let floatingIDs = Set(floating.map(\.id))
        func atTop(_ node: PatchNode) -> Bool {
            if let layer = node.layerID { return screensHere.contains(layer) || floatingIDs.contains(layer) || layer == target.screen.id }
            return node.home == nil
        }
        let topNodes = Set((replaced + added).filter(atTop).map(\.id))
        let lefts = (replaced + added).filter { topNodes.contains($0.id) }.map(\.position.x) + comments.filter { $0.home == nil }.map(\.origin.x)
        let tops = (replaced + added).filter { topNodes.contains($0.id) }.map(\.position.y) + comments.filter { $0.home == nil }.map(\.origin.y)
        if let left = lefts.min(), let upper = tops.min() {
            let spot = spotAtTop(skipping: Set(made.values.compactMap { viewNodes[$0] }))
            let dx = spot.x - left, dy = spot.y - upper
            func moved(_ node: PatchNode) -> PatchNode {
                guard topNodes.contains(node.id) else { return node }
                var copy = node
                copy.position = Point2(x: node.position.x + dx, y: node.position.y + dy)
                return copy
            }
            replaced = replaced.map(moved)
            added = added.map(moved)
            for index in comments.indices where comments[index].home == nil {
                comments[index].origin = Point2(x: comments[index].origin.x + dx, y: comments[index].origin.y + dy)
            }
        }

        apply(actionName) { document in
            for component in components { document.adopt(component) }
            for (page, screen) in contents { document.screen.update(page) { $0 = screen } }
            document.screen.children.append(contentsOf: floating)
            for node in replaced {
                guard let index = document.graph.nodes.firstIndex(where: { $0.id == node.id }) else { continue }
                document.graph.nodes[index] = node
            }
            for node in added { document.graph.add(node) }
            for connection in connections { document.graph.connect(from: connection.from, to: connection.to) }
            document.graph.comments.append(contentsOf: comments)
            document.graph.tools.append(contentsOf: tools)
        }
    }

    /// A place at the top level of the graph under everything there but `skipping`, as
    /// `freeSpot` finds one.
    private func spotAtTop(skipping: Set<NodeID>) -> Point2 {
        let graph = document.levelGraph(of: nil)
        let nodes = graph.nodes.filter { !skipping.contains($0.id) }
        guard !nodes.isEmpty || !graph.comments.isEmpty else { return Point2(x: 60, y: 60) }
        let left = (nodes.map(\.position.x) + graph.comments.map(\.origin.x)).min() ?? 60
        let bottom = (nodes.map { node in
            node.position.y + PatchLayout(node: node, ports: visiblePorts(for: node)).size.height
        } + graph.comments.map { $0.origin.y + $0.size.height }).max() ?? 60
        return PatchGrid.snap(Point2(x: left, y: bottom + 48))
    }

    private static func renamingAllAssets(_ layer: Layer, _ renamed: [String: String]) -> Layer {
        guard !renamed.isEmpty else { return layer }
        return Self.renamingSceneAssets(DocumentFragment.renaming(layer, renamed), renamed)
    }

    /// Renames scene environment, object texture, and object model-value asset references.
    private static func renamingSceneAssets(_ layer: Layer, _ renamed: [String: String]) -> Layer {
        guard !renamed.isEmpty else { return layer }
        var copy = layer
        if var scene = copy.scene {
            if case let .text(env)? = scene.values["environment"], let next = renamed[env] {
                scene.values["environment"] = .text(next)
            }
            for index in scene.objects.indices {
                if case let .text(tex)? = scene.objects[index].values["texture"], let next = renamed[tex] {
                    scene.objects[index].values["texture"] = .text(next)
                }
                if case let .text(model)? = scene.objects[index].values["model"], let next = renamed[model] {
                    scene.objects[index].values["model"] = .text(next)
                }
            }
            copy.scene = scene
        }
        copy.children = copy.children.map { renamingSceneAssets($0, renamed) }
        return copy
    }

    private static func unique(_ base: String, among names: Set<String>) -> String {
        guard names.contains(base) else { return base }
        var index = 2
        while names.contains("\(base) \(index)") { index += 1 }
        return "\(base) \(index)"
    }
}
