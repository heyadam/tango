import AppKit
import PaperModel

/// The edges and corners of the docked Viewer's screen in Resizable mode. Dragging one resizes
/// the screen inside the pane, which keeps its size. The screen stays centred on its stage, so
/// it grows on both sides at once and the dragged edge stays under the pointer.
///
/// A drag changes only the sides it moves: the other keeps its size. The screen keeps the scale
/// it is drawn at from the press on (`pinnedScale`), so a screen drawn smaller than its size
/// (larger than the pane) follows the pointer too, and nothing jumps when the drag ends. The
/// scale is let go when the stage changes size, and the screen is fitted to it again.
///
/// It covers the stage but takes the mouse only in a thin band along the screen's edges
/// (`hitTest`), so everything else reaches the prototype.
final class DockedScreenHandles: NSView {
    struct Edges: OptionSet, Hashable {
        let rawValue: Int
        static let left = Edges(rawValue: 1)
        static let right = Edges(rawValue: 2)
        static let top = Edges(rawValue: 4)
        static let bottom = Edges(rawValue: 8)
    }

    /// How far a handle reaches outside the screen and into it, and a corner outside it.
    static let outside: CGFloat = 8
    static let inside: CGFloat = 4
    static let corner: CGFloat = 14
    /// The smallest side of a Resizable screen, in its points.
    static let smallest: CGFloat = 200

    /// The screen's frame, in this view's coordinates.
    var screenFrame: NSRect = .zero {
        didSet {
            guard screenFrame != oldValue else { return }
            updateTrackingAreas()
            needsDisplay = true
        }
    }

    /// The largest the screen may be drawn: the stage, less its padding.
    var limit: NSSize = .zero
    /// The screen's size in its own points.
    var screenSize = Size2(width: 1, height: 1)

    /// The scale the screen keeps from a drag's press until the stage changes size, and the
    /// stage it was taken on. `ViewerRowView.place` draws the screen at it while it fits.
    var pinnedScale: CGFloat?
    var pinnedLimit: NSSize = .zero

    var onBegin: (() -> Void)?
    var onResize: ((Size2) -> Void)?
    var onEnd: (() -> Void)?

    private var hovered: Edges = [] { didSet { if hovered != oldValue { needsDisplay = true } } }
    private struct Drag {
        let edges: Edges
        let start: NSPoint
        let view: NSSize
        let size: Size2
        let scale: CGFloat
    }
    private var drag: Drag?

    var isDragging: Bool { drag != nil }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Where each handle takes the mouse.
    func regions() -> [(edges: Edges, rect: NSRect)] {
        let f = screenFrame
        let o = Self.outside, i = Self.inside, c = Self.corner
        guard f.width > c * 2, f.height > c * 2 else { return [] }
        let side = c + i
        return [
            ([.left, .bottom], NSRect(x: f.minX - c, y: f.minY - c, width: side, height: side)),
            ([.right, .bottom], NSRect(x: f.maxX - i, y: f.minY - c, width: side, height: side)),
            ([.left, .top], NSRect(x: f.minX - c, y: f.maxY - i, width: side, height: side)),
            ([.right, .top], NSRect(x: f.maxX - i, y: f.maxY - i, width: side, height: side)),
            (.left, NSRect(x: f.minX - o, y: f.minY + i, width: o + i, height: f.height - i * 2)),
            (.right, NSRect(x: f.maxX - i, y: f.minY + i, width: o + i, height: f.height - i * 2)),
            (.bottom, NSRect(x: f.minX + i, y: f.minY - o, width: f.width - i * 2, height: o + i)),
            (.top, NSRect(x: f.minX + i, y: f.maxY - i, width: f.width - i * 2, height: o + i)),
        ]
    }

    func edges(at point: NSPoint) -> Edges {
        regions().first { $0.rect.contains(point) }?.edges ?? []
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, let superview else { return nil }
        return edges(at: convert(point, from: superview)).isEmpty ? nil : self
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        for region in regions() {
            addTrackingArea(NSTrackingArea(
                rect: region.rect,
                // Cursor updates are not sent to an always-active area: the window is key while
                // the pointer is over its sidebar, and `mouseEntered` sets the cursor as well.
                options: [.mouseEnteredAndExited, .cursorUpdate, .activeInKeyWindow],
                owner: self, userInfo: ["edges": region.edges.rawValue]
            ))
        }
    }

    private static func edges(of event: NSEvent) -> Edges? {
        (event.trackingArea?.userInfo?["edges"] as? Int).map(Edges.init(rawValue:))
    }

    static func cursor(for edges: Edges) -> NSCursor {
        let position: NSCursor.FrameResizePosition = switch edges {
        case [.left, .top]: .topLeft
        case [.right, .top]: .topRight
        case [.left, .bottom]: .bottomLeft
        case [.right, .bottom]: .bottomRight
        case .left: .left
        case .right: .right
        case .top: .top
        default: .bottom
        }
        return NSCursor.frameResize(position: position, directions: .all)
    }

    override func cursorUpdate(with event: NSEvent) {
        guard let edges = Self.edges(of: event) else { return super.cursorUpdate(with: event) }
        Self.cursor(for: drag?.edges ?? edges).set()
    }

    override func mouseEntered(with event: NSEvent) {
        guard let edges = Self.edges(of: event) else { return }
        hovered = edges
        if drag == nil { Self.cursor(for: edges).set() }
    }

    override func mouseExited(with event: NSEvent) {
        if drag == nil { hovered = [] }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let edges = edges(at: point)
        guard !edges.isEmpty else { return }
        let scale = min(screenFrame.width / max(CGFloat(screenSize.width), 1), 1)
        pinnedScale = scale
        pinnedLimit = limit
        drag = Drag(edges: edges, start: point, view: screenFrame.size, size: screenSize, scale: max(scale, 0.01))
        hovered = edges
        Self.cursor(for: edges).push()
        onBegin?()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let drag else { return }
        let point = convert(event.locationInWindow, from: nil)
        onResize?(Self.size(for: drag.edges, from: drag.view, size: drag.size, scale: drag.scale,
                            dx: point.x - drag.start.x, dy: point.y - drag.start.y, limit: limit))
    }

    override func mouseUp(with event: NSEvent) {
        guard drag != nil else { return }
        endDrag()
        hovered = edges(at: convert(event.locationInWindow, from: nil))
    }

    /// Ends a drag under way: the cursor it pushed is popped and the edit it began is ended.
    private func endDrag() {
        guard drag != nil else { return }
        drag = nil
        NSCursor.pop()
        needsDisplay = true
        onEnd?()
    }

    // Hidden (a recording began, a variation came) or taken out of its window mid-drag, the
    // mouse-up may never come here: the drag ends now, so the cursor, the held pixel density and
    // the open edit are not left behind.
    override func viewDidHide() {
        super.viewDidHide()
        endDrag()
        hovered = []
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil { endDrag() }
    }

    /// The screen's size for a drag of `edges` by (`dx`, `dy`) from a screen `size` points large,
    /// drawn `view` large at `scale`. Centred, a dragged side grows by twice the drag; it is never
    /// drawn larger than `limit` (in whole points), nor made smaller than `smallest` points (or
    /// what fits). A side the drag does not move keeps its size.
    static func size(
        for edges: Edges, from view: NSSize, size: Size2, scale: CGFloat, dx: CGFloat, dy: CGFloat, limit: NSSize
    ) -> Size2 {
        func side(_ drawn: CGFloat, by delta: CGFloat, limit: CGFloat) -> Double {
            let most = max(limit.rounded(.down), 1)
            let clamped = min(max(drawn + delta * 2, min(smallest * scale, most)), most)
            // Down to a whole point, so the screen is never drawn past the limit.
            return Double((clamped / scale + 0.001).rounded(.down))
        }
        var width = size.width
        var height = size.height
        if edges.contains(.right) { width = side(view.width, by: dx, limit: limit.width) }
        if edges.contains(.left) { width = side(view.width, by: -dx, limit: limit.width) }
        if edges.contains(.top) { height = side(view.height, by: dy, limit: limit.height) }
        if edges.contains(.bottom) { height = side(view.height, by: -dy, limit: limit.height) }
        return Size2(width: width, height: height)
    }

    override func draw(_ dirtyRect: NSRect) {
        let edges = drag?.edges ?? hovered
        guard !edges.isEmpty else { return }
        let f = screenFrame
        let accent = NSColor.controlAccentColor.withAlphaComponent(drag == nil ? 0.6 : 0.9)
        accent.setFill()
        let t: CGFloat = 2
        if edges.contains(.left) { NSRect(x: f.minX - t, y: f.minY, width: t, height: f.height).fill() }
        if edges.contains(.right) { NSRect(x: f.maxX, y: f.minY, width: t, height: f.height).fill() }
        if edges.contains(.bottom) { NSRect(x: f.minX, y: f.minY - t, width: f.width, height: t).fill() }
        if edges.contains(.top) { NSRect(x: f.minX, y: f.maxY, width: f.width, height: t).fill() }
        guard drag != nil else { return }
        // The screen's size while it is dragged, in a pill along its bottom.
        let text = NSAttributedString(
            string: "\(Int(screenSize.width.whole)) × \(Int(screenSize.height.whole))",
            attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
                .foregroundColor: NSColor.white,
            ]
        )
        let size = text.size()
        let pill = NSRect(
            x: (f.midX - size.width / 2 - 8).rounded(),
            y: f.minY + 10,
            width: size.width + 16, height: size.height + 6
        )
        NSColor.controlAccentColor.setFill()
        NSBezierPath(roundedRect: pill, xRadius: pill.height / 2, yRadius: pill.height / 2).fill()
        text.draw(at: NSPoint(x: pill.minX + 8, y: pill.minY + 3))
    }
}
