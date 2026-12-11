#if canImport(CoreGraphics)
import CoreGraphics
import Foundation
import Synchronization

// Icons drawn with CoreGraphics: what the Mac's and the phone's renderers show. The names,
// the catalogs and the path data (`GlyphPaths`) are in `Icons.swift` and need none of this.

/// An icon drawn from vector shapes: what a Symbol view shows for any set but SF Symbols.
public struct VectorGlyph: @unchecked Sendable {
    /// The box the shapes are drawn in (Lucide's 24-point square, Material's 960).
    public var box: CGRect
    /// Lines, drawn `lineWidth` wide (in the box's units) with round ends and joins.
    public var stroked: CGPath?
    public var lineWidth: Double
    /// Shapes filled whole.
    public var filled: CGPath?

    public init(box: CGRect, stroked: CGPath? = nil, lineWidth: Double = 0, filled: CGPath? = nil) {
        self.box = box
        self.stroked = stroked?.copy()
        self.lineWidth = lineWidth
        self.filled = filled?.copy()
    }

    /// Draws the glyph in one color, fitted into `width` × `height` pixels and centered,
    /// with y down as views are. Nil for a size that is no picture.
    public func image(width: Int, height: Int, color: CGColor) -> CGImage? {
        guard width > 0, height > 0, width <= 8192, height <= 8192, box.width > 0, box.height > 0,
              let context = CGContext(
                  data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { return nil }
        let scale = min(Double(width) / box.width, Double(height) / box.height)
        context.translateBy(x: 0, y: Double(height))
        context.scaleBy(x: 1, y: -1)
        context.translateBy(x: (Double(width) - box.width * scale) / 2, y: (Double(height) - box.height * scale) / 2)
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -box.minX, y: -box.minY)
        context.setFillColor(color)
        context.setStrokeColor(color)
        if let filled {
            context.addPath(filled)
            context.fillPath()
        }
        if let stroked, lineWidth > 0 {
            context.setLineWidth(lineWidth)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            context.addPath(stroked)
            context.strokePath()
        }
        return context.makeImage()
    }
}

extension LucideIcons {
    private struct BuiltPaths: @unchecked Sendable {
        let stroked: CGPath?
        let filled: CGPath?
    }

    private static let built = Mutex<[String: BuiltPaths]>([:])

    /// The icon `name` drawn at a weight, or nil when Lucide has no such icon.
    public static func glyph(_ name: String, weight: Double = 400) -> VectorGlyph? {
        let paths: BuiltPaths
        if let known = built.withLock({ $0[name] }) {
            paths = known
        } else {
            guard let shapes = shapes[name] else { return nil }
            let created = build(shapes)
            let entry = BuiltPaths(stroked: created.stroked, filled: created.filled)
            paths = built.withLock { cache in
                if let existing = cache[name] { return existing }
                cache[name] = entry
                return entry
            }
        }
        return VectorGlyph(
            box: CGRect(x: 0, y: 0, width: boxSize, height: boxSize),
            stroked: paths.stroked, lineWidth: lineWidth(forWeight: weight), filled: paths.filled
        )
    }

    static func build(_ shapes: [String]) -> (stroked: CGPath?, filled: CGPath?) {
        let stroked = CGMutablePath(), filled = CGMutablePath()
        for shape in shapes {
            guard let kind = shape.first else { continue }
            let rest = shape.dropFirst(2)
            let n = SVGPath.numbers(rest)
            switch kind {
            case "p":
                if let path = SVGPath.parse(String(rest)) { stroked.addPath(path) }
            case "c", "C":
                guard n.count >= 3 else { continue }
                let circle = CGRect(x: n[0] - n[2], y: n[1] - n[2], width: n[2] * 2, height: n[2] * 2)
                stroked.addEllipse(in: circle)
                if kind == "C" { filled.addEllipse(in: circle) }
            case "r":
                guard n.count >= 4 else { continue }
                let rect = CGRect(x: n[0], y: n[1], width: n[2], height: n[3])
                let rx = min(max(n.count > 4 ? n[4] : 0, 0), rect.width / 2)
                let ry = min(max(n.count > 5 ? n[5] : rx, 0), rect.height / 2)
                if rx > 0, ry > 0 {
                    stroked.addRoundedRect(in: rect, cornerWidth: rx, cornerHeight: ry)
                } else {
                    stroked.addRect(rect)
                }
            case "l":
                guard n.count >= 4 else { continue }
                stroked.move(to: CGPoint(x: n[0], y: n[1]))
                stroked.addLine(to: CGPoint(x: n[2], y: n[3]))
            case "e":
                guard n.count >= 4 else { continue }
                stroked.addEllipse(in: CGRect(x: n[0] - n[2], y: n[1] - n[3], width: n[2] * 2, height: n[3] * 2))
            case "o", "g":
                guard n.count >= 4 else { continue }
                stroked.move(to: CGPoint(x: n[0], y: n[1]))
                for index in stride(from: 2, to: n.count - 1, by: 2) {
                    stroked.addLine(to: CGPoint(x: n[index], y: n[index + 1]))
                }
                if kind == "g" { stroked.closeSubpath() }
            default: continue
            }
        }
        return (stroked.isEmpty ? nil : stroked.copy(), filled.isEmpty ? nil : filled.copy())
    }
}

extension MaterialSymbols {
    /// A glyph read from the SVG Google serves: the `viewBox` and every path, filled.
    public static func glyph(svg data: Data) -> VectorGlyph? {
        guard let data = pathData(svg: data) else { return nil }
        let box = CGRect(x: data.minX, y: data.minY, width: data.width, height: data.height)
        let filled = CGMutablePath()
        for d in data.filled {
            if let path = SVGPath.parse(d) { filled.addPath(path) }
        }
        return filled.isEmpty ? nil : VectorGlyph(box: box, filled: filled.copy())
    }
}
#endif
