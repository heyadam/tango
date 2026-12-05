import CoreGraphics
import Foundation
import PaperEngine
import PaperModel

/// What a layout engine is given: the patches to place, in document order, with their
/// sizes and where their ports are, and the cables between them. Nothing of the editor.
public struct PatchLayoutRequest: Sendable {
    public struct Port: Sendable {
        public var id: String
        /// Down from the top of the patch.
        public var y: Double
    }

    public struct Node: Sendable {
        public var id: NodeID
        public var width: Double
        public var height: Double
        public var inputs: [Port]
        public var outputs: [Port]
    }

    public var nodes: [Node]
    /// Only cables with both ends among `nodes`, on ports that are drawn.
    public var cables: [Connection]
}

/// Which engine places the patches an agent adds. `builtin` is what ships; `elk` is elkjs,
/// being tried (TANGO_PATCH_LAYOUT=elk, or papertool's --layout).
public enum PatchArranger: String, CaseIterable, Sendable {
    case builtin
    case elk

    public static var current: PatchArranger =
        ProcessInfo.processInfo.environment["TANGO_PATCH_LAYOUT"].flatMap(PatchArranger.init) ?? .builtin

    /// ELK's options for the whole graph, to try others.
    public static var elkOptions: [String: String] {
        get { ElkLayout.options }
        set { ElkLayout.options = newValue }
    }

    /// How long loading ELK took and its last layout, in seconds, and why it last failed.
    public static var elkReport: (load: Double, last: Double, error: String?) {
        (ElkLayout.shared.loadSeconds, ElkLayout.shared.lastSeconds, ElkLayout.shared.lastError)
    }

    /// A place for every patch of the request, the top left of them all at zero. Not yet
    /// on the grid.
    func positions(for request: PatchLayoutRequest) -> [NodeID: Point2] {
        switch self {
        case .builtin: return PatchArranger.columns(request)
        case .elk: return ElkLayout.shared.layout(request) ?? PatchArranger.columns(request)
        }
    }

    /// Left to right in the order values flow, each column stacked in document order.
    static func columns(_ request: PatchLayoutRequest) -> [NodeID: Point2] {
        let count = request.nodes.count
        // A cable that closes a loop (a counter feeding itself) says nothing about left and
        // right, and following it would push everything off to the far right.
        var back: Set<Connection> = []
        var done: Set<NodeID> = []
        var onPath: Set<NodeID> = []
        func walk(_ id: NodeID) {
            guard !done.contains(id) else { return }
            onPath.insert(id)
            for cable in request.cables where cable.from.node == id {
                if onPath.contains(cable.to.node) { back.insert(cable) } else { walk(cable.to.node) }
            }
            onPath.remove(id)
            done.insert(id)
        }
        for node in request.nodes { walk(node.id) }

        var depth: [NodeID: Int] = [:]
        for _ in 0..<count {
            var changed = false
            for cable in request.cables where !back.contains(cable) {
                let wanted = min((depth[cable.from.node] ?? 0) + 1, count)
                if wanted > (depth[cable.to.node] ?? 0) {
                    depth[cable.to.node] = wanted
                    changed = true
                }
            }
            if !changed { break }
        }
        var positions: [NodeID: Point2] = [:]
        var columns: [Int: Double] = [:]
        // Document order keeps related patches together within a column.
        for node in request.nodes {
            let column = depth[node.id] ?? 0
            let top = columns[column] ?? 0
            positions[node.id] = Point2(x: Double(column) * (PatchGrid.nodeWidth + 72), y: top)
            columns[column] = top + node.height + PatchGrid.gap
        }
        return positions
    }
}

/// How good a level's layout is, by what can be counted.
public struct PatchLayoutMetrics: Sendable {
    public var patches = 0
    public var cables = 0
    /// Pairs of cables that cross.
    public var crossings = 0
    /// Times a cable runs over a patch that is not at either of its ends.
    public var throughPatches = 0
    /// Pairs of patches that overlap.
    public var overlaps = 0
    /// Cables that run right to left.
    public var backward = 0
    public var cableLength = 0.0
    public var width = 0.0
    public var height = 0.0
    public var offGrid = 0

    public init() {}

    public static func + (a: PatchLayoutMetrics, b: PatchLayoutMetrics) -> PatchLayoutMetrics {
        var sum = a
        sum.patches += b.patches
        sum.cables += b.cables
        sum.crossings += b.crossings
        sum.throughPatches += b.throughPatches
        sum.overlaps += b.overlaps
        sum.backward += b.backward
        sum.cableLength += b.cableLength
        sum.width = max(a.width, b.width)
        sum.height = max(a.height, b.height)
        sum.offGrid += b.offGrid
        return sum
    }
}

extension DocumentStore {
    /// The levels of the graph: the screen's own, then each container's.
    public var patchLevels: [LayerID?] {
        [nil] + document.screen.flattened
            .filter { $0.id != document.screen.id && $0.kind.canHaveChildren }.map { Optional($0.id) }
    }

    func layoutRequest(for nodes: [PatchNode]) -> PatchLayoutRequest {
        let ids = Set(nodes.map(\.id))
        var drawn: Set<PortRef> = []
        var requested: [PatchLayoutRequest.Node] = []
        for node in nodes {
            let layout = PatchLayout(node: node, ports: visiblePorts(for: node))
            let top = layout.frame.minY
            var inputs: [PatchLayoutRequest.Port] = [], outputs: [PatchLayoutRequest.Port] = []
            for (index, port) in layout.ports.inputs.enumerated() {
                drawn.insert(PortRef(node: node.id, port: port.id))
                inputs.append(PatchLayoutRequest.Port(id: port.id, y: Double(layout.inputPort(index).y - top)))
            }
            for (index, port) in layout.ports.outputs.enumerated() {
                drawn.insert(PortRef(node: node.id, port: port.id))
                outputs.append(PatchLayoutRequest.Port(id: port.id, y: Double(layout.outputPort(index).y - top)))
            }
            requested.append(PatchLayoutRequest.Node(
                id: node.id, width: Double(layout.size.width), height: Double(layout.size.height),
                inputs: inputs, outputs: outputs
            ))
        }
        let cables = document.graph.connections.filter {
            ids.contains($0.from.node) && ids.contains($0.to.node) && drawn.contains($0.from) && drawn.contains($0.to)
        }
        return PatchLayoutRequest(nodes: requested, cables: cables)
    }

    /// Lays patches out level by level: each level of the graph is its own space, so what
    /// is placed in one goes below what that level already had. Every patch of a level
    /// lays the level out afresh.
    public func arrangePatches(_ ids: Set<NodeID>, with arranger: PatchArranger = .current) {
        guard !ids.isEmpty else { return }
        for container in patchLevels {
            let level = document.levelGraph(of: container).nodes
            let mine = level.filter { ids.contains($0.id) }
            guard !mine.isEmpty else { continue }
            let before = level.filter { !ids.contains($0.id) }
            var origin = Point2(x: 60, y: 60)
            if !before.isEmpty {
                let bottom = before.map { $0.position.y + PatchLayout(node: $0, ports: visiblePorts(for: $0)).size.height }.max() ?? 60
                origin = PatchGrid.snap(Point2(x: before.map(\.position.x).min() ?? 60, y: bottom + 24))
            }
            let placed = arranger.positions(for: layoutRequest(for: mine))
            let left = placed.values.map(\.x).min() ?? 0, top = placed.values.map(\.y).min() ?? 0
            apply("Arrange Patches") { document in
                for (id, position) in placed {
                    let snapped = PatchGrid.snap(Point2(x: position.x - left, y: position.y - top))
                    document.graph.update(id) { $0.position = Point2(x: origin.x + snapped.x, y: origin.y + snapped.y) }
                }
            }
        }
    }

    /// Counts what is wrong with one level's layout as it is drawn.
    public func patchLayoutMetrics(inLevel container: LayerID?) -> PatchLayoutMetrics {
        let level = document.levelGraph(of: container)
        var layouts: [NodeID: PatchLayout] = [:]
        for node in level.nodes { layouts[node.id] = PatchLayout(node: node, ports: visiblePorts(for: node)) }
        var metrics = PatchLayoutMetrics()
        metrics.patches = level.nodes.count
        let frames = level.nodes.compactMap { node in layouts[node.id].map { (node.id, $0.frame) } }
        if let first = frames.first {
            let all = frames.dropFirst().reduce(first.1) { $0.union($1.1) }
            metrics.width = Double(all.width)
            metrics.height = Double(all.height)
        }
        for (index, a) in frames.enumerated() {
            for b in frames[(index + 1)...] where a.1.insetBy(dx: 1, dy: 1).intersects(b.1) { metrics.overlaps += 1 }
        }
        metrics.offGrid = level.nodes.filter { PatchGrid.snap($0.position) != $0.position }.count

        // A cable as it is drawn (`PatchEditorView.Cable`), in short straight pieces.
        struct Drawn { var cable: Connection; var points: [CGPoint]; var box: CGRect }
        var drawn: [Drawn] = []
        for cable in level.connections {
            guard let from = layouts[cable.from.node]?.outputPortCenter(id: cable.from.port),
                  let to = layouts[cable.to.node]?.inputPortCenter(id: cable.to.port) else { continue }
            let reach = max(36, abs(to.x - from.x) / 2)
            let c1 = CGPoint(x: from.x + reach, y: from.y), c2 = CGPoint(x: to.x - reach, y: to.y)
            let points = (0...32).map { step -> CGPoint in
                let t = CGFloat(step) / 32, u = 1 - t
                let a = u * u * u, b = 3 * u * u * t, c = 3 * u * t * t, d = t * t * t
                return CGPoint(x: a * from.x + b * c1.x + c * c2.x + d * to.x, y: a * from.y + b * c1.y + c * c2.y + d * to.y)
            }
            let xs = points.map(\.x), ys = points.map(\.y)
            let box = CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
            drawn.append(Drawn(cable: cable, points: points, box: box))
            metrics.cables += 1
            if to.x < from.x { metrics.backward += 1 }
            metrics.cableLength += zip(points, points.dropFirst()).reduce(0.0) { $0 + Double(hypot($1.1.x - $1.0.x, $1.1.y - $1.0.y)) }
            for (id, frame) in frames where id != cable.from.node && id != cable.to.node {
                let inside = frame.insetBy(dx: 2, dy: 2)
                guard inside.intersects(box.insetBy(dx: -1, dy: -1)) else { continue }
                if zip(points, points.dropFirst()).contains(where: { PatchLayoutMetrics.segment($0, $1, meets: inside) }) {
                    metrics.throughPatches += 1
                }
            }
        }
        for (index, a) in drawn.enumerated() {
            for b in drawn[(index + 1)...] {
                // Two cables out of one port, or into one, fan out: they do not cross.
                guard a.cable.from != b.cable.from, a.cable.to != b.cable.to,
                      a.box.insetBy(dx: -1, dy: -1).intersects(b.box) else { continue }
                let crosses = zip(a.points, a.points.dropFirst()).contains { p in
                    zip(b.points, b.points.dropFirst()).contains { q in PatchLayoutMetrics.crosses(p.0, p.1, q.0, q.1) }
                }
                if crosses { metrics.crossings += 1 }
            }
        }
        return metrics
    }
}

extension PatchLayoutMetrics {
    static func crosses(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint) -> Bool {
        func side(_ p: CGPoint, _ q: CGPoint, _ r: CGPoint) -> CGFloat { (q.x - p.x) * (r.y - p.y) - (q.y - p.y) * (r.x - p.x) }
        let d1 = side(c, d, a), d2 = side(c, d, b), d3 = side(a, b, c), d4 = side(a, b, d)
        return ((d1 > 0 && d2 < 0) || (d1 < 0 && d2 > 0)) && ((d3 > 0 && d4 < 0) || (d3 < 0 && d4 > 0))
    }

    static func segment(_ a: CGPoint, _ b: CGPoint, meets rect: CGRect) -> Bool {
        if rect.contains(a) || rect.contains(b) { return true }
        let corners = [
            CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
            CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY),
        ]
        return (0..<4).contains { crosses(a, b, corners[$0], corners[($0 + 1) % 4]) }
    }
}
