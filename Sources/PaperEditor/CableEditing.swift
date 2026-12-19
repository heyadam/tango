import Foundation
import PaperEngine
import PaperModel

extension DocumentStore {
    enum CableEdit {
        case insert(Connection, Point2)
        case replace(NodeID)
    }

    // Component ports and broadcasters can have consumers outside this graph.
    // A tool also keeps reset values by control ID, specific to its kind.
    func canReplacePatch(_ node: PatchNode) -> Bool {
        ![PatchKind.view, PatchKind.componentInput, PatchKind.componentOutput, "broadcast"].contains(node.kind)
            && !document.graph.tools.contains { $0.controls.contains(node.id) }
    }

    /// Check both halves on a copy, including generic type adoption. Never steal a wired input.
    func spliced(_ cable: Connection, through node: PatchNode) -> Graph? {
        guard canReplacePatch(node) else { return nil }
        return spliced(cable, through: node, in: document.graph)
    }

    private func spliced(_ cable: Connection, through node: PatchNode, in original: Graph) -> Graph? {
        guard original.connection(into: cable.to) == cable, node.kind != PatchKind.view,
              node.id != cable.from.node, node.id != cable.to.node else { return nil }
        var base = original
        if base.node(node.id) == nil { base.add(node) }
        base.disconnect(input: cable.to)
        guard let upstream = base.node(cable.from.node), let downstream = base.node(cable.to.node) else { return nil }
        let fromType = registry.ports(for: upstream, sceneInputs: []).output(cable.from.port)?.type
        let toType = registry.ports(for: downstream, sceneInputs: [cable.to.port]).input(cable.to.port)?.type
        // Prefer direct matches over implicit conversions, preserving declaration order within a tier.
        func preferred(_ ports: [PaperEngine.Port], type: PortType?) -> [PaperEngine.Port] {
            ports.filter { $0.type == type } + ports.filter { $0.type != type }
        }
        for input in preferred(registry.ports(for: node).inputs, type: fromType) {
            let target = PortRef(node: node.id, port: input.id)
            guard base.connection(into: target) == nil, base.publication(of: target, output: false) == nil else { continue }
            var trial = base
            adoptType(of: cable.from, for: target, in: &trial)
            guard registry.canConnect(from: cable.from, to: target, in: trial),
                  let adapted = trial.node(node.id) else { continue }
            for output in preferred(registry.ports(for: adapted).outputs, type: toType) {
                let source = PortRef(node: node.id, port: output.id)
                guard registry.canConnect(from: source, to: cable.to, in: trial) else { continue }
                trial.connect(from: cable.from, to: target)
                trial.connect(from: source, to: cable.to)
                return trial
            }
        }
        return nil
    }

    // An attached patch inherits its level from the view. A replacement needs an explicit home.
    private func replacementHome(_ old: PatchNode) -> LayerID? {
        guard let layer = old.layerID else { return old.home }
        let doc = document
        let level = doc.level(showing: [layer])
        return level == doc.screen.id ? nil : level
    }

    /// Preserve identity and fan-out. Match IDs first, then unused ports of the same type.
    private func replacing(_ old: PatchNode, with kind: String, in original: Graph, home: LayerID?) -> Graph? {
        guard old.kind != kind else { return nil }
        var graph = original
        var node = PatchNode(kind: kind, position: old.position)
        node.id = old.id
        node.name = old.name
        node.home = home
        node.source = old.source
        if kind == PatchKind.javascript { node.script = Script.template }
        if let definition = registry.definition(kind), definition.genericTypes.contains(registry.valueType(for: old)) {
            node.valueType = registry.valueType(for: old)
        }
        let before = registry.ports(for: old), after = registry.ports(for: node)
        for input in after.inputs where before.input(input.id)?.type == input.type {
            node.inputs[input.id] = old.inputs[input.id]
        }
        graph.update(old.id) { $0 = node }
        let cables = graph.connections.filter { $0.to.node == old.id || $0.from.node == old.id }
        for cable in cables { graph.disconnect(input: cable.to) }
        func mapping(output: Bool) -> [PortRef: PortRef]? {
            let ports = output ? before.outputs : before.inputs
            var available = output ? after.outputs : after.inputs
            let used = Set(cables.map { output ? $0.from : $0.to })
            var mapping: [PortRef: PortRef] = [:]
            for exact in [true, false] {
                for port in ports {
                    let ref = PortRef(node: old.id, port: port.id)
                    let published = graph.publication(of: ref, output: output) != nil
                    guard (used.contains(ref) || published), mapping[ref] == nil else { continue }
                    if let i = available.firstIndex(where: { $0.type == port.type && (!exact || $0.id == port.id) }) {
                        let new = available.remove(at: i)
                        mapping[ref] = PortRef(node: node.id, port: new.id)
                    } else if published { return nil }
                }
            }
            return mapping
        }
        guard let inputs = mapping(output: false), let outputs = mapping(output: true) else { return nil }
        for cable in cables {
            guard let from = cable.from.node == old.id ? outputs[cable.from] : cable.from,
                  let to = cable.to.node == old.id ? inputs[cable.to] : cable.to else { return nil }
            if from.node == to.node {
                // Preserve existing feedback even though the editor disallows drawing a new self-cable.
                guard let source = after.output(from.port), let target = after.input(to.port),
                      Value.canConnect(from: source.type, to: target.type) else { return nil }
            } else if !registry.canConnect(from: from, to: to, in: graph) { return nil }
            graph.connect(from: from, to: to)
        }
        return graph
    }

    /// Probe just the affected neighborhood, once per picker. Commit always rechecks the live document.
    func compatiblePatches(for edit: CableEdit) -> [PatchDefinition] {
        let graph = document.graph
        let cables: [Connection]
        let home: LayerID?
        var ids = Set<NodeID>()
        switch edit {
        case let .insert(cable, _):
            guard graph.connection(into: cable.to) == cable else { return [] }
            cables = [cable]
            home = openView
        case let .replace(id):
            guard let old = graph.node(id), canReplacePatch(old) else { return [] }
            home = replacementHome(old)
            ids.insert(id)
            cables = graph.connections.filter { $0.from.node == id || $0.to.node == id }
            for holder in graph.nodes where holder.published?.contains(where: { $0.inner.node == id }) == true {
                ids.insert(holder.id)
            }
        }
        for cable in cables {
            ids.insert(cable.from.node)
            ids.insert(cable.to.node)
        }
        let local = Graph(nodes: graph.nodes.filter { ids.contains($0.id) }, connections: cables)
        return registry.library.filter { proposedEdit(edit, kind: $0.kind, in: local, home: home) != nil }
    }

    func proposedEdit(_ edit: CableEdit, kind: String) -> (Graph, NodeID)? {
        let graph = document.graph
        if case let .replace(id) = edit {
            guard let old = graph.node(id), canReplacePatch(old) else { return nil }
            return proposedEdit(edit, kind: kind, in: graph, home: replacementHome(old))
        }
        return proposedEdit(edit, kind: kind, in: graph, home: openView)
    }

    private func proposedEdit(_ edit: CableEdit, kind: String, in original: Graph, home: LayerID?) -> (Graph, NodeID)? {
        guard !Self.touchPatchKinds.contains(kind), registry.definition(kind) != nil,
              ![PatchKind.view, PatchKind.componentInput, PatchKind.componentOutput].contains(kind) else { return nil }
        switch edit {
        case let .insert(cable, position):
            var node = PatchNode(kind: kind, position: PatchGrid.snap(position))
            node.home = home
            if kind == PatchKind.javascript { node.script = Script.template }
            guard let graph = spliced(cable, through: node, in: original) else { return nil }
            return (graph, node.id)
        case let .replace(id):
            guard let old = original.node(id), let graph = replacing(old, with: kind, in: original, home: home) else { return nil }
            return (graph, id)
        }
    }

    func commitEdit(_ edit: CableEdit, kind: String) {
        guard let (graph, id) = proposedEdit(edit, kind: kind) else { return }
        var placed = graph
        if case .insert = edit, var node = graph.node(id) {
            // Short cables rarely leave a card's width between endpoints. Keep the existing
            // layout and try the first clear row below the click.
            let ports = registry.ports(for: node)
            let occupied = levelGraph.nodes.map { PatchLayout(node: $0, ports: visiblePorts(for: $0)).frame }
            for frame in occupied.sorted(by: { $0.maxY < $1.maxY }) {
                if PatchLayout(node: node, ports: ports).frame.intersects(frame.insetBy(dx: -12, dy: -12)) {
                    node.position.y = PatchGrid.snapUp(frame.maxY + 12)
                }
            }
            placed.update(id) { $0.position = node.position }
        }
        let action = document.graph.node(id) == nil ? "Insert Patch" : "Replace Patch"
        apply(action) { $0.graph = placed }
        show(id)
    }

    func bypassing(_ id: NodeID) -> Graph? {
        var graph = document.graph
        guard let node = graph.node(id), canReplacePatch(node),
              !graph.nodes.contains(where: { $0.published?.contains { $0.inner.node == id } == true }) else { return nil }
        let incoming = graph.connections.filter { $0.to.node == id }
        let outgoing = graph.connections.filter { $0.from.node == id }
        guard incoming.count == 1, !outgoing.isEmpty, Set(outgoing.map(\.from)).count == 1 else { return nil }
        graph.remove(id)
        for cable in outgoing {
            guard registry.canConnect(from: incoming[0].from, to: cable.to, in: graph) else { return nil }
            graph.connect(from: incoming[0].from, to: cable.to)
        }
        return graph
    }

    func removeAndReconnect(_ id: NodeID) {
        guard let graph = bypassing(id) else { return }
        apply("Remove and Reconnect") { $0.graph = graph }
    }
}
