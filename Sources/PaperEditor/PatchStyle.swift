import AppKit
import PaperEngine
import PaperModel

/// Fonts, surface helpers, and semantic color lookups for the Patch Editor, backed by `EditorColors`.
enum PatchStyle {
    static let titleFont = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
    static let subtitleFont = NSFont.systemFont(ofSize: 9.5, weight: .medium)
    static let labelFont = NSFont.systemFont(ofSize: 11, weight: .regular)
    static let compactLabelFont = NSFont.systemFont(ofSize: 10.5, weight: .regular)
    static let valueFont = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
    static let compactValueFont = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium)
    static let valueReadoutFont = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
    static let compactValueReadoutFont = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)
    static let commentTitleFont = NSFont.systemFont(ofSize: 11.5, weight: .medium)

    /// A patch's role, which its card's color says (Origami's scheme): gray processing,
    /// purple providers that bring values in, blue consumers that send them out to views
    /// or out of a component, green loops; and orange for the controls of a design tool.
    enum NodeTone {
        case neutral
        case provider
        case consumer
        case loop
        case control
    }

    static func tone(for node: PatchNode, category: PatchCategory) -> NodeTone {
        if node.kind == PatchKind.view || node.kind == PatchKind.componentOutput { return .consumer }
        if category == .control { return .control }
        if category == .input || node.kind == PatchKind.componentInput { return .provider }
        if category == .loop { return .loop }
        return .neutral
    }

    /// A cable's or port's color: how its value is evaluated (`EditorColors.Patch.wire`).
    static func wireColor(for type: PortType, looped: Bool) -> NSColor {
        EditorColors.Patch.wire(type, looped: looped)
    }

    // MARK: Token aliases

    static let canvasBackground = EditorColors.Surface.canvas
    static let gridDotMinor = EditorColors.Graph.gridDotMinor
    static let gridDotMajor = EditorColors.Graph.gridDotMajor

    static let neutralBodyTop = EditorColors.Surface.cardBodyTop
    static let neutralBodyBottom = EditorColors.Surface.cardBodyBottom

    static let nodeOuterBorder = EditorColors.Border.cardOuter
    static let coloredOuterBorder = EditorColors.Border.coloredOuter
    static let nodeInnerRim = EditorColors.Border.cardInnerRim
    static let coloredInnerRim = EditorColors.Border.coloredInnerRim
    static let nodeTopSpecular = EditorColors.Border.cardTopSpecular
    static let coloredTopSpecular = EditorColors.Border.coloredTopSpecular
    static let nodeDivider = EditorColors.Border.cardDivider
    static let coloredDivider = EditorColors.Border.coloredDivider

    static let valueFieldFill = EditorColors.Surface.fieldFill
    static let coloredValueFieldFill = EditorColors.Surface.fieldFillOnColor

    static let cableNeutral = EditorColors.Graph.cableNeutral
    static let cableHalo = EditorColors.Graph.cableHalo
    static let capsuleFill = EditorColors.Surface.capsule

    static let commentBody = EditorColors.Surface.commentBody
    static let commentHeader = EditorColors.Surface.commentHeader
    static let commentBorder = EditorColors.Border.comment
    static let commentTopHighlight = EditorColors.Border.commentTopHighlight
    static let commentGrip = EditorColors.Graph.commentGrip

    static func color(for type: PortType) -> NSColor {
        EditorColors.Patch.port(type)
    }

    static func color(for category: PatchCategory) -> NSColor {
        EditorColors.Patch.category(category)
    }

    static func category(of node: PatchNode, in registry: PatchRegistry) -> PatchCategory {
        if node.kind == PatchKind.view { return node.componentID == nil ? .layer : .component }
        return registry.definition(node.kind)?.category ?? .utility
    }

    static func isDarkAppearance(_ appearance: NSAppearance) -> Bool {
        EditorColors.isDark(appearance)
    }

    /// Smooth vertical gradient fill inside `rect` (top to bottom in a flipped view).
    static func drawVerticalGradient(top: NSColor, bottom: NSColor, in rect: CGRect) {
        guard let gradient = NSGradient(starting: top, ending: bottom) else {
            top.setFill()
            rect.fill()
            return
        }
        gradient.draw(in: rect, angle: 90)
    }

    static func shade(for tone: NodeTone) -> EditorColors.Patch.CardShade {
        switch tone {
        case .neutral: EditorColors.Patch.neutral
        case .provider: EditorColors.Patch.provider
        case .consumer: EditorColors.Patch.consumer
        case .loop: EditorColors.Patch.loop
        case .control: EditorColors.Patch.control
        }
    }

    static func drawNodeSurface(tone: NodeTone, in frame: CGRect, header: CGRect) {
        let card = shade(for: tone)
        drawVerticalGradient(top: card.bodyTop, bottom: card.bodyBottom, in: frame)
        drawVerticalGradient(top: card.headerTop, bottom: card.headerBottom, in: header)
    }

    /// Draws a crisp Origami-inspired rounded-square checkbox for boolean values.
    static func drawCheckbox(checked: Bool, in rect: CGRect, onColoredCard: Bool, editable: Bool, leading: Bool = false) {
        let side: CGFloat = 12
        let x = leading ? rect.minX : rect.maxX - side - 1
        let boxRect = CGRect(x: x, y: rect.midY - side / 2, width: side, height: side)
        let box = NSBezierPath(roundedRect: boxRect, xRadius: 3.25, yRadius: 3.25)
        if checked {
            if onColoredCard {
                EditorColors.Text.onColorPrimary.withAlphaComponent(0.94).setFill()
            } else {
                EditorColors.Palette.accent.setFill()
            }
            box.fill()

            let check = NSBezierPath()
            check.lineWidth = 1.6
            check.lineCapStyle = .round
            check.lineJoinStyle = .round
            check.move(to: CGPoint(x: boxRect.minX + 2.9, y: boxRect.midY + 0.3))
            check.line(to: CGPoint(x: boxRect.minX + 5.1, y: boxRect.maxY - 3.1))
            check.line(to: CGPoint(x: boxRect.maxX - 2.7, y: boxRect.minY + 3.3))
            if onColoredCard {
                NSColor.black.withAlphaComponent(0.65).setStroke()
            } else {
                EditorColors.Text.onColorPrimary.setStroke()
            }
            check.stroke()
        } else {
            if onColoredCard {
                EditorColors.Text.onColorPrimary.withAlphaComponent(editable ? 0.22 : 0.14).setFill()
                box.fill()
                EditorColors.Text.onColorPrimary.withAlphaComponent(editable ? 0.42 : 0.26).setStroke()
            } else {
                valueFieldFill.setFill()
                box.fill()
                EditorColors.Text.primary.withAlphaComponent(editable ? 0.24 : 0.16).setStroke()
            }
            box.lineWidth = 0.85
            box.stroke()
        }
    }

    private static var symbolImages: [String: NSImage] = [:]

    /// Draws an SF Symbol centered inside `rect`, preserving its natural aspect ratio.
    static func drawSymbol(
        _ name: String,
        in rect: CGRect,
        pointSize: CGFloat,
        weight: NSFont.Weight = .semibold,
        color: NSColor
    ) {
        // Kept once made: the graph is drawn on every frame a value moves. A dynamic color's
        // description names it, not its appearance, so the image still follows the appearance.
        let key = "\(name)|\(pointSize)|\(weight.rawValue)|\(color)"
        let image: NSImage
        if let kept = symbolImages[key] {
            image = kept
        } else {
            guard let base = NSImage(systemSymbolName: name, accessibilityDescription: nil) else { return }
            let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
                .applying(.init(paletteColors: [color]))
            image = base.withSymbolConfiguration(config) ?? base
            if symbolImages.count > 512 { symbolImages = [:] }
            symbolImages[key] = image
        }
        let size = image.size
        guard size.width > 0, size.height > 0 else { return }
        let scale = min(1, min(rect.width / size.width, rect.height / size.height))
        let width = size.width * scale
        let height = size.height * scale
        let target = CGRect(
            x: rect.midX - width / 2,
            y: rect.midY - height / 2,
            width: width,
            height: height
        )
        image.draw(in: target, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    static func draw(
        _ text: String,
        in rect: CGRect,
        font: NSFont,
        color: NSColor,
        alignment: NSTextAlignment = .left
    ) {
        let height = ceil(font.ascender - font.descender)
        let target = CGRect(x: rect.minX, y: rect.midY - height / 2, width: rect.width, height: height)
        // One line in a flipped view, which is every label on a patch, is laid out once and
        // kept: laying each out again on every frame a value moved was half of what drawing
        // the graph cost.
        if let current = NSGraphicsContext.current, current.isFlipped, target.width > 0, !text.isEmpty,
           !text.contains(where: \.isNewline) {
            let line = line(text, font: font, width: target.width)
            var x = target.minX
            if alignment == .center { x += (target.width - line.width) / 2 }
            if alignment == .right { x = target.maxX - line.width }
            let context = current.cgContext
            context.saveGState()
            // A place too narrow even for an ellipsis shows what fits of the text.
            if line.width > target.width + 0.5 { context.clip(to: target.insetBy(dx: 0, dy: -4)) }
            context.setFillColor(color.cgColor)
            // The text matrix is not part of what the graphics state saves: put it back.
            let matrix = context.textMatrix
            context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
            context.textPosition = CGPoint(x: x, y: target.minY + line.baseline)
            CTLineDraw(line.line, context)
            context.textMatrix = matrix
            context.restoreGState()
            return
        }
        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        style.lineBreakMode = .byTruncatingTail
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: color, .paragraphStyle: style,
        ]
        (text as NSString).draw(with: target, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attributes)
    }

    /// A line of text laid out for a width, cut short with an ellipsis where it is longer.
    /// It takes its color from the context it is drawn in, so one serves every color.
    struct TextLine {
        let line: CTLine
        let width: CGFloat
        /// How far below the top of its row the baseline is.
        let baseline: CGFloat
    }

    private struct TextLineKey: Hashable {
        let text: String
        let font: NSFont
        let width: CGFloat
    }

    private static var textLines: [TextLineKey: TextLine] = [:]
    private static var textLinesMade = 0
    /// How many lines of text have been laid out, not found: for tests.
    static var textLayouts: Int { textLinesMade }

    private static var baselines: [NSFont: CGFloat] = [:]

    #if DEBUG
    static func clearTextCache() {
        textLines.removeAll(keepingCapacity: true)
        baselines.removeAll(keepingCapacity: true)
    }
    #endif

    /// A font's baseline is asked for once: a value that keeps moving is new text on every
    /// frame, and each is laid out, but with nothing else made for it.
    private static func baseline(of font: NSFont) -> CGFloat {
        if let kept = baselines[font] { return kept }
        let offset = NSLayoutManager().defaultBaselineOffset(for: font)
        baselines[font] = offset
        return offset
    }

    static func line(_ text: String, font: NSFont, width: CGFloat) -> TextLine {
        // Widths a hair apart share a line, which is cut to the narrower of them.
        let width = (width * 4).rounded(.down) / 4
        let key = TextLineKey(text: text, font: font, width: width)
        if let kept = textLines[key] { return kept }
        // Values that keep moving are new text every frame: start again rather than grow.
        if textLines.count >= 6000 { textLines.removeAll(keepingCapacity: true) }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font, NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
        ]
        var line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        if CTLineGetTypographicBounds(line, nil, nil, nil) > Double(width) {
            let ellipsis = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: attributes))
            line = CTLineCreateTruncatedLine(line, Double(width), .end, ellipsis) ?? line
        }
        let made = TextLine(
            line: line, width: CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)),
            baseline: baseline(of: font)
        )
        textLines[key] = made
        textLinesMade += 1
        return made
    }
}

/// Runs a closure when a menu item is chosen.
final class MenuAction: NSObject {
    private let handler: () -> Void

    init(_ handler: @escaping () -> Void) {
        self.handler = handler
    }

    @objc func run() { handler() }
}

extension NSMenu {
    @discardableResult
    func addAction(_ title: String, checked: Bool = false, enabled: Bool = true, handler: @escaping () -> Void) -> NSMenuItem {
        let action = MenuAction(handler)
        let item = NSMenuItem(title: title, action: enabled ? #selector(MenuAction.run) : nil, keyEquivalent: "")
        item.target = action
        // The item keeps its action object alive.
        item.representedObject = action
        item.state = checked ? .on : .off
        addItem(item)
        return item
    }
}
