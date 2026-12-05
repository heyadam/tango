import CoreGraphics
import Foundation
import PaperEngine
import PaperModel

/// What a layout engine is given: the patches to place, in document order, with their
/// sizes and where their ports are, the cables between them, and the groups that are laid
/// out as one box (the patches of a comment). Nothing of the editor.
public struct PatchLayoutRequest: Sendable {
    public struct Port: Sendable {
        public var id: String
        /// Down from the top of the patch.
        public var y: Double

        public init(id: String, y: Double) {
            self.id = id
            self.y = y
        }
    }

    public struct Node: Sendable {
        public var id: NodeID
        public var width: Double
        public var height: Double
        public var inputs: [Port]
        public var outputs: [Port]

        public init(id: NodeID, width: Double, height: Double, inputs: [Port] = [], outputs: [Port] = []) {
            self.id = id
            self.width = width
            self.height = height
            self.inputs = inputs
            self.outputs = outputs
        }
    }

    /// Room kept round a group's patches, inside its box.
    public struct Padding: Sendable, Equatable {
        public var top: Double, left: Double, bottom: Double, right: Double

        public init(top: Double, left: Double, bottom: Double, right: Double) {
            self.top = top
            self.left = left
            self.bottom = bottom
            self.right = right
        }

        /// A comment's margins round what it holds, as `DocumentStore.addComment` draws them:
        /// its title sits in the top one.
        public static let comment = Padding(top: 48, left: 24, bottom: 24, right: 24)
    }

    public var nodes: [Node]
    /// Only cables with both ends among `nodes`, on ports that are drawn.
    public var cables: [Connection]
    /// Patches kept together in a box of their own that nothing else enters. A patch is in
    /// one group at most; ids that are not among `nodes` are ignored.
    public var groups: [[NodeID]]
    public var groupPadding: Padding

    public init(nodes: [Node], cables: [Connection], groups: [[NodeID]] = [], groupPadding: Padding = .comment) {
        self.nodes = nodes
        self.cables = cables
        self.groups = groups
        self.groupPadding = groupPadding
    }
}

/// Which engine places patches: what an agent adds, and Tidy. `elk` is ELK's layered layout
/// (elkjs), the default; `builtin` is columns by how far along the cables a patch is, and
/// stands in whenever ELK cannot answer. TANGO_PATCH_LAYOUT=builtin, or papertool's
/// --layout, picks the other.
public enum PatchArranger: String, CaseIterable, Sendable {
    case builtin
    case elk

    public static var current: PatchArranger =
        ProcessInfo.processInfo.environment["TANGO_PATCH_LAYOUT"].flatMap(PatchArranger.init) ?? .elk

    /// ELK's options for the whole graph, to try others.
    public static var elkOptions: [String: String] {
        get { ElkLayout.options }
        set { ElkLayout.options = newValue }
    }

    /// How long loading ELK took and its last layout, in seconds, and why it last failed.
    public static var elkReport: (load: Double, last: Double, error: String?) {
        (ElkLayout.shared.loadSeconds, ElkLayout.shared.lastSeconds, ElkLayout.shared.lastError)
    }

    /// A place for every patch of the request, the top left of them all at zero (a group's
    /// box included). Not yet on the grid.
    func positions(for request: PatchLayoutRequest) -> [NodeID: Point2] {
        let placed: [NodeID: Point2]
        switch self {
        case .builtin: placed = PatchArranger.blocks(request)
        case .elk: placed = ElkLayout.shared.layout(request) ?? PatchArranger.blocks(request)
        }
        return PatchArranger.fromZero(placed, request)
    }

    /// Moves a layout so the top left of its patches and group boxes is at zero.
    static func fromZero(_ placed: [NodeID: Point2], _ request: PatchLayoutRequest) -> [NodeID: Point2] {
        var left = Double.infinity, top = Double.infinity
        for point in placed.values {
            left = min(left, point.x)
            top = min(top, point.y)
        }
        let padding = request.groupPadding
        let grouped = Set(request.groups.joined())
        for id in placed.keys where grouped.contains(id) {
            guard let point = placed[id] else { continue }
            left = min(left, point.x - padding.left)
            top = min(top, point.y - padding.top)
        }
        guard left.isFinite, top.isFinite else { return placed }
        return placed.mapValues { Point2(x: $0.x - left, y: $0.y - top) }
    }

    /// The builtin layout with groups: each group laid out in columns on its own and boxed,
    /// then the boxes and the other patches laid out in columns together, a box taking the
    /// place of its patches and of the cables in and out of them.
    static func blocks(_ request: PatchLayoutRequest) -> [NodeID: Point2] {
        let present = Set(request.nodes.map(\.id))
        var groupOf: [NodeID: Int] = [:]
        var groups: [[NodeID]] = []
        for group in request.groups {
            let members = group.filter { present.contains($0) && groupOf[$0] == nil }
            guard !members.isEmpty else { continue }
            for id in members { groupOf[id] = groups.count }
            groups.append(members)
        }
        guard !groups.isEmpty else { return columns(request) }
        let padding = request.groupPadding

        // Each group as a block of its own, its patches inside the padding.
        var inside: [[NodeID: Point2]] = []
        var boxes: [PatchLayoutRequest.Node] = []
        for members in groups {
            let ids = Set(members)
            let sub = PatchLayoutRequest(
                nodes: request.nodes.filter { ids.contains($0.id) },
                cables: request.cables.filter { ids.contains($0.from.node) && ids.contains($0.to.node) }
            )
            let placed = columns(sub)
            var right = 0.0, bottom = 0.0
            for node in sub.nodes {
                guard let point = placed[node.id] else { continue }
                right = max(right, point.x + node.width)
                bottom = max(bottom, point.y + node.height)
            }
            inside.append(placed.mapValues { Point2(x: $0.x + padding.left, y: $0.y + padding.top) })
            boxes.append(PatchLayoutRequest.Node(
                id: UUID(), width: right + padding.left + padding.right, height: bottom + padding.top + padding.bottom
            ))
        }

        // The boxes among the other patches, each where its first patch was in order.
        var nodes: [PatchLayoutRequest.Node] = []
        var added: Set<Int> = []
        for node in request.nodes {
            guard let group = groupOf[node.id] else { nodes.append(node); continue }
            if added.insert(group).inserted { nodes.append(boxes[group]) }
        }
        func outer(_ ref: PortRef) -> PortRef {
            groupOf[ref.node].map { PortRef(node: boxes[$0].id, port: ref.port) } ?? ref
        }
        let cables = request.cables.compactMap { cable -> Connection? in
            let from = outer(cable.from), to = outer(cable.to)
            return from.node == to.node ? nil : Connection(from: from, to: to)
        }
        let placed = columns(PatchLayoutRequest(nodes: nodes, cables: cables))

        var positions: [NodeID: Point2] = [:]
        for node in request.nodes {
            if let group = groupOf[node.id] {
                guard let box = placed[boxes[group].id], let at = inside[group][node.id] else { continue }
                positions[node.id] = Point2(x: box.x + at.x, y: box.y + at.y)
            } else if let at = placed[node.id] {
                positions[node.id] = at
            }
        }
        return positions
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
        // A column is as wide as its widest patch (a group's box is wider than a patch),
        // and 72 from the next.
        var widths: [Int: Double] = [:]
        for node in request.nodes {
            let column = depth[node.id] ?? 0
            widths[column] = max(widths[column] ?? 0, node.width)
        }
        var lefts: [Int: Double] = [:]
        var x = 0.0
        for column in widths.keys.sorted() {
            lefts[column] = x
            x += (widths[column] ?? 0) + 72
        }
        var positions: [NodeID: Point2] = [:]
        var tops: [Int: Double] = [:]
        // Document order keeps related patches together within a column.
        for node in request.nodes {
            let column = depth[node.id] ?? 0
            let top = tops[column] ?? 0
            positions[node.id] = Point2(x: lefts[column] ?? 0, y: top)
            tops[column] = top + node.height + PatchGrid.gap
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

    /// Lays out what an agent's edit added, level by level (each level of the graph is its
    /// own space), moving as much of what was there as `scope` allows. Patches the agent
    /// gave a position go in `placed`, not `added`: they stay where they were put. Comments
    /// whose patches move are fitted round them again. Part of the open undo step, or one
    /// of its own ("Arrange Patches").
    public func arrangeAdded(
        _ added: Set<NodeID>, keeping placed: Set<NodeID> = [], scope: PatchLayoutScope = .preferred,
        with arranger: PatchArranger = .current
    ) {
        guard !added.isEmpty else { return }
        var plans: [LevelLayout] = []
        for container in patchLevels {
            let level = document.levelGraph(of: container)
            let new = Set(level.nodes.map(\.id)).intersection(added)
            guard !new.isEmpty else { continue }
            var moving = new
            var placement = Placement.below
            switch scope {
            case .newPatches:
                break
            case .cabledViews:
                // The views the new patches drive or read come with them, so the cables
                // between them are short. The rest of the level stays, and the block goes
                // below it as with new patches alone: a moved view leaves a hole where it
                // was, but filling holes would mean packing the block round what stays, and
                // the point of moving a view is that it ends up beside its patches.
                for cable in level.connections {
                    if new.contains(cable.from.node) { moving.insert(cable.to.node) }
                    if new.contains(cable.to.node) { moving.insert(cable.from.node) }
                }
                let views = Set(level.nodes.filter { $0.kind == PatchKind.view }.map(\.id))
                moving = moving.filter { new.contains($0) || views.contains($0) }
            case .wholeLevel:
                // Everything; the level's top left stays where it was.
                moving = Set(level.nodes.map(\.id))
                placement = .inPlace
            }
            moving.subtract(placed)
            if let plan = layout(level, moving: moving, new: new, placement: placement, with: arranger) { plans.append(plan) }
        }
        apply("Arrange Patches") { document in
            for plan in plans { plan.write(into: &document) }
        }
    }

    /// Lays a level of the graph out afresh as one undo step: all of it, or with two or more
    /// of its patches in `selection`, only those (among themselves, the block where their top
    /// left was and clear of the rest). The top left stays where it was, so nothing jumps.
    /// A comment goes with the patches inside it; one that holds a patch that is not moving
    /// stays, and so do its patches.
    public func tidyPatches(inLevel container: LayerID?, only selection: Set<NodeID>? = nil, with arranger: PatchArranger = .current) {
        let level = document.levelGraph(of: container)
        var moving = Set(level.nodes.map(\.id))
        if let selection, moving.intersection(selection).count >= 2 { moving.formIntersection(selection) }
        guard let plan = layout(level, moving: moving, new: [], placement: .inPlace, with: arranger) else { return }
        apply("Tidy Patches") { plan.write(into: &$0) }
    }

    /// The patches Patch > Tidy Patches lays out in the open level: the selected ones when
    /// two or more of them are there, else all of the level's.
    public var patchesToTidy: Set<NodeID> {
        let all = Set(levelGraph.nodes.map(\.id))
        let selected = all.intersection(selectedNodes)
        return selected.count >= 2 ? selected : all
    }

    /// Whether Tidy Patches has anything to do: two patches at least in the open level.
    public var canTidyOpenLevel: Bool { levelGraph.nodes.count >= 2 }

    /// Patch > Tidy Patches: lays out the level the graph shows (only the selection when two
    /// or more of its patches are selected) as one undo step. The graph comes into view (in
    /// Agent mode it is in the summoned pane), and after a whole level it is fitted, as the
    /// level can end up a different shape; a tidied selection stays where it was, in sight.
    public func tidyOpenLevel(with arranger: PatchArranger = .current) {
        guard canTidyOpenLevel else { return }
        let selection = patchesToTidy
        let whole = selection.count == levelGraph.nodes.count
        tidyPatches(inLevel: openView, only: whole ? nil : selection, with: arranger)
        if whole { showAllPatches() } else { bringGraphIntoView() }
    }

    /// Where a laid-out block goes.
    enum Placement {
        /// Below the patches that stay, at their left edge.
        case below
        /// Where the top left of what moves was.
        case inPlace
    }

    /// Where one level's patches and comments go.
    struct LevelLayout {
        var positions: [NodeID: Point2] = [:]
        var comments: [UUID: (origin: Point2, size: Size2)] = [:]

        func write(into document: inout Document) {
            for (id, position) in positions { document.graph.update(id) { $0.position = position } }
            for index in document.graph.comments.indices {
                guard let box = comments[document.graph.comments[index].id] else { continue }
                document.graph.comments[index].origin = box.origin
                document.graph.comments[index].size = box.size
            }
        }
    }

    /// What each comment of a level holds: by the rule dragging a comment uses, the patches
    /// wholly inside its box; and a patch no comment holds that way whose title is inside
    /// one, with the smallest such. A patch that has grown since its comment was drawn round
    /// it (more ports) still belongs to it, and the box is fitted round all of it afterwards.
    func commentContents(_ comments: [GraphComment], frames: [(NodeID, CGRect)]) -> [(comment: GraphComment, nodes: [NodeID])] {
        func box(_ comment: GraphComment) -> CGRect {
            CGRect(x: comment.origin.x, y: comment.origin.y, width: comment.size.width, height: comment.size.height)
        }
        var held = comments.map { comment in (comment: comment, nodes: frames.filter { box(comment).contains($0.1) }.map(\.0)) }
        let inside = Set(held.flatMap(\.nodes))
        for (id, frame) in frames where !inside.contains(id) {
            let title = CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: CGFloat(PatchGrid.titleHeight))
            let around = held.indices.filter { box(held[$0].comment).contains(title) }
            guard let smallest = around.min(by: {
                held[$0].comment.size.width * held[$0].comment.size.height < held[$1].comment.size.width * held[$1].comment.size.height
            }) else { continue }
            held[smallest].nodes.append(id)
        }
        return held
    }

    /// Lays out `moving` patches of a level, with the comments that hold only moving patches
    /// as groups, and says where everything goes. Nil when nothing moves.
    ///
    /// A comment that holds a patch that stays stays too, with all it holds: moving part of
    /// it would leave its box round patches that are no longer together. A patch in several
    /// comments (nested ones) is grouped with the smallest; each comment is then fitted round
    /// everything it held, so an outer one may come out covering more than before. A comment
    /// that holds nothing stays where it is; the block keeps clear of it only when it goes
    /// below what stays.
    func layout(_ level: Graph, moving wanted: Set<NodeID>, new: Set<NodeID>, placement: Placement, with arranger: PatchArranger) -> LevelLayout? {
        var frames: [(NodeID, CGRect)] = []
        for node in level.nodes { frames.append((node.id, PatchLayout(node: node, ports: visiblePorts(for: node)).frame)) }
        let frame = Dictionary(frames, uniquingKeysWith: { a, _ in a })
        var moving = wanted.intersection(frame.keys)

        // What each comment held before anything moved.
        let held = commentContents(level.comments, frames: frames)
        var changed = true
        while changed {
            changed = false
            for entry in held where !entry.nodes.isEmpty && !moving.isSuperset(of: entry.nodes) {
                let before = moving.count
                moving.subtract(entry.nodes)
                if moving.count != before { changed = true }
            }
        }
        guard !moving.isEmpty else { return nil }
        let carried = held.filter { !$0.nodes.isEmpty && moving.isSuperset(of: $0.nodes) }
        // Each patch with the smallest comment round it.
        var smallest: [NodeID: (area: Double, index: Int)] = [:]
        for (index, entry) in carried.enumerated() {
            let area = entry.comment.size.width * entry.comment.size.height
            for id in entry.nodes where area < smallest[id]?.area ?? .infinity { smallest[id] = (area, index) }
        }
        let groups = carried.indices.map { index in
            level.nodes.map(\.id).filter { smallest[$0]?.index == index }
        }.filter { !$0.isEmpty }

        let nodes = level.nodes.filter { moving.contains($0.id) }
        var request = layoutRequest(for: nodes)
        request.groups = groups
        let placed = arranger.positions(for: request)
        var relative: [NodeID: CGRect] = [:]
        for node in nodes {
            guard let size = frame[node.id]?.size else { continue }
            let at = PatchGrid.snap(placed[node.id] ?? Point2(x: 0, y: 0))
            relative[node.id] = CGRect(x: at.x, y: at.y, width: Double(size.width), height: Double(size.height))
        }
        func box(round ids: [NodeID], in frames: [NodeID: CGRect]) -> CGRect? {
            let rects = ids.compactMap { frames[$0] }
            guard let first = rects.first else { return nil }
            let bounds = rects.dropFirst().reduce(first) { $0.union($1) }
            let margin = PatchLayoutRequest.Padding.comment
            return CGRect(
                x: bounds.minX - margin.left, y: bounds.minY - margin.top,
                width: bounds.width + margin.left + margin.right, height: bounds.height + margin.top + margin.bottom
            )
        }
        let boxes = carried.compactMap { entry in box(round: entry.nodes, in: relative).map { (entry.comment.id, $0) } }
        let items = Array(relative.values) + boxes.map(\.1)
        guard let firstItem = items.first else { return nil }
        let block = items.dropFirst().reduce(firstItem) { $0.union($1) }

        // What stays, and the top left the block would like.
        let staying = frames.filter { !moving.contains($0.0) }.map(\.1)
        let carriedIDs = Set(carried.map(\.comment.id))
        let fixedComments = held.filter { !carriedIDs.contains($0.comment.id) }
        func rect(_ comment: GraphComment) -> CGRect {
            CGRect(x: comment.origin.x, y: comment.origin.y, width: comment.size.width, height: comment.size.height)
        }
        var obstacles = staying + fixedComments.filter { !$0.nodes.isEmpty }.map { rect($0.comment) }
        var origin: CGPoint
        let wereThere = frames.filter { moving.contains($0.0) && !new.contains($0.0) }.map(\.1)
            + held.filter { carriedIDs.contains($0.comment.id) }.map { rect($0.comment) }
        if placement == .below, let first = staying.first {
            let bottom = staying.dropFirst().reduce(first) { $0.union($1) }
            origin = CGPoint(x: bottom.minX, y: bottom.maxY + PatchGrid.gap)
            obstacles += fixedComments.filter { $0.nodes.isEmpty }.map { rect($0.comment) }
        } else if let first = wereThere.first {
            let before = wereThere.dropFirst().reduce(first) { $0.union($1) }
            origin = before.origin
        } else {
            origin = CGPoint(x: 60, y: 60)
        }
        origin = CGPoint(x: PatchGrid.snap(Double(origin.x)), y: PatchGrid.snap(Double(origin.y)))
        // A patch can be so far out that a number there no longer tells one grid line from
        // the next, and a block laid out from it would land in one heap. Back to the start.
        if abs(origin.x) > 1e9 || abs(origin.y) > 1e9 { origin = CGPoint(x: 60, y: 60) }

        // Down, past anything that stays and is in the way.
        for _ in 0...obstacles.count {
            let dx = origin.x - block.minX, dy = origin.y - block.minY
            var down: CGFloat = 0
            for item in items {
                let moved = item.offsetBy(dx: dx, dy: dy)
                for obstacle in obstacles where moved.insetBy(dx: 1, dy: 1).intersects(obstacle) {
                    down = max(down, obstacle.maxY + CGFloat(PatchGrid.gap) - moved.minY)
                }
            }
            guard down > 0 else { break }
            origin.y = CGFloat(PatchGrid.snapUp(Double(origin.y + down)))
        }

        let dx = Double(origin.x - block.minX), dy = Double(origin.y - block.minY)
        var result = LevelLayout()
        for (id, frame) in relative {
            result.positions[id] = Point2(x: (Double(frame.minX) + dx).clampedFinite, y: (Double(frame.minY) + dy).clampedFinite)
        }
        for (id, box) in boxes {
            result.comments[id] = (
                Point2(x: (Double(box.minX) + dx).clampedFinite, y: (Double(box.minY) + dy).clampedFinite),
                Size2(width: Double(box.width), height: Double(box.height))
            )
        }
        return result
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

/// How much of what was there an agent's edit may move when its new patches are laid out
/// (`DocumentStore.arrangeAdded`). A patch the agent gave a position stays in every one.
public enum PatchLayoutScope: String, CaseIterable, Sendable {
    /// Only the new patches move, as a block below what the level had.
    case newPatches
    /// The new patches and the views' patches they are cabled to, as a block below the rest.
    case cabledViews
    /// Every level the edit added patches to is laid out afresh, where it was.
    case wholeLevel

    /// Where the person's choice is kept.
    public static let preferenceKey = "patchLayoutScope"
    /// The defaults it is kept in; a test gives its own so the person's are never written.
    public static var defaults: UserDefaults = .standard

    /// The person's choice, `cabledViews` until they make one.
    public static var preferred: PatchLayoutScope {
        get { defaults.string(forKey: preferenceKey).flatMap(PatchLayoutScope.init) ?? .cabledViews }
        set { defaults.set(newValue.rawValue, forKey: preferenceKey) }
    }

    /// The order the choices are offered in: the default first, then from most moved to least.
    public static let menuOrder: [PatchLayoutScope] = [.cabledViews, .wholeLevel, .newPatches]

    /// The choice as the composer's menu names it, finishing "When an agent adds patches, lay out".
    public var title: String {
        switch self {
        case .cabledViews: "New patches and their views"
        case .wholeLevel: "Whole level"
        case .newPatches: "New patches only"
        }
    }

    /// The line under the title: what stays where it was.
    public var detail: String {
        switch self {
        case .cabledViews: "Moves the views they are cabled to beside them"
        case .wholeLevel: "Tidies every patch in the level they went into"
        case .newPatches: "Leaves every patch that was there where it is"
        }
    }
}
