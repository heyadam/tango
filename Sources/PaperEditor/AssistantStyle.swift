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

/// Shared motion tokens for every AI assistant surface so micro-interactions, springs, and
/// transitions speak one cohesive language and strictly respect Reduce Motion.
enum AssistantMotion {
    /// Crisp, critically damped spring for hover color/fill/lift (buttons, pills, cards, rows).
    static let hover = Animation.spring(duration: 0.20, bounce: 0.0)
    /// Tactile spring with subtle rebound for button presses and releases.
    static let press = Animation.spring(duration: 0.22, bounce: 0.12)
    /// Critically damped spring for composer focus ring, elevation, and search focus.
    static let focus = Animation.spring(duration: 0.24, bounce: 0.0)
    /// Snappy spring for compact control state changes (Send/Stop/Steer buttons, chips, toggles).
    static let control = Animation.spring(duration: 0.25, bounce: 0.14)
    /// Lively spring for sliding segmented thumbs (`matchedGeometryEffect`) and mention highlight glide.
    static let segment = Animation.spring(duration: 0.26, bounce: 0.16)
    /// Balanced spring for popups, banners, queued rows, cards, and disclosures.
    static let reveal = Animation.spring(duration: 0.28, bounce: 0.08)
    /// Critically damped spring for scroll-to-bottom jumps and transcript auto-scroll.
    static let scroll = Animation.spring(duration: 0.32, bounce: 0.0)
    /// Smooth spring for gauge fills (context window ring and progress bar).
    static let gauge = Animation.spring(duration: 0.38, bounce: 0.05)

    /// Returns `animation` normally, or `nil` when Reduce Motion is enabled.
    static func resolve(_ animation: Animation, reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : animation
    }

    /// Runs `body` inside `withAnimation` unless Reduce Motion is enabled.
    @MainActor
    static func animate<Result>(
        _ animation: Animation,
        reduceMotion: Bool,
        _ body: () throws -> Result
    ) rethrows -> Result {
        if reduceMotion {
            return try body()
        }
        return try withAnimation(animation, body)
    }

    /// Scale + opacity transition for chips, action buttons, and compact badges;
    /// degrades to pure opacity under Reduce Motion.
    static func pop(reduceMotion: Bool, scale: CGFloat = 0.88) -> AnyTransition {
        reduceMotion ? .opacity : .scale(scale: scale).combined(with: .opacity)
    }

    /// Upward slide + fade for popups, queued rows, and composer banners;
    /// degrades to pure opacity under Reduce Motion.
    static func lift(reduceMotion: Bool) -> AnyTransition {
        reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity)
    }
}

private struct ReduceMotionAnimationModifier<V: Equatable>: ViewModifier {
    let animation: Animation
    let value: V
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.animation(AssistantMotion.resolve(animation, reduceMotion: reduceMotion), value: value)
    }
}

extension View {
    /// Applies `animation` to changes of `value`, automatically disabled under Reduce Motion.
    func assistantAnimation<V: Equatable>(_ animation: Animation, value: V) -> some View {
        modifier(ReduceMotionAnimationModifier(animation: animation, value: value))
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
                                ? AnyShapeStyle(Color.accentColor.opacity(0.38))
                                : AnyShapeStyle(AssistantStyle.composerBorder),
                        lineWidth: dropTargeted ? 1.75 : 1
                    )
            }
            .shadow(
                color: focused ? Color.accentColor.opacity(0.08) : AssistantStyle.shadow,
                radius: focused ? 9 : 4,
                y: focused ? 3 : 2
            )
            .shadow(color: AssistantStyle.shadow, radius: focused ? 7 : 3, y: focused ? 3 : 1.5)
            .assistantAnimation(AssistantMotion.focus, value: focused)
            .assistantAnimation(AssistantMotion.hover, value: dropTargeted)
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
                            ? AnyShapeStyle(Color.accentColor.opacity(0.32))
                            : AnyShapeStyle(AssistantStyle.composerBorder),
                    lineWidth: dropTargeted ? 1.75 : 1
                )
            }
            .shadow(
                color: focused ? Color.accentColor.opacity(0.09) : AssistantStyle.shadow,
                radius: focused ? 15 : 8,
                y: focused ? 4 : 3
            )
            .shadow(color: AssistantStyle.shadow, radius: focused ? 10 : 4, y: focused ? 4 : 2)
            .assistantAnimation(AssistantMotion.focus, value: focused)
            .assistantAnimation(AssistantMotion.hover, value: dropTargeted)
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
    /// Quieter resting contrast for permanently visible response action bars.
    var quiet = false

    @State private var copied = false
    @State private var isHovered = false
    @State private var resetTask: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: copy) {
            HStack(spacing: 4) {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: iconSize, weight: .medium))
                    .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                if let label {
                    Text(copied ? "Copied" : label)
                        .font(AssistantStyle.tiny)
                }
            }
            .foregroundStyle(
                copied
                    ? AnyShapeStyle(.green)
                    : isHovered
                        ? AnyShapeStyle(AssistantStyle.text)
                        : AnyShapeStyle(quiet ? AssistantStyle.faint : AssistantStyle.dim)
            )
            .padding(.horizontal, label == nil ? 0 : 6)
            .frame(minWidth: 22, minHeight: 20)
            .contentShape(.rect)
        }
        .buttonStyle(AssistantSubtlePillButtonStyle(compact: label == nil))
        .onHover { isHovered = $0 }
        .assistantAnimation(AssistantMotion.hover, value: isHovered)
        .help(copied ? "Copied to clipboard" : "Copy")
        .onDisappear { resetTask?.cancel() }
    }

    private func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        AssistantMotion.animate(AssistantMotion.control, reduceMotion: reduceMotion) { copied = true }
        resetTask?.cancel()
        resetTask = Task {
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            AssistantMotion.animate(AssistantMotion.control, reduceMotion: reduceMotion) { copied = false }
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
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            configuration.label
                .background(
                    isHovered ? AssistantStyle.raised : .clear,
                    in: .rect(cornerRadius: compact ? AssistantStyle.smallRadius : 6, style: .continuous)
                )
                .opacity(configuration.isPressed ? 0.72 : 1)
                .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
                .onHover { isHovered = $0 }
                .assistantAnimation(AssistantMotion.hover, value: isHovered)
                .assistantAnimation(AssistantMotion.press, value: configuration.isPressed)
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
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
                .scaleEffect(configuration.isPressed && !reduceMotion ? 0.93 : 1)
                .contentShape(.rect)
                .onHover { isHovered = $0 }
                .assistantAnimation(AssistantMotion.hover, value: isHovered)
                .assistantAnimation(AssistantMotion.press, value: configuration.isPressed)
        }
    }
}

/// Lightweight tactile press-scale button style for chips and pills.
struct AssistantTactilePressStyle: ButtonStyle {
    var pressedScale: CGFloat = 0.95

    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration, pressedScale: pressedScale)
    }

    private struct Face: View {
        let configuration: Configuration
        let pressedScale: CGFloat
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            configuration.label
                .scaleEffect(configuration.isPressed && !reduceMotion ? pressedScale : 1)
                .assistantAnimation(AssistantMotion.press, value: configuration.isPressed)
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
            .assistantAnimation(AssistantMotion.hover, value: isHovered)
            .assistantAnimation(AssistantMotion.control, value: active)
    }
}

/// Compact segmented strip with a sliding spring thumb (`matchedGeometryEffect`),
/// hover highlights on inactive options, and strict Reduce Motion support.
struct AssistantSegmentedStrip<Option: Hashable>: View {
    let options: [Option]
    let selection: Option
    let title: (Option) -> String
    var monospacedDigits: Bool = false
    var help: ((Option) -> String)? = nil
    let onSelect: (Option) -> Void

    @Namespace private var thumbNamespace
    @State private var hovered: Option?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { option in
                let isSelected = selection == option
                let isHovered = hovered == option && !isSelected
                Button {
                    AssistantMotion.animate(AssistantMotion.segment, reduceMotion: reduceMotion) {
                        onSelect(option)
                    }
                } label: {
                    Text(title(option))
                        .font(
                            monospacedDigits
                                ? AssistantStyle.micro.weight(isSelected ? .semibold : .medium).monospacedDigit()
                                : AssistantStyle.micro.weight(isSelected ? .semibold : .medium)
                        )
                        .foregroundStyle(
                            isSelected
                                ? AnyShapeStyle(.tint)
                                : isHovered ? AnyShapeStyle(AssistantStyle.text) : AnyShapeStyle(AssistantStyle.dim)
                        )
                        .frame(maxWidth: .infinity)
                        .frame(height: 23)
                        .background {
                            if isSelected {
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(AssistantStyle.cardFill)
                                    .overlay {
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .strokeBorder(Color.accentColor.opacity(0.32), lineWidth: 0.75)
                                    }
                                    .shadow(color: AssistantStyle.shadow.opacity(0.45), radius: 2, y: 1)
                                    .matchedGeometryEffect(id: "assistant-segment-thumb", in: thumbNamespace)
                            } else if isHovered {
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(AssistantStyle.raised.opacity(0.7))
                            }
                        }
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    if hovering {
                        hovered = option
                    } else if hovered == option {
                        hovered = nil
                    }
                }
                .help(help?(option) ?? "")
            }
        }
        .padding(2)
        .background(AssistantStyle.fill, in: .rect(cornerRadius: 8, style: .continuous))
        .assistantAnimation(AssistantMotion.segment, value: selection)
        .assistantAnimation(AssistantMotion.hover, value: hovered)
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
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
                    .offset(x: isHovered && !reduceMotion ? 1.5 : 0, y: isHovered && !reduceMotion ? -1.5 : 0)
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
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.985 : 1)
            .contentShape(.rect)
            .onHover { isHovered = $0 }
            .assistantAnimation(AssistantMotion.hover, value: isHovered)
            .assistantAnimation(AssistantMotion.press, value: configuration.isPressed)
        }
    }
}
