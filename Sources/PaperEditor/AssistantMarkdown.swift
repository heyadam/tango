import SwiftUI

/// An answer from the assistant, which writes Markdown: paragraphs, headings, lists,
/// blockquotes, rules and fenced code blocks, with emphasis, inline code and links inside them.
struct AssistantMarkdown: View {
    let text: String

    enum Block: Equatable {
        case paragraph(String)
        case heading(level: Int, text: String)
        /// `marker` is "•" or a number with its dot; `indent` counts levels in.
        case item(marker: String, indent: Int, text: String)
        case quote(String)
        case rule
        case code(String, language: String?)
    }

    var body: some View {
        let parsed = Self.blocks(of: text)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(parsed.enumerated()), id: \.offset) { index, block in
                let previous = index > 0 ? parsed[index - 1] : nil
                blockView(block)
                    .padding(.top, Self.spacing(before: block, after: previous))
            }
        }
        .font(AssistantStyle.body)
        .lineSpacing(3)
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
        // What is shown here may be someone else's words (an extension's README): only a
        // web page opens, never a file or another app's link.
        .environment(\.openURL, OpenURLAction { url in Self.opens(url) ? .systemAction : .discarded })
    }

    @ViewBuilder private func blockView(_ block: Block) -> some View {
        switch block {
        case let .paragraph(text):
            Text(Self.inline(text))
                .fixedSize(horizontal: false, vertical: true)
        case let .heading(level, text):
            Text(Self.inline(text))
                .font(Self.headingFont(level))
                .fixedSize(horizontal: false, vertical: true)
        case let .item(marker, indent, text):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(marker)
                    .foregroundStyle(AssistantStyle.dim)
                    .monospacedDigit()
                    .frame(minWidth: 16, alignment: marker == "•" ? .center : .trailing)
                Text(Self.inline(text))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, CGFloat(indent) * 14)
        case let .quote(text):
            HStack(alignment: .top, spacing: 10) {
                Capsule()
                    .fill(Color.accentColor.opacity(0.45))
                    .frame(width: 2.5)
                Text(Self.inline(text))
                    .foregroundStyle(AssistantStyle.dim)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 2)
        case .rule:
            Divider()
                .overlay(AssistantStyle.line)
                .padding(.vertical, 2)
        case let .code(code, language):
            AssistantCodeBlock(code: code, language: language)
        }
    }

    private static func headingFont(_ level: Int) -> Font {
        switch level {
        case 1: .title3.weight(.semibold)
        case 2: .headline
        default: .body.weight(.semibold)
        }
    }

    private static func spacing(before block: Block, after previous: Block?) -> CGFloat {
        guard let previous else { return 0 }
        switch (previous, block) {
        case (.item, .item): return 4
        case (.heading, _): return 5
        case (_, .heading): return 14
        case (_, .code), (.code, _): return 10
        case (_, .rule), (.rule, _): return 10
        case (_, .item): return 8
        case (.item, _): return 9
        default: return 9
        }
    }

    /// Whether a link may be followed: a web address and nothing else.
    static func opens(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https"
    }

    static func inline(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        guard var styled = try? AttributedString(markdown: text, options: options) else { return AttributedString(text) }
        // A link that is not to a web page stays as its words.
        for run in styled.runs {
            if let link = run.link, !opens(link) { styled[run.range].link = nil }
        }
        // Inline code in the size the code blocks use, with a subtle pill background.
        for run in styled.runs where run.inlinePresentationIntent?.contains(.code) == true {
            styled[run.range].font = AssistantStyle.small.monospaced()
            styled[run.range].backgroundColor = AssistantStyle.inlineCodeFill
        }
        return styled
    }

    /// Splits Markdown into the blocks drawn above. Text still arriving may end inside a
    /// code fence; what follows the fence is then code so far.
    static func blocks(of text: String) -> [Block] {
        var blocks: [Block] = []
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
                if let current = code {
                    blocks.append(.code(current.lines.joined(separator: "\n"), language: current.language))
                    code = nil
                } else {
                    endParagraph()
                    endQuote()
                    let rawLang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                    code = (language: rawLang.isEmpty ? nil : rawLang, lines: [])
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

/// A fenced code block with a sleek header bar showing its language and a one-click Copy button.
private struct AssistantCodeBlock: View {
    let code: String
    let language: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text(language ?? "code")
                    .font(AssistantStyle.micro.monospaced())
                    .foregroundStyle(AssistantStyle.dim)
                Spacer(minLength: 4)
                AssistantCopyButton(text: code, label: "Copy", iconSize: 10)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(AssistantStyle.codeHeader)
            .overlay(alignment: .bottom) {
                Rectangle().fill(AssistantStyle.subtleLine).frame(height: 1)
            }

            ScrollView(.horizontal) {
                Text(code)
                    .font(AssistantStyle.small.monospaced())
                    .lineSpacing(2)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 9)
                    .textSelection(.enabled)
            }
            .scrollIndicators(.never)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(AssistantStyle.codeFill)
        .clipShape(.rect(cornerRadius: AssistantStyle.radius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: AssistantStyle.radius, style: .continuous)
                .strokeBorder(AssistantStyle.line, lineWidth: 1)
        }
    }
}
