import AppKit
import PaperEngine
import PaperModel

extension DocumentStore {
    /// One level of the graph drawn plainly and whole, for comparing layouts: patches as
    /// boxes with their titles, cables as they curve, comments as outlines. Not the editor's
    /// drawing; `papertool arrange --picture` makes these.
    public func patchLayoutPicture(inLevel container: LayerID?, scale: CGFloat = 0.5) -> NSBitmapImageRep? {
        let level = document.levelGraph(of: container)
        var layouts: [NodeID: PatchLayout] = [:]
        for node in level.nodes { layouts[node.id] = PatchLayout(node: node, ports: visiblePorts(for: node)) }
        var bounds = CGRect.null
        for layout in layouts.values { bounds = bounds.union(layout.frame) }
        for comment in level.comments {
            bounds = bounds.union(CGRect(x: comment.origin.x, y: comment.origin.y, width: comment.size.width, height: comment.size.height))
        }
        guard !bounds.isNull else { return nil }
        bounds = bounds.insetBy(dx: -48, dy: -48)
        // A document can put patches anywhere a number reaches: sized as numbers first, so
        // one too far out is refused, not turned into a whole number that cannot hold it.
        let wide = Double(bounds.width * scale).rounded(.up), tall = Double(bounds.height * scale).rounded(.up)
        guard wide > 0, tall > 0, wide < 16_000, tall < 16_000 else { return nil }
        let width = wide.whole, height = tall.whole
        guard
              let bitmap = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let graphics = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        defer { NSGraphicsContext.restoreGraphicsState() }
        let context = graphics.cgContext
        // Graph coordinates run down; the bitmap's run up.
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: scale, y: -scale)
        context.translateBy(x: -bounds.minX, y: -bounds.minY)
        context.setFillColor(CGColor(gray: 0.11, alpha: 1))
        context.fill(bounds)

        context.setStrokeColor(CGColor(gray: 1, alpha: 0.18))
        context.setLineWidth(2)
        for comment in level.comments {
            let box = CGRect(x: comment.origin.x, y: comment.origin.y, width: comment.size.width, height: comment.size.height)
            context.stroke(box)
        }
        for node in level.nodes {
            guard let layout = layouts[node.id] else { continue }
            let view = node.kind == PatchKind.view
            context.setFillColor(view ? CGColor(red: 0.16, green: 0.42, blue: 0.85, alpha: 1) : CGColor(gray: 0.24, alpha: 1))
            context.addPath(CGPath(roundedRect: layout.frame, cornerWidth: 10, cornerHeight: 10, transform: nil))
            context.fillPath()
        }
        context.setLineWidth(3)
        context.setStrokeColor(CGColor(red: 1, green: 0.78, blue: 0.3, alpha: 0.9))
        for cable in level.connections {
            guard let from = layouts[cable.from.node]?.outputPortCenter(id: cable.from.port),
                  let to = layouts[cable.to.node]?.inputPortCenter(id: cable.to.port) else { continue }
            let reach = max(36, abs(to.x - from.x) / 2)
            context.move(to: from)
            context.addCurve(to: to, control1: CGPoint(x: from.x + reach, y: from.y), control2: CGPoint(x: to.x - reach, y: to.y))
            context.strokePath()
        }
        // Titles last and upright: the context is flipped, so each is drawn in its own.
        for node in level.nodes {
            guard let layout = layouts[node.id] else { continue }
            let title = NSAttributedString(string: self.title(for: node), attributes: [
                .font: NSFont.systemFont(ofSize: 22, weight: .semibold), .foregroundColor: NSColor.white,
            ])
            context.saveGState()
            context.translateBy(x: layout.frame.minX + 10, y: layout.frame.minY + 30)
            context.scaleBy(x: 1, y: -1)
            context.clip(to: CGRect(x: 0, y: -8, width: layout.frame.width - 20, height: 34))
            title.draw(at: .zero)
            context.restoreGState()
        }
        return bitmap
    }
}
