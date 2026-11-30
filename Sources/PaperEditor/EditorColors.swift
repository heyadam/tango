import AppKit
import PaperEngine
import PaperModel
import SwiftUI

/// Predictable semantic color tokens for the Tango macOS editor.
///
/// Every token is built on macOS system and dynamic UI element colors from Apple's
/// Human Interface Guidelines (https://developer.apple.com/design/human-interface-guidelines/color),
/// so surfaces, patches, cables, canvas overlays, and chrome adapt automatically to
/// Light Mode, Dark Mode, Increased Contrast, Accent Color, and Desktop Tinting.
enum EditorColors {
    // MARK: - Helpers

    static func isDark(_ appearance: NSAppearance) -> Bool {
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    static func dynamic(light: @escaping () -> NSColor, dark: @escaping () -> NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            isDark(appearance) ? dark() : light()
        }
    }

    /// Blends two dynamic/catalog macOS system colors in sRGB under the active appearance.
    static func blend(_ base: NSColor, toward target: NSColor, fraction: CGFloat) -> NSColor {
        let a = base.usingColorSpace(.sRGB) ?? base
        let b = target.usingColorSpace(.sRGB) ?? target
        return a.blended(withFraction: fraction, of: b) ?? a
    }

    /// Dynamic color that resolves `base` and `target` in the current appearance before blending.
    static func dynamicBlend(_ base: NSColor, toward target: NSColor, fraction: CGFloat) -> NSColor {
        NSColor(name: nil) { _ in
            blend(base, toward: target, fraction: fraction)
        }
    }

    // MARK: - macOS System Palette (HIG Standard Colors)

    enum Palette {
        static let red = NSColor.systemRed
        static let orange = NSColor.systemOrange
        static let yellow = NSColor.systemYellow
        static let green = NSColor.systemGreen
        static let mint = NSColor.systemMint
        static let teal = NSColor.systemTeal
        static let cyan = NSColor.systemCyan
        static let blue = NSColor.systemBlue
        static let indigo = NSColor.systemIndigo
        static let purple = NSColor.systemPurple
        static let pink = NSColor.systemPink
        static let brown = NSColor.systemBrown
        static let gray = NSColor.systemGray
        static let accent = NSColor.controlAccentColor
    }

    // MARK: - Text & Labels (HIG Dynamic Label Colors)

    enum Text {
        static let primary = NSColor.labelColor
        static let secondary = NSColor.secondaryLabelColor
        static let tertiary = NSColor.tertiaryLabelColor
        static let quaternary = NSColor.quaternaryLabelColor
        static let onColorPrimary = NSColor.white
        static let onColorSecondary = NSColor.white.withAlphaComponent(0.78)
    }

    // MARK: - Surfaces (HIG Dynamic Background & Fill Colors)

    enum Surface {
        /// Workspace backdrop shared by the Canvas board and the Patch Graph.
        static let canvas = NSColor.underPageBackgroundColor
        static let window = NSColor.windowBackgroundColor
        static let control = NSColor.controlBackgroundColor
        static let text = NSColor.textBackgroundColor

        /// Elevated neutral card body (top -> bottom subtle vertical gradient).
        static let cardBodyTop = dynamic(
            light: { NSColor.controlBackgroundColor },
            dark: { blend(NSColor.windowBackgroundColor, toward: .white, fraction: 0.06) }
        )
        static let cardBodyBottom = dynamic(
            light: { blend(NSColor.controlBackgroundColor, toward: NSColor.windowBackgroundColor, fraction: 0.12) },
            dark: { blend(NSColor.windowBackgroundColor, toward: .white, fraction: 0.025) }
        )

        /// Neutral card header bar, lifted slightly above the body.
        static let cardHeaderTop = dynamic(
            light: { blend(NSColor.windowBackgroundColor, toward: NSColor.controlBackgroundColor, fraction: 0.35) },
            dark: { blend(NSColor.windowBackgroundColor, toward: .white, fraction: 0.14) }
        )
        static let cardHeaderBottom = dynamic(
            light: { NSColor.windowBackgroundColor },
            dark: { blend(NSColor.windowBackgroundColor, toward: .white, fraction: 0.095) }
        )

        /// Floating pills and cable readouts.
        static let capsule = dynamic(
            light: { NSColor.controlBackgroundColor.withAlphaComponent(0.96) },
            dark: { blend(NSColor.windowBackgroundColor, toward: .white, fraction: 0.07).withAlphaComponent(0.96) }
        )

        /// Subtle fill for inline value fields and controls.
        static let fieldFill = dynamic(
            light: { NSColor.quaternarySystemFill },
            dark: { NSColor.tertiarySystemFill }
        )
        static let fieldFillOnColor = NSColor.white.withAlphaComponent(0.16)

        /// Recessed architectural group containers (graph comments).
        static let commentBody = dynamic(
            light: { NSColor.quaternarySystemFill },
            dark: { NSColor.black.withAlphaComponent(0.22) }
        )
        static let commentHeader = dynamic(
            light: { NSColor.tertiarySystemFill },
            dark: { NSColor.labelColor.withAlphaComponent(0.11) }
        )
    }

    // MARK: - Borders & Dividers

    enum Border {
        static let separator = NSColor.separatorColor
        static let cardOuter = dynamic(
            light: { NSColor.separatorColor },
            dark: { NSColor.black.withAlphaComponent(0.55) }
        )
        static let coloredOuter = dynamic(
            light: { NSColor.black.withAlphaComponent(0.16) },
            dark: { NSColor.black.withAlphaComponent(0.50) }
        )
        static let cardInnerRim = dynamic(
            light: { NSColor.white.withAlphaComponent(0.85) },
            dark: { NSColor.white.withAlphaComponent(0.13) }
        )
        static let coloredInnerRim = NSColor.white.withAlphaComponent(0.22)
        static let cardTopSpecular = dynamic(
            light: { NSColor.white.withAlphaComponent(0.80) },
            dark: { NSColor.white.withAlphaComponent(0.18) }
        )
        static let coloredTopSpecular = NSColor.white.withAlphaComponent(0.28)
        static let cardDivider = dynamic(
            light: { NSColor.separatorColor },
            dark: { NSColor.black.withAlphaComponent(0.30) }
        )
        static let coloredDivider = NSColor.black.withAlphaComponent(0.22)
        static let comment = dynamic(
            light: { NSColor.labelColor.withAlphaComponent(0.14) },
            dark: { NSColor.labelColor.withAlphaComponent(0.18) }
        )
        static let commentTopHighlight = dynamic(
            light: { NSColor.white.withAlphaComponent(0.60) },
            dark: { NSColor.white.withAlphaComponent(0.10) }
        )
    }

    // MARK: - Patch Cards, Categories & Ports

    enum Patch {
        struct CardShade {
            let headerTop: NSColor
            let headerBottom: NSColor
            let bodyTop: NSColor
            let bodyBottom: NSColor
        }

        /// Derives a rich header + deeper body gradient directly from a macOS HIG system color.
        static func shade(from systemColor: NSColor) -> CardShade {
            CardShade(
                headerTop: systemColor,
                headerBottom: dynamicBlend(systemColor, toward: .black, fraction: 0.11),
                bodyTop: dynamicBlend(systemColor, toward: .black, fraction: 0.25),
                bodyBottom: dynamicBlend(systemColor, toward: .black, fraction: 0.36)
            )
        }

        static let neutral = CardShade(
            headerTop: Surface.cardHeaderTop,
            headerBottom: Surface.cardHeaderBottom,
            bodyTop: Surface.cardBodyTop,
            bodyBottom: Surface.cardBodyBottom
        )
        // Patch colors say a patch's role, as in Origami: gray processes, purple brings
        // values in (interactions, component inputs), blue sends them out (views, component
        // outputs), green works on loops.
        static let provider = shade(from: Palette.purple)
        static let consumer = shade(from: Palette.blue)
        static let loop = shade(from: Palette.green)

        /// Semantic category colors shared by the Patch Graph, Patch Library, and Inspector.
        static func category(_ category: PatchCategory) -> NSColor {
            switch category {
            case .input: Palette.purple
            case .state: Palette.green
            case .logic: Palette.orange
            case .math: Palette.blue
            case .animation: Palette.pink
            case .loop: Palette.yellow
            case .data: Palette.cyan
            case .ai: Palette.indigo
            case .media: Palette.brown
            case .device: Palette.red
            case .utility: Palette.gray
            case .component: Palette.teal
            case .layer: Palette.blue
            }
        }

        /// Cables and ports follow Origami: their color says how a value is evaluated, not
        /// what type it is (the value drawn on the port says that). Gray carries a value,
        /// orange a pulse, green a loop (the graph runs once per item); the accent marks a
        /// cable being traced or dragged.
        static let valueWire = Palette.gray
        static let pulseWire = Palette.orange
        static let loopWire = Palette.green
        static let activeWire = Palette.accent

        static func wire(_ type: PortType, looped: Bool = false) -> NSColor {
            if looped { return loopWire }
            return type == .pulse ? pulseWire : valueWire
        }

        static func port(_ type: PortType) -> NSColor { wire(type) }
    }

    // MARK: - Graph Chrome

    enum Graph {
        static let gridDotMinor = NSColor.labelColor.withAlphaComponent(0.065)
        static let gridDotMajor = NSColor.labelColor.withAlphaComponent(0.14)
        static let cableNeutral = Palette.gray
        static let cableHalo = dynamic(
            light: { NSColor.white.withAlphaComponent(0.75) },
            dark: { NSColor.black.withAlphaComponent(0.42) }
        )
        static let selection = Palette.accent
        static let selectionOnColor = NSColor.white
        static let commentGrip = Text.tertiary
    }

    // MARK: - Canvas Board

    enum Canvas {
        static let background = Surface.canvas
        static let accent = Palette.accent
        static let guide = Palette.pink
        static let flow = Text.secondary
        static let frameEdge = Border.separator
        static let scrim = Surface.canvas.withAlphaComponent(0.40)
        static let addSlot = Text.tertiary
        static let paper = NSColor.white
        static let shadow = NSColor.black
    }

    // MARK: - Feedback & Status

    enum Feedback {
        static let error = Palette.red
        static let warning = Palette.orange
        static let success = Palette.green
        static let errorHighlight = Palette.red.withAlphaComponent(0.20)
    }

    // MARK: - Assistant Panel (SwiftUI)

    enum Assistant {
        static let text = Color(nsColor: Text.primary).opacity(0.92)
        static let dim = Color(nsColor: Text.primary).opacity(0.55)
        static let faint = Color(nsColor: Text.primary).opacity(0.30)
        static let fill = Color(nsColor: Text.primary).opacity(0.06)
        static let raised = Color(nsColor: Text.primary).opacity(0.09)
        static let line = Color(nsColor: Text.primary).opacity(0.12)
    }
}

extension NSColor {
    /// SwiftUI view color backed by this dynamic macOS system color token.
    var swiftUI: Color { Color(nsColor: self) }
}
