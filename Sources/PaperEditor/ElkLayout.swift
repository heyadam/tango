import Foundation
import JavaScriptCore
import PaperModel

/// ELK's layered layout (elkjs, `Elk/elk.bundled.js`), run in a JavaScript context of its
/// own: a patch's script has a quarter of a second (`Script.Watchdog`), and loading ELK
/// alone can take a good part of that. The default engine (`PatchArranger`); the builtin
/// layout stands in when this gives no answer.
final class ElkLayout {
    static let shared = ElkLayout()

    /// The options the whole graph is laid out with. `papertool arrange --elk key=value`
    /// changes them, to try others.
    static var options: [String: String] = [
        "elk.algorithm": "layered",
        "elk.direction": "RIGHT",
        "elk.padding": "[top=0,left=0,bottom=0,right=0]",
        // A patch's own gaps: 24 below one, 72 to the next column.
        "elk.spacing.nodeNode": "24",
        "elk.layered.spacing.nodeNodeBetweenLayers": "72",
        // Room a cable takes where it passes a column, in grid units so patches stay on it.
        "elk.spacing.edgeNode": "12",
        "elk.spacing.edgeEdge": "12",
        "elk.layered.spacing.edgeNodeBetweenLayers": "12",
        "elk.layered.spacing.edgeEdgeBetweenLayers": "12",
        "elk.separateConnectedComponents": "true",
        "elk.spacing.componentComponent": "48",
        // The order patches were added in breaks ties, so the same graph lays out the same
        // way twice, and a loop is cut where the builtin layout cuts it.
        "elk.layered.considerModelOrder.strategy": "NODES_AND_EDGES",
        "elk.layered.cycleBreaking.strategy": "DEPTH_FIRST",
        // Of ELK's ways to place patches within a column, the one that left the gallery's
        // graphs with the fewest crossings and the shortest cables.
        "elk.layered.nodePlacement.strategy": "NETWORK_SIMPLEX",
    ]

    /// How long loading ELK took, and the last layout, in seconds.
    private(set) var loadSeconds = 0.0
    private(set) var lastSeconds = 0.0
    /// What went wrong the last time a layout could not be made.
    private(set) var lastError: String?

    private var context: JSContext?
    private var unusable = false
    private var requests = 0

    // ELK's bundle looks for a global object by these names, and its stand-in for a Web
    // Worker answers through setTimeout: JavaScriptCore alone has neither. Timers are kept
    // and run by `__pump`, so a layout finishes before `layout` returns.
    private static let prelude = """
    var self = globalThis;
    var __timers = [];
    function setTimeout(run) { __timers.push(run); return __timers.length; }
    function clearTimeout() {}
    """
    private static let driver = """
    var __elk = new ELK();
    var __out = null;
    // Each layout carries an id, and only its own answer is kept: one that gave up can
    // still settle during a later pump, and its patches would be read as the new ones.
    var __request = 0;
    function __start(json, id) {
        __out = null;
        __request = id;
        __elk.layout(JSON.parse(json)).then(
            function (graph) { if (__request === id) { __out = JSON.stringify({ id: id, nodes: __flat(graph.children || [], 0, 0, []) }); } },
            function (error) { if (__request === id) { __out = JSON.stringify({ id: id, error: String((error && error.message) || error) }); } });
    }
    // A group's patches come back relative to the group: these are made absolute.
    function __flat(nodes, dx, dy, into) {
        nodes.forEach(function (n) {
            var x = dx + n.x, y = dy + n.y;
            if (n.children && n.children.length) { __flat(n.children, x, y, into); } else { into.push({ id: n.id, x: x, y: y }); }
        });
        return into;
    }
    function __pump() { var run = __timers; __timers = []; run.forEach(function (f) { f(); }); return __out; }
    """

    private func loaded() -> JSContext? {
        if let context { return context }
        guard !unusable else { return nil }
        let start = ContinuousClock.now
        guard let url = Bundle.module.url(forResource: "elk.bundled", withExtension: "js", subdirectory: "Elk"),
              let source = try? String(contentsOf: url, encoding: .utf8),
              let made = JSContext() else {
            unusable = true
            lastError = "elk.bundled.js is missing"
            return nil
        }
        var thrown: String?
        made.exceptionHandler = { _, exception in thrown = exception?.toString() }
        made.evaluateScript(ElkLayout.prelude)
        made.evaluateScript(source, withSourceURL: url)
        made.evaluateScript(ElkLayout.driver)
        if let thrown {
            unusable = true
            lastError = thrown
            return nil
        }
        made.exceptionHandler = { [weak self] _, exception in self?.lastError = exception?.toString() }
        loadSeconds = (ContinuousClock.now - start) / .seconds(1)
        context = made
        return made
    }

    /// Loads ELK now if it is not yet.
    func warm() { _ = loaded() }

    /// A place for every patch, or nil when ELK could not be loaded or gave no answer.
    func layout(_ request: PatchLayoutRequest) -> [NodeID: Point2]? {
        let padding = request.groupPadding
        guard padding.top.isFinite, padding.left.isFinite, padding.bottom.isFinite, padding.right.isFinite,
              request.nodes.allSatisfy({ node in
                  node.width.isFinite && node.height.isFinite &&
                  node.inputs.allSatisfy { $0.y.isFinite } && node.outputs.allSatisfy { $0.y.isFinite }
              }) else {
            lastError = "ELK needs finite patch sizes, port positions, and group padding"
            return nil
        }
        guard !request.nodes.isEmpty else { return [:] }
        guard let context = loaded() else { return nil }
        let start = ContinuousClock.now
        lastError = nil

        var names: [String: NodeID] = [:]
        var inputs: [PortRef: String] = [:], outputs: [PortRef: String] = [:]
        func patch(_ index: Int, _ node: PatchLayoutRequest.Node) -> [String: Any] {
            let name = "n\(index)"
            names[name] = node.id
            var ports: [[String: Any]] = []
            for (row, port) in node.inputs.enumerated() {
                let id = "\(name).i\(row)"
                inputs[PortRef(node: node.id, port: port.id)] = id
                ports.append(["id": id, "x": 0, "y": port.y, "width": 0, "height": 0, "layoutOptions": ["elk.port.side": "WEST"]])
            }
            for (row, port) in node.outputs.enumerated() {
                let id = "\(name).o\(row)"
                outputs[PortRef(node: node.id, port: port.id)] = id
                ports.append(["id": id, "x": node.width, "y": port.y, "width": 0, "height": 0, "layoutOptions": ["elk.port.side": "EAST"]])
            }
            return [
                "id": name, "width": node.width, "height": node.height, "ports": ports,
                "layoutOptions": ["elk.portConstraints": "FIXED_POS"],
            ]
        }
        // A group is a node of its own with its patches (and inner groups) inside, where its
        // first patch is in order; its padding is the room a comment keeps round what it holds.
        let tree = request.groupTree()
        let boxOptions = ["elk.padding": "[top=\(padding.top),left=\(padding.left),bottom=\(padding.bottom),right=\(padding.right)]"]
        var made: [NodeID: [String: Any]] = [:]
        for (index, node) in request.nodes.enumerated() { made[node.id] = patch(index, node) }
        func children(of container: Int?) -> [[String: Any]] {
            var out: [[String: Any]] = []
            var seen: Set<Int> = []
            for node in request.nodes {
                let path = tree.path(to: tree.innermost[node.id])
                let next: Int?
                if let container {
                    guard let at = path.firstIndex(of: container) else { continue }
                    next = at + 1 < path.count ? path[at + 1] : nil
                } else {
                    next = path.first
                }
                if let group = next {
                    guard seen.insert(group).inserted else { continue }
                    out.append(["id": "g\(group)", "layoutOptions": boxOptions, "children": children(of: group)])
                } else if let patch = made[node.id] {
                    out.append(patch)
                }
            }
            return out
        }
        let children = children(of: nil)
        let edges: [[String: Any]] = request.cables.enumerated().compactMap { index, cable in
            guard let from = outputs[cable.from], let to = inputs[cable.to] else { return nil }
            return ["id": "e\(index)", "sources": [from], "targets": [to]]
        }
        var options = ElkLayout.options
        // Cables between groups are then laid out with the rest, not group by group.
        if !tree.isEmpty { options["elk.hierarchyHandling"] = options["elk.hierarchyHandling"] ?? "INCLUDE_CHILDREN" }
        let graph: [String: Any] = ["id": "root", "layoutOptions": options, "children": children, "edges": edges]
        guard JSONSerialization.isValidJSONObject(graph),
              let data = try? JSONSerialization.data(withJSONObject: graph),
              let json = String(data: data, encoding: .utf8) else {
            lastError = "The ELK graph could not be encoded as JSON"
            return nil
        }

        requests += 1
        let id = requests
        context.objectForKeyedSubscript("__start")?.call(withArguments: [json, id])
        // Each return to Swift lets the promises that are ready run; each pump runs the
        // timers they left. A layout takes two or three rounds.
        var answer: String?
        for _ in 0..<200 {
            guard let out = context.objectForKeyedSubscript("__pump")?.call(withArguments: []), out.isString else { continue }
            answer = out.toString()
            break
        }
        lastSeconds = (ContinuousClock.now - start) / .seconds(1)
        guard let answer, let reply = try? JSONSerialization.jsonObject(with: Data(answer.utf8)) as? [String: Any] else {
            lastError = lastError ?? "ELK gave no answer"
            return nil
        }
        guard (reply["id"] as? NSNumber)?.intValue == id else {
            lastError = "ELK answered another layout"
            return nil
        }
        guard let nodes = reply["nodes"] as? [[String: Any]] else {
            lastError = reply["error"] as? String ?? "ELK gave no patches"
            return nil
        }
        var positions: [NodeID: Point2] = [:]
        for node in nodes {
            guard let name = node["id"] as? String, let id = names[name],
                  let x = (node["x"] as? NSNumber)?.doubleValue, let y = (node["y"] as? NSNumber)?.doubleValue,
                  x.isFinite, y.isFinite else { continue }
            positions[id] = Point2(x: x, y: y)
        }
        guard positions.count == request.nodes.count else {
            lastError = "ELK placed \(positions.count) of \(request.nodes.count) patches"
            return nil
        }
        return positions
    }
}
