import Foundation
import PaperModel

/// A single walk for all coordinate readers. Missing repetitions keep their row numbers.
struct ViewCoordinates {
    struct Space {
        let size: Size2
        let transform: CGAffineTransform
        func offset(_ anchor: Point2) -> CGPoint {
            CGPoint(x: size.width * anchor.x, y: size.height * anchor.y)
        }
    }

    private var spaces: [LayerID: [Int: Space]] = [:]
    private var counts: [LayerID: Int] = [:]
    private var names: [String: Set<LayerID>] = [:]
    private let root: LayerID

    init(_ tree: ResolvedLayer) {
        root = tree.id
        visit(tree, transform: .identity)
    }

    private mutating func visit(_ layer: ResolvedLayer, transform: CGAffineTransform) {
        spaces[layer.id, default: [:]][layer.instance] = Space(size: layer.size, transform: transform)
        counts[layer.id] = max(counts[layer.id] ?? 0, layer.instance + 1)
        names[layer.name, default: []].insert(layer.id)
        for child in layer.children { visit(child, transform: child.transformToParent.concatenating(transform)) }
    }

    func rows(_ id: LayerID, inputs: [[Value]]) -> [[Value]] {
        guard inputs.count == 5, !inputs.contains(where: \.isEmpty) else { return [] }
        let count = max(counts[id] ?? 1, inputs.map(\.count).max() ?? 1)
        let invalid: [Value] = [.point(.zero), .bool(false), .text(id.uuidString)]
        return (0..<count).map { row in
            func input(_ i: Int) -> Value { inputs[i][row % inputs[i].count] }
            let key = input(1).textValue
            let named = names[key]
            let other = key.isEmpty ? root : UUID(uuidString: key) ?? (named?.count == 1 ? named?.first : nil)
            guard let other, let here = spaces[id]?[row % (counts[id] ?? 1)],
                  let there = spaces[other]?[row % (counts[other] ?? 1)] else { return invalid }
            let reverse = input(4).boolValue
            let (from, to) = reverse ? (there, here) : (here, there)
            let t = to.transform
            let determinant = t.a * t.d - t.b * t.c
            guard determinant.isFinite, abs(determinant) > 1e-12 else { return invalid }
            let p = input(0).pointValue
            let start = from.offset(input(reverse ? 3 : 2).pointValue)
            let end = to.offset(input(reverse ? 2 : 3).pointValue)
            let point = CGPoint(x: p.x + start.x, y: p.y + start.y)
                .applying(from.transform).applying(t.inverted())
            let x = point.x - end.x, y = point.y - end.y
            guard x.isFinite, y.isFinite else { return invalid }
            return [.point(Point2(x: x, y: y)), .bool(true), .text(id.uuidString)]
        }
    }
}

public struct PictureInfo: Sendable {
    public var width: Double
    public var height: Double
    public var scale: Double
    public var color: ColorValue
    public init(width: Double, height: Double, scale: Double, color: ColorValue) {
        self.width = width
        self.height = height
        self.scale = scale
        self.color = color
    }
}
