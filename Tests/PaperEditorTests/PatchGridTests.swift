import CoreGraphics
import Testing
import PaperEngine
import PaperGallery
import PaperModel
@testable import PaperEditor

@Suite struct PatchGridTests {
    @Test func snappingRoundsToTheNearestUnit() {
        #expect(PatchGrid.snap(5) == 0)
        #expect(PatchGrid.snap(7) == 12)
        #expect(PatchGrid.snap(-7) == -12)
        #expect(PatchGrid.snap(Point2(x: 61, y: 130)) == Point2(x: 60, y: 132))
    }

    @Test func newPatchesLandOnTheGrid() {
        let store = DocumentStore()
        let first = store.addPatch("switch", at: Point2(x: 47, y: 93))
        let second = store.addPatch("spring")
        for id in [first, second] {
            let position = store.document.graph.node(id)!.position
            #expect(position == PatchGrid.snap(position))
        }
    }

    /// The point of the grid: with patches on it, every port is on it too, so a cable
    /// between two ports at the same height is a straight line.
    @Test func portsOfAPatchOnTheGridAreOnTheGrid() {
        let registry = PatchRegistry.standard
        let unit = CGFloat(PatchGrid.unit)
        let plain = PatchNode(kind: "spring", position: Point2(x: 120, y: 240))
        let attached = PatchNode.interaction(on: LayerID(), position: Point2(x: 120, y: 240))
        for node in [plain, attached] {
            let layout = PatchLayout(node: node, ports: registry.ports(for: node))
            let centers = layout.ports.inputs.indices.map(layout.inputPort) + layout.ports.outputs.indices.map(layout.outputPort)
            #expect(!centers.isEmpty)
            for center in centers {
                #expect(center.x.truncatingRemainder(dividingBy: unit) == 0)
                #expect(center.y.truncatingRemainder(dividingBy: unit) == 0)
            }
            #expect(layout.size.height.truncatingRemainder(dividingBy: unit) == 0)
        }
    }

    @Test func sampleGraphsSitOnTheGrid() {
        let documents = Gallery.items.map { $0.make() }
        for document in documents {
            let graphs = [document.graph] + document.components.map(\.graph)
            for node in graphs.flatMap(\.nodes) { #expect(node.position == PatchGrid.snap(node.position)) }
        }
    }

    @Test func aCableIsMeasuredInEvenPieces() {
        let cable = PatchEditorView.Cable(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 300, y: 120))
        #expect(cable.point(at: 0) == cable.from)
        #expect(cable.point(at: 1) == cable.to)
        let line = cable.polyline(step: 4)
        #expect(line.points.first == cable.from)
        #expect(line.points.last.map { hypot($0.x - cable.to.x, $0.y - cable.to.y) < 0.01 } == true)
        #expect(line.length > 320 && line.length < 360)
        for (a, b) in zip(line.points, line.points.dropFirst()) {
            #expect(hypot(b.x - a.x, b.y - a.y) <= 4.01)
        }
        // A stretch is clipped to the cable, and nothing of it past the end is drawn.
        #expect(line.path(from: -50, to: 40) != nil)
        #expect(line.path(from: line.length + 1, to: line.length + 90) == nil)
        // A stretch holds exactly the points between its ends, found without walking the line.
        func points(_ path: CGPath?) -> [CGPoint] {
            var found: [CGPoint] = []
            path?.applyWithBlock { found.append($0.pointee.points[0]) }
            return found
        }
        for (start, end) in [(0.0, 40.0), (37.5, 210.0), (-20, line.length + 20), (line.length - 3, line.length)] {
            let inside = zip(line.points, line.lengths).filter { $0.1 > max(0, start) && $0.1 < min(line.length, end) }.map(\.0)
            let expected = [line.point(atDistance: start)] + inside + [line.point(atDistance: end)]
            #expect(points(line.path(from: start, to: end)) == expected)
        }
        #expect(line.point(atDistance: 0) == line.points[0])
        #expect(line.point(atDistance: line.lengths[10]) == line.points[10])
    }

    @Test func aStreakCrossesTheWholeCableAndDrainsIntoTheInput() {
        typealias Streak = PatchEditorView.Streak
        let length: CGFloat = 400
        let travel = Streak.travelTime(length: length)
        #expect(Streak.heads(launches: [1], now: 1, length: length) == [0])
        // Halfway through its crossing it is halfway along.
        let middle = Streak.heads(launches: [1], now: 1 + travel / 2, length: length)
        #expect(middle.count == 1 && abs(middle[0] - length / 2) < 0.01)
        // Just past the input its tail is still on the cable; once that is in, it is gone.
        #expect(Streak.heads(launches: [1], now: 1 + travel * 1.05, length: length).count == 1)
        #expect(Streak.heads(launches: [1], now: 1 + Streak.lifetime, length: length).isEmpty)
        // A streak is never sent before it was, and a long cable is not crossed slowly.
        #expect(Streak.heads(launches: [2], now: 1, length: length).isEmpty)
        #expect(Streak.travelTime(length: 5000) <= 0.85)
        #expect(Streak.travelTime(length: 20) >= 0.35)
    }
}
