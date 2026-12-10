import Foundation
import PaperLink

/// Pure presentation helpers for the iOS player and its AI design chat. Kept free of UIKit
/// and SwiftUI so `swift test` on macOS exercises them directly.

/// The transcript grouped into display blocks: consecutive `.action` entries collapse into
/// one steps timeline so long agent runs do not crowd the compact mobile sheet.
enum DesignTranscriptBlock: Identifiable, Equatable {
    case entry(DesignChat.Entry)
    case steps(id: String, entries: [DesignChat.Entry])

    var id: String {
        switch self {
        case let .entry(entry): entry.id
        case let .steps(id, _): "steps:\(id)"
        }
    }

    static func blocks(of entries: [DesignChat.Entry], openQuestion: DesignChat.Question? = nil) -> [DesignTranscriptBlock] {
        // When an interactive question card is currently open, omit the matching summary
        // `.question` entry so the prompt is not shown twice above the card. Prefer exact
        // `questionID` matching, falling back to text matching for older Macs.
        let duplicateQuestionIndex: Int? = openQuestion.flatMap { question in
            if let byID = entries.lastIndex(where: { $0.kind == .question && $0.questionID == question.id }) {
                return byID
            }
            let expected = question.items.map(\.question).joined(separator: "\n")
            guard let index = entries.lastIndex(where: { $0.kind == .question && $0.questionID == nil && $0.text == expected }) else { return nil }
            let hasLaterTurn = entries[(index + 1)...].contains { $0.kind == .user || $0.kind == .assistant }
            return hasLaterTurn ? nil : index
        }

        var blocks: [DesignTranscriptBlock] = []
        for (index, entry) in entries.enumerated() {
            if index == duplicateQuestionIndex { continue }
            guard entry.kind == .action else {
                blocks.append(.entry(entry))
                continue
            }
            if case let .steps(id, steps) = blocks.last {
                blocks[blocks.count - 1] = .steps(id: id, entries: steps + [entry])
            } else {
                blocks.append(.steps(id: entry.id, entries: [entry]))
            }
        }
        return blocks
    }

    /// Whether a steps group starts expanded: active work or short 1–2 step runs stay open,
    /// while longer completed runs fold to a single summary row.
    static func stepsDefaultExpanded(count: Int, isActive: Bool) -> Bool {
        isActive || count <= 2
    }

    static func stepsSummary(of entries: [DesignChat.Entry]) -> String {
        if entries.count == 1, let only = entries.first { return only.text }
        return "\(entries.count) steps"
    }

    /// True when the last entry in the transcript is a thought currently streaming in.
    static func isLiveThought(_ blocks: [DesignTranscriptBlock], isWorking: Bool) -> Bool {
        guard isWorking, case let .entry(entry)? = blocks.last else { return false }
        return entry.kind == .thought
    }
}

/// Block-level Markdown parser for assistant answers on iOS: headings, lists, blockquotes,
/// horizontal rules, and fenced code blocks.
enum DesignMarkdownBlock: Equatable {
    case paragraph(String)
    case heading(level: Int, text: String)
    case item(marker: String, indent: Int, text: String)
    case quote(String)
    case rule
    case code(String, language: String?)

    /// Only web links open from an answer, never file or custom app schemes.
    static func opens(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https"
    }

    /// Parses inline Markdown while stripping any link whose scheme is not `http` or `https`.
    static func inline(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        guard var styled = try? AttributedString(markdown: text, options: options) else { return AttributedString(text) }
        for run in styled.runs {
            if let link = run.link, !opens(link) { styled[run.range].link = nil }
        }
        return styled
    }

    /// Splits Markdown into blocks. Text still streaming may end inside a code fence; what
    /// follows the opening fence renders as code so far.
    static func parse(_ text: String) -> [DesignMarkdownBlock] {
        var blocks: [DesignMarkdownBlock] = []
        var paragraph: [String] = []
        var quote: [String] = []
        var code: (language: String?, lines: [String])?

        func endParagraph() {
            if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: "\n"))) }
            paragraph = []
        }
        func endQuote() {
            if !quote.isEmpty { blocks.append(.quote(quote.joined(separator: "\n"))) }
            quote = []
        }

        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                let info = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                if let current = code {
                    // CommonMark: a closing code fence has no info string; a fence line with a
                    // language tag (e.g. ```swift) inside an open block is treated as code content.
                    if info.isEmpty {
                        blocks.append(.code(current.lines.joined(separator: "\n"), language: current.language))
                        code = nil
                    } else {
                        code?.lines.append(line)
                    }
                } else {
                    endParagraph()
                    endQuote()
                    code = (language: info.isEmpty ? nil : info, lines: [])
                }
            } else if code != nil {
                code?.lines.append(line)
            } else if trimmed.isEmpty {
                endParagraph()
                endQuote()
            } else if trimmed.wholeMatch(of: /^([-*_])(?:\s*\1){2,}$/) != nil {
                endParagraph()
                endQuote()
                blocks.append(.rule)
            } else if let heading = trimmed.firstMatch(of: /^(#{1,6})\s+(.+)$/) {
                endParagraph()
                endQuote()
                blocks.append(.heading(level: heading.1.count, text: String(heading.2)))
            } else if let quoted = trimmed.firstMatch(of: /^>\s?(.*)$/) {
                endParagraph()
                quote.append(String(quoted.1))
            } else if let item = line.firstMatch(of: /^(\s*)([-*•]|\d+[.)])\s+(.+)$/) {
                endParagraph()
                endQuote()
                let marker = item.2.first?.isNumber == true ? String(item.2.dropLast()) + "." : "•"
                blocks.append(.item(marker: marker, indent: min(item.1.count / 2, 4), text: String(item.3)))
            } else {
                endQuote()
                paragraph.append(trimmed)
            }
        }
        endParagraph()
        endQuote()
        if let code, !code.lines.isEmpty {
            blocks.append(.code(code.lines.joined(separator: "\n"), language: code.language))
        }
        return blocks
    }
}

/// Validation and answer assembly for `DesignChat.Question` cards.
enum DesignQuestionLogic {
    /// One question with one choice is answered immediately on tap.
    static func answersAtOnce(_ question: DesignChat.Question) -> Bool {
        question.items.count == 1 && !question.items[0].multiSelect
    }

    /// Multi-item or multi-select questions require at least one choice per item with options.
    static func canSubmit(_ question: DesignChat.Question, picked: [Int: Set<String>]) -> Bool {
        guard !question.items.isEmpty else { return false }
        return question.items.indices.allSatisfy { index in
            let item = question.items[index]
            if item.options.isEmpty { return true }
            return !(picked[index] ?? []).isEmpty
        }
    }

    /// Selected options per item, ordered as offered and joined with "; " to match the Mac.
    static func formattedAnswers(_ question: DesignChat.Question, picked: [Int: Set<String>]) -> [String] {
        question.items.indices.map { index in
            let chosen = picked[index] ?? []
            return question.items[index].options.map(\.label).filter { chosen.contains($0) }.joined(separator: "; ")
        }
    }

    /// Subtle progress caption for multi-part or multi-select questions.
    static func progressCaption(_ question: DesignChat.Question, picked: [Int: Set<String>]) -> String? {
        if question.items.count > 1 {
            let answered = question.items.indices.count { index in
                let item = question.items[index]
                return item.options.isEmpty || !(picked[index] ?? []).isEmpty
            }
            return answered == question.items.count
                ? "Ready to answer"
                : "\(answered) of \(question.items.count) answered"
        }
        if let first = question.items.first, first.multiSelect {
            let count = (picked[0] ?? []).count
            return count == 0 ? nil : "\(count) selected"
        }
        return nil
    }
}

/// Shared UI copy, prompt starters, and visibility rules for the iOS player.
enum DesignModeHelpers {
    struct Starter: Identifiable, Equatable, Sendable {
        let title: String
        let prompt: String
        let symbol: String
        var id: String { prompt }
    }

    static let editStarters: [Starter] = [
        Starter(title: "Polish spacing & motion", prompt: "Polish the spacing, typography, and motion of this prototype.", symbol: "wand.and.stars"),
        Starter(title: "Springier feel", prompt: "Make the transitions and interactions feel springier and more responsive.", symbol: "waveform.path"),
        Starter(title: "Adapt for dark mode", prompt: "Adapt the colors and surfaces to look great in dark mode.", symbol: "moon.stars"),
        Starter(title: "Add tuning controls", prompt: "Add a Design Tool with live tuning controls for the key animation parameters.", symbol: "slider.horizontal.3"),
    ]

    static let newPrototypeStarters: [Starter] = [
        Starter(title: "Expandable card", prompt: "A card that smoothly expands into a full detail view when tapped.", symbol: "rectangle.expand.diagonal"),
        Starter(title: "Habit tracker", prompt: "A daily habit tracker with tappable streak rings and subtle haptics.", symbol: "checkmark.circle"),
        Starter(title: "Pomodoro timer", prompt: "A minimalist focus timer with a circular progress ring and Liquid Glass controls.", symbol: "timer"),
        Starter(title: "Draggable sheet", prompt: "A photo gallery screen with a smooth draggable bottom sheet.", symbol: "rectangle.bottomhalf.inset.filled"),
    ]

    static func composerPrompt(isWorking: Bool, hasQuestion: Bool) -> String {
        if hasQuestion { return "Type your answer…" }
        if isWorking { return "Add a follow-up…" }
        return "Ask for a change"
    }

    /// Shows the compact floating AI status pill only while the design sheet is closed and
    /// the assistant is actively working or waiting on a question.
    static func shouldShowActivePill(isSheetOpen: Bool, chat: DesignChat?) -> Bool {
        guard !isSheetOpen, let chat else { return false }
        return chat.isWorking || chat.question != nil
    }

    /// Shows the brief "Prototype updated" confirmation toast only when a turn finishes while
    /// the sheet is closed AND that turn produced a new undoable changes entry (different from
    /// `previousUndo`, so plain answers, failures, and stopped turns never falsely show it).
    static func shouldShowUpdatedToast(
        wasWorking: Bool,
        isWorking: Bool,
        isSheetOpen: Bool,
        hasQuestion: Bool,
        previousUndo: String?,
        currentUndo: String?
    ) -> Bool {
        guard wasWorking, !isWorking, !isSheetOpen, !hasQuestion, let currentUndo else { return false }
        return currentUndo != previousUndo
    }

    /// Never show the three-finger menu hint while the design sheet is open or during
    /// `-example` screenshot runs.
    static func shouldShowMenuHint(
        isDesignSheetOpen: Bool,
        showsMenu: Bool,
        menuGestureUses: Int,
        learnedAfter: Int,
        isExampleLaunch: Bool
    ) -> Bool {
        !isDesignSheetOpen && !showsMenu && menuGestureUses < learnedAfter && !isExampleLaunch
    }

    /// Semantic SF Symbol and color tone for each bundled gallery example.
    enum GalleryTone: Equatable, Sendable {
        case indigo, purple, pink, orange, cyan, blue, teal, green
    }

    static func gallerySymbol(for id: String) -> String {
        switch id {
        case "chat": "bubble.left.and.text.bubble.right"
        case "recipe": "fork.knife"
        case "player": "music.note"
        case "holo": "sparkles.rectangle.stack"
        case "forecast": "cloud.sun.rain"
        case "card": "rectangle.expand.diagonal"
        case "kit": "switch.2"
        case "flow": "rectangle.on.rectangle"
        case "header": "rectangle.topthird.inset.filled"
        case "pinch": "hand.pinch"
        case "video": "play.rectangle"
        case "product": "cube.transparent"
        default: "rectangle.stack"
        }
    }

    static func galleryTone(for id: String) -> GalleryTone {
        switch id {
        case "chat": .indigo
        case "recipe": .orange
        case "player": .pink
        case "holo": .purple
        case "forecast": .cyan
        case "card": .orange
        case "kit": .blue
        case "flow": .indigo
        case "header": .teal
        case "pinch": .green
        case "video": .pink
        case "product": .purple
        default: .blue
        }
    }

    /// Subtle character limit feedback once the draft nears `DesignRequest.longestText`.
    static func characterWarning(count: Int, limit: Int = DesignRequest.longestText) -> (text: String, isOver: Bool)? {
        let remaining = limit - count
        guard remaining <= 1500 else { return nil }
        if remaining < 0 {
            return ("\((-remaining).formatted()) over limit", true)
        }
        return ("\(remaining.formatted()) left", false)
    }

    /// Clear state-specific copy when designing is unavailable on the phone.
    static func unavailableCopy(for availability: PlayerDesign.Availability) -> (title: String, symbol: String, message: String) {
        switch availability {
        case .macWithoutDesign:
            (
                "Design from iPhone Is Off",
                "switch.2",
                "Turn on Design from iPhone inside the iPhone popover in tango’s toolbar on your Mac."
            )
        case .noMac, .ready:
            (
                "Mac Disconnected",
                "wifi.slash",
                "Keep tango open on your Mac with Play on iPhone turned on to continue designing."
            )
        }
    }

    /// Compact metadata caption for an attached photo preview.
    static func photoDetailCaption(width: Int, height: Int, bytes: Int) -> String {
        let sizeText = ByteCountFormatter.string(fromByteCount: Int64(max(bytes, 0)), countStyle: .file)
        guard width > 0, height > 0 else { return sizeText }
        return "\(width) × \(height) · \(sizeText)"
    }
}
