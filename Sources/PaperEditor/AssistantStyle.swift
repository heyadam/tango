import AppKit
import SwiftUI

/// Everything the chat is drawn with, in one place, so its pieces agree: semantic macOS
/// colors, continuous corner radii, type scale, spacing, and shared controls.
enum AssistantStyle {
    // MARK: Colors

    /// What is read: messages and answers.
    static let text = EditorColors.Assistant.text
    /// What steps back: what the assistant did, captions, icons at rest.
    static let dim = EditorColors.Assistant.dim
    /// What is not available.
    static let faint = EditorColors.Assistant.faint
    /// Subtle base fill for muted containers and queued rows.
    static let fill = EditorColors.Assistant.fill
    /// Behind something small that sits on a box or is under the pointer: a chip, a button.
    static let raised = EditorColors.Assistant.raised
    static let line = EditorColors.Assistant.line
    static let subtleLine = EditorColors.Assistant.subtleLine

    static let bubbleFill = EditorColors.Assistant.bubbleFill
    static let bubbleBorder = EditorColors.Assistant.bubbleBorder
    static let composerFill = EditorColors.Assistant.composerFill
    static let composerBorder = EditorColors.Assistant.composerBorder
    static let codeFill = EditorColors.Assistant.codeFill
    static let codeHeader = EditorColors.Assistant.codeHeader
    static let inlineCodeFill = EditorColors.Assistant.inlineCodeFill
    static let popoverFill = EditorColors.Assistant.popoverFill
    static let cardFill = EditorColors.Assistant.cardFill
    static let previewWell = EditorColors.Assistant.previewWell
    static let shadow = EditorColors.Assistant.shadow

    static let accentSoft = EditorColors.Assistant.accentSoft
    static let successSoft = EditorColors.Assistant.successSoft
    static let warningSoft = EditorColors.Assistant.warningSoft

    /// Subtle AI gradient used sparingly on the welcome emblem and active highlights.
    static let aiGradient = LinearGradient(
        colors: [.accentColor, .indigo],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    // MARK: Sizes

    /// Continuous corner radii across the chat hierarchy.
    static let prominentComposerRadius: CGFloat = 18
    static let composerRadius: CGFloat = 15
    static let bubbleRadius: CGFloat = 13
    static let radius: CGFloat = 11
    static let smallRadius: CGFloat = 7
    /// Comfortable centered reading column width in Agent mode.
    static let agentColumnMaxWidth: CGFloat = 740
    /// From the panel's edge to a box, and from a box's edge to what is in it.
    static let margin: CGFloat = 12
    static let inset: CGFloat = 11
    /// The column icons sit in, and the gap before the text beside them.
    static let iconColumn: CGFloat = 16
    static let iconGap: CGFloat = 8
    /// Between two blocks of the transcript, and between lines inside one.
    static let blockSpacing: CGFloat = 16
    static let lineSpacing: CGFloat = 6
    /// The height of a control in the composer, and of a chip.
    static let control: CGFloat = 26
    static let chipHeight: CGFloat = 23

    // MARK: Type

    /// Messages, answers, what is typed.
    static let body = Font.body
    /// Rows about what happened, chips, menus.
    static let small = Font.callout
    /// A caption beside something small.
    static let tiny = Font.caption
    static let micro = Font.caption2
    static let rowIcon = Font.system(size: 11, weight: .medium)
}

extension View {
    /// A filled box with the chat's corners and inset; `outlined` adds its hairline.
    func assistantBox(outlined: Bool = false, highlighted: Bool = false) -> some View {
        padding(AssistantStyle.inset)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(AssistantStyle.fill, in: .rect(cornerRadius: AssistantStyle.radius, style: .continuous))
            .overlay {
                if highlighted {
                    RoundedRectangle(cornerRadius: AssistantStyle.radius, style: .continuous)
                        .strokeBorder(.tint, lineWidth: 1.5)
                } else if outlined {
                    RoundedRectangle(cornerRadius: AssistantStyle.radius, style: .continuous)
                        .strokeBorder(AssistantStyle.line, lineWidth: 1)
                }
            }
    }

    /// Elevated card styling for user message bubbles.
    func assistantUserBubble() -> some View {
        padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(AssistantStyle.bubbleFill, in: .rect(cornerRadius: AssistantStyle.bubbleRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: AssistantStyle.bubbleRadius, style: .continuous)
                    .strokeBorder(AssistantStyle.bubbleBorder, lineWidth: 1)
            }
            .shadow(color: AssistantStyle.shadow.opacity(0.45), radius: 2, y: 1)
    }

    /// Elevated composer container with focus-reactive border and gentle depth.
    func assistantComposerSurface(focused: Bool, dropTargeted: Bool) -> some View {
        padding(.horizontal, 12)
            .padding(.top, 11)
            .padding(.bottom, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(AssistantStyle.composerFill, in: .rect(cornerRadius: AssistantStyle.composerRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: AssistantStyle.composerRadius, style: .continuous)
                    .strokeBorder(
                        dropTargeted
                            ? AnyShapeStyle(.tint)
                            : focused
                                ? AnyShapeStyle(Color.accentColor.opacity(0.36))
                                : AnyShapeStyle(AssistantStyle.composerBorder),
                        lineWidth: dropTargeted ? 1.75 : 1
                    )
            }
            .shadow(color: AssistantStyle.shadow, radius: focused ? 8 : 4, y: focused ? 3 : 2)
    }

    /// Larger, prominent composer surface for chat-first Agent mode, adapting to Reduce Transparency.
    func assistantProminentComposerSurface(focused: Bool, dropTargeted: Bool, reduceTransparency: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: AssistantStyle.prominentComposerRadius, style: .continuous)
        return padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                reduceTransparency ? AnyShapeStyle(Color(nsColor: .controlBackgroundColor)) : AnyShapeStyle(AssistantStyle.composerFill),
                in: shape
            )
            .overlay {
                shape.strokeBorder(
                    dropTargeted
                        ? AnyShapeStyle(.tint)
                        : focused
                            ? AnyShapeStyle(Color.accentColor.opacity(0.28))
                            : AnyShapeStyle(AssistantStyle.composerBorder),
                    lineWidth: dropTargeted ? 1.75 : 1
                )
            }
            .shadow(
                color: focused ? Color.accentColor.opacity(0.08) : AssistantStyle.shadow,
                radius: focused ? 14 : 8,
                y: focused ? 4 : 3
            )
            .shadow(color: AssistantStyle.shadow, radius: focused ? 10 : 4, y: focused ? 4 : 2)
    }

    /// Standard Liquid Glass container that falls back to an opaque semantic surface when
    /// Reduce Transparency is enabled, with a hairline border for crisp light-mode contrast.
    @ViewBuilder
    func assistantGlassSurface<S: InsettableShape>(in shape: S, reduceTransparency: Bool) -> some View {
        if reduceTransparency {
            self
                .background(AssistantStyle.popoverFill, in: shape)
                .overlay {
                    shape.strokeBorder(AssistantStyle.composerBorder, lineWidth: 1)
                }
        } else {
            self
                .glassEffect(.regular, in: shape)
                .overlay {
                    shape.strokeBorder(AssistantStyle.subtleLine, lineWidth: 0.75)
                }
        }
    }
}

/// One line about something that happened: an icon in the icon column, then what it says.
struct AssistantRow<Content: View>: View {
    var symbol: String
    var color: Color = AssistantStyle.dim
    @ViewBuilder var content: Content

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: AssistantStyle.iconGap) {
            Image(systemName: symbol)
                .font(AssistantStyle.rowIcon)
                .frame(width: AssistantStyle.iconColumn)
            content
        }
        .font(AssistantStyle.small)
        .foregroundStyle(color)
    }
}

/// Animated shimmer sweep across status text while the assistant is thinking or planning.
/// Falls back cleanly to steady text when Reduce Motion is enabled.
struct AssistantShimmerText: View {
    let text: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase: CGFloat = -0.7

    var body: some View {
        let base = Text(text)
            .lineLimit(1)
            .truncationMode(.middle)
            .contentTransition(.numericText())

        if reduceMotion {
            base.foregroundStyle(AssistantStyle.dim)
        } else {
            base
                .foregroundStyle(AssistantStyle.dim)
                .overlay {
                    GeometryReader { proxy in
                        let width = max(proxy.size.width, 1)
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0),
                                .init(color: AssistantStyle.text.opacity(0.85), location: 0.5),
                                .init(color: .clear, location: 1),
                            ],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                        .frame(width: max(width * 0.55, 48))
                        .offset(x: phase * width)
                    }
                    .mask(base)
                    .allowsHitTesting(false)
                }
                .onAppear {
                    withAnimation(.linear(duration: 1.8).repeatForever(autoreverses: false)) {
                        phase = 1.2
                    }
                }
        }
    }
}

/// Compact copy button that flashes a checkmark for a moment after copying to the pasteboard.
struct AssistantCopyButton: View {
    let text: String
    var label: String?
    var iconSize: CGFloat = 11

    @State private var copied = false
    @State private var resetTask: Task<Void, Never>?

    var body: some View {
        Button(action: copy) {
            HStack(spacing: 4) {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: iconSize, weight: .medium))
                    .contentTransition(.symbolEffect(.replace))
                if let label {
                    Text(copied ? "Copied" : label)
                        .font(AssistantStyle.tiny)
                }
            }
            .foregroundStyle(copied ? AnyShapeStyle(.green) : AnyShapeStyle(AssistantStyle.dim))
            .padding(.horizontal, label == nil ? 0 : 6)
            .frame(minWidth: 22, minHeight: 20)
            .contentShape(.rect)
        }
        .buttonStyle(AssistantSubtlePillButtonStyle(compact: label == nil))
        .help(copied ? "Copied to clipboard" : "Copy")
        .onDisappear { resetTask?.cancel() }
    }

    private func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        withAnimation(.snappy(duration: 0.2)) { copied = true }
        resetTask?.cancel()
        resetTask = Task {
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            withAnimation(.snappy(duration: 0.2)) { copied = false }
        }
    }
}

/// Subtle hover pill used for inline utility buttons (copy, disclosure toggles, menu labels).
struct AssistantSubtlePillButtonStyle: ButtonStyle {
    var compact = false

    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration, compact: compact)
    }

    private struct Face: View {
        let configuration: Configuration
        let compact: Bool
        @State private var isHovered = false

        var body: some View {
            configuration.label
                .background(
                    isHovered ? AssistantStyle.raised : .clear,
                    in: .rect(cornerRadius: compact ? AssistantStyle.smallRadius : 6, style: .continuous)
                )
                .opacity(configuration.isPressed ? 0.65 : 1)
                .onHover { isHovered = $0 }
                .animation(.easeOut(duration: 0.12), value: isHovered)
        }
    }
}

/// The chat's small icon button: an icon that lights up in a rounded pill under the pointer.
struct AssistantIconButtonStyle: ButtonStyle {
    var size: CGFloat = AssistantStyle.control
    var iconSize: CGFloat = 13

    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration, size: size, iconSize: iconSize)
    }

    private struct Face: View {
        let configuration: Configuration
        let size: CGFloat
        let iconSize: CGFloat
        @State private var isHovered = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .labelStyle(.iconOnly)
                .font(.system(size: iconSize, weight: .medium))
                .foregroundStyle(!isEnabled ? AssistantStyle.faint : isHovered ? AssistantStyle.text : AssistantStyle.dim)
                .frame(width: size, height: size)
                .background(
                    isHovered && isEnabled ? AssistantStyle.raised : .clear,
                    in: .rect(cornerRadius: AssistantStyle.smallRadius, style: .continuous)
                )
                .scaleEffect(configuration.isPressed ? 0.94 : 1)
                .contentShape(.rect)
                .onHover { isHovered = $0 }
                .animation(.easeOut(duration: 0.12), value: isHovered)
        }
    }
}

/// Interactive hover pill for composer menu labels (Model, Thinking, Boost).
struct AssistantMenuPill<Content: View>: View {
    var active: Bool = false
    @ViewBuilder var content: Content
    @State private var isHovered = false

    var body: some View {
        content
            .font(AssistantStyle.small)
            .foregroundStyle(
                active
                    ? AnyShapeStyle(.tint)
                    : isHovered ? AnyShapeStyle(AssistantStyle.text) : AnyShapeStyle(AssistantStyle.dim)
            )
            .padding(.horizontal, 7)
            .frame(height: AssistantStyle.control)
            .background(
                active
                    ? AssistantStyle.accentSoft
                    : isHovered ? AssistantStyle.raised : .clear,
                in: .rect(cornerRadius: AssistantStyle.smallRadius, style: .continuous)
            )
            .contentShape(.rect)
            .onHover { isHovered = $0 }
            .animation(.easeOut(duration: 0.12), value: isHovered)
    }
}

/// A starter prompt card in the empty state: icon, prompt, and a subtle trailing arrow on hover.
struct AssistantStarterButtonStyle: ButtonStyle {
    var symbol: String

    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration, symbol: symbol)
    }

    private struct Face: View {
        let configuration: Configuration
        let symbol: String
        @State private var isHovered = false

        var body: some View {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(isHovered ? AnyShapeStyle(.tint) : AnyShapeStyle(AssistantStyle.dim))
                    .frame(width: 24, height: 24)
                    .background(
                        isHovered ? AssistantStyle.accentSoft : AssistantStyle.raised,
                        in: .rect(cornerRadius: AssistantStyle.smallRadius, style: .continuous)
                    )
                configuration.label
                    .font(AssistantStyle.small)
                    .foregroundStyle(AssistantStyle.text)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(isHovered ? AnyShapeStyle(.tint) : AnyShapeStyle(AssistantStyle.faint))
                    .opacity(isHovered ? 1 : 0.55)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                isHovered ? AssistantStyle.cardFill : AssistantStyle.fill,
                in: .rect(cornerRadius: AssistantStyle.radius, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: AssistantStyle.radius, style: .continuous)
                    .strokeBorder(isHovered ? AssistantStyle.bubbleBorder : AssistantStyle.subtleLine, lineWidth: 1)
            }
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .contentShape(.rect)
            .onHover { isHovered = $0 }
            .animation(.easeOut(duration: 0.14), value: isHovered)
        }
    }
}

/// A box that is a button: a starter request, a suggestion.
struct AssistantBoxButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration)
    }

    private struct Face: View {
        let configuration: Configuration
        @State private var isHovered = false

        var body: some View {
            configuration.label
                .font(AssistantStyle.small)
                .foregroundStyle(AssistantStyle.text)
                .multilineTextAlignment(.leading)
                .padding(.horizontal, AssistantStyle.inset)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    isHovered ? AssistantStyle.raised : AssistantStyle.fill,
                    in: .rect(cornerRadius: AssistantStyle.radius, style: .continuous)
                )
                .opacity(configuration.isPressed ? 0.6 : 1)
                .contentShape(.rect)
                .onHover { isHovered = $0 }
        }
    }
}
