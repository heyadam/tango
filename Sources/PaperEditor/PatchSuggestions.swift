import PaperEngine
import PaperModel
import Foundation

struct PatchSuggestion: Identifiable {
    // Common pairs from the bundled examples also work in an empty graph.
    static let pairs = [
        ("spring.value", "transition.progress"), ("easing.value", "transition.progress"),
        ("if.value", "spring.target"), ("pan.panning", "spring.hold"), ("tap.tapped", "eitherPulse.a"),
        ("pan.translation", "splitPoint.point"), ("splitPoint.x", "momentum.value"),
        ("makeColor.color", "view.fill"), ("momentum.position", "view.x"),
        ("transition.value", "view.opacity"), ("snapshot.image", "imageInfo.image"),
        ("cloneView.image", "view.image"), ("textSize.height", "view.height"),
    ]

    let kind: String
    let name: String
    let port: String
    let label: String
    let valueType: PortType?
    let score: Int
    static let exactMatch = 20
    static let exampleWeight = 8
    var recommended: Bool { score >= Self.exactMatch + Self.exampleWeight }
    var id: String { kind }
}

extension DocumentStore {
    /// Suggestions use port signatures, never the person's values or document names.
    func suggestions(at ref: PortRef, output: Bool) -> [PatchSuggestion] {
        let graph = document.graph
        guard output || graph.connection(into: ref) == nil, let endpoint = graph.node(ref.node) else { return [] }
        let ports = registry.ports(for: endpoint, sceneInputs: [ref.port])
        guard let selected = output ? ports.output(ref.port) : ports.input(ref.port) else { return [] }
        let kinds = Dictionary(graph.nodes.map { ($0.id, $0.kind) }, uniquingKeysWith: { a, _ in a })
        var examples: [String: Int] = [:]
        for cable in graph.connections {
            let fixed = output ? cable.from : cable.to, other = output ? cable.to : cable.from
            if kinds[fixed.node] == endpoint.kind, fixed.port == ref.port, let kind = kinds[other.node] {
                examples[kind + "." + other.port, default: 0] += 1
            }
        }
        let fixed = endpoint.kind + "." + ref.port
        let preferred = Set(PatchSuggestion.pairs.compactMap { pair in
            (output ? pair.0 : pair.1) == fixed ? (output ? pair.1 : pair.0) : nil
        })
        var results: [PatchSuggestion] = []
        for definition in registry.library {
            let kind = definition.kind
            guard !Self.touchPatchKinds.contains(kind), kind != PatchKind.view,
                  kind != PatchKind.componentInput, kind != PatchKind.componentOutput else { continue }
            let type = definition.genericTypes.contains(selected.type) ? selected.type : nil
            let candidate = PatchNode(kind: kind, valueType: type, script: kind == PatchKind.javascript ? Script.template : nil)
            let concrete = registry.ports(for: candidate)
            var best: PatchSuggestion?
            for port in output ? concrete.inputs : concrete.outputs {
                guard Value.canConnect(from: output ? selected.type : port.type, to: output ? port.type : selected.type) else { continue }
                let key = kind + "." + port.id
                let score = (selected.type == port.type ? PatchSuggestion.exactMatch : 0) + (preferred.contains(key) ? 50 : 0)
                    + min(10, examples[key] ?? 0) * PatchSuggestion.exampleWeight + (port.id == ref.port ? 3 : 0)
                if let best, best.score >= score { continue }
                best = PatchSuggestion(kind: kind, name: definition.name, port: port.id,
                    label: port.name + " · " + port.type.displayName, valueType: type, score: score)
            }
            if let best { results.append(best) }
        }
        return results.sorted {
            $0.score != $1.score ? $0.score > $1.score : $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    @discardableResult
    func addSuggestion(_ suggestion: PatchSuggestion, at position: Point2, ref: PortRef, output: Bool) -> NodeID? {
        var graph = document.graph
        guard graph.node(ref.node) != nil, output || graph.connection(into: ref) == nil else { return nil }
        var node = PatchNode(kind: suggestion.kind, position: PatchGrid.snap(position), valueType: suggestion.valueType,
                             script: suggestion.kind == PatchKind.javascript ? Script.template : nil)
        node.home = openView
        graph.add(node)
        let port = PortRef(node: node.id, port: suggestion.port)
        let from = output ? ref : port, to = output ? port : ref
        guard registry.canConnect(from: from, to: to, in: graph) else { return nil }
        graph.connect(from: from, to: to)
        apply("Add Connected Patch") { $0.graph = graph }
        show(node.id)
        return node.id
    }
}
