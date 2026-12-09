import Foundation
import PaperLink
import Testing
@testable import PaperPlayer

@Suite struct PlayerDesignFormattingTests {
    @Test func groupsConsecutiveActionsIntoCollapsibleSteps() {
        let entries: [DesignChat.Entry] = [
            .init(id: "u1", kind: .user, text: "Make it glow"),
            .init(id: "a1", kind: .action, text: "Inspected screen", symbol: "eye"),
            .init(id: "a2", kind: .action, text: "Added shadow", symbol: "wand.and.stars"),
            .init(id: "a3", kind: .action, text: "Updated colors", symbol: "paintpalette"),
            .init(id: "r1", kind: .assistant, text: "Done."),
            .init(id: "p1", kind: .problem, text: "Something failed"),
            .init(id: "a4", kind: .action, text: "Retried edit", symbol: "wand.and.stars"),
        ]
        let blocks = DesignTranscriptBlock.blocks(of: entries)
        #expect(blocks.count == 5)
        #expect(blocks[0] == .entry(entries[0]))
        #expect(blocks[1] == .steps(id: "a1", entries: [entries[1], entries[2], entries[3]]))
        #expect(blocks[2] == .entry(entries[4]))
        // Problems remain standalone so errors are never hidden inside collapsed step groups.
        #expect(blocks[3] == .entry(entries[5]))
        #expect(blocks[4] == .steps(id: "a4", entries: [entries[6]]))

        #expect(DesignTranscriptBlock.stepsSummary(of: [entries[1], entries[2], entries[3]]) == "3 steps")
        #expect(DesignTranscriptBlock.stepsSummary(of: [entries[6]]) == "Retried edit")
        #expect(DesignTranscriptBlock.stepsDefaultExpanded(count: 3, isActive: true))
        #expect(!DesignTranscriptBlock.stepsDefaultExpanded(count: 3, isActive: false))
        #expect(DesignTranscriptBlock.stepsDefaultExpanded(count: 2, isActive: false))
    }

    @Test func detectsLiveThoughtAtEndOfTranscript() {
        let thought = DesignChat.Entry(id: "t1", kind: .thought, text: "Planning layout")
        let reply = DesignChat.Entry(id: "r1", kind: .assistant, text: "Updated it.")
        let thinkingBlocks = DesignTranscriptBlock.blocks(of: [thought])
        #expect(DesignTranscriptBlock.isLiveThought(thinkingBlocks, isWorking: true))
        #expect(!DesignTranscriptBlock.isLiveThought(thinkingBlocks, isWorking: false))
        let doneBlocks = DesignTranscriptBlock.blocks(of: [thought, reply])
        #expect(!DesignTranscriptBlock.isLiveThought(doneBlocks, isWorking: true))
    }

    @Test func parsesMarkdownBlocksAndSanitizesInlineLinks() {
        let source = """
        ## Summary
        Updated the card:
        - Added soft glow
          - Tightened padding
            1. Verified contrast

        > Looks great in dark mode.

        ---

        ```markdown
        Example fence:
        ```swift
        let radius = 16
        ```
        """
        let blocks = DesignMarkdownBlock.parse(source)
        #expect(blocks == [
            .heading(level: 2, text: "Summary"),
            .paragraph("Updated the card:"),
            .item(marker: "•", indent: 0, text: "Added soft glow"),
            .item(marker: "•", indent: 1, text: "Tightened padding"),
            .item(marker: "1.", indent: 2, text: "Verified contrast"),
            .quote("Looks great in dark mode."),
            .rule,
            .code("Example fence:\n```swift\nlet radius = 16", language: "markdown"),
        ])

        // Unclosed code fence while streaming renders partial code block.
        let streaming = "Working:\n```json\n{\"a\": 1}"
        #expect(DesignMarkdownBlock.parse(streaming) == [
            .paragraph("Working:"),
            .code("{\"a\": 1}", language: "json"),
        ])

        #expect(DesignMarkdownBlock.opens(URL(string: "https://example.com")!))
        #expect(DesignMarkdownBlock.opens(URL(string: "http://example.com")!))
        #expect(!DesignMarkdownBlock.opens(URL(string: "file:///etc/passwd")!))
        #expect(!DesignMarkdownBlock.opens(URL(string: "javascript:alert(1)")!))

        // `inline` strips non-http/https links while keeping web links intact.
        let inline = DesignMarkdownBlock.inline("See [docs](https://example.com), [secret](file:///etc/passwd), and [bad](javascript:alert(1)).")
        let links = inline.runs.compactMap(\.link).map(\.absoluteString)
        #expect(links == ["https://example.com"])
    }

    @Test func validatesMultiItemQuestionsAndFormatsAnswersInOfferedOrder() {
        let single = DesignChat.Question(id: "q1", items: [
            .init(question: "Color?", options: [.init(label: "Blue"), .init(label: "Red")], multiSelect: false),
        ])
        #expect(DesignQuestionLogic.answersAtOnce(single))

        let multi = DesignChat.Question(id: "q2", items: [
            .init(question: "Style?", options: [.init(label: "Minimal"), .init(label: "Playful")], multiSelect: false),
            .init(question: "Extras?", options: [.init(label: "Badge"), .init(label: "Haptics"), .init(label: "Sound")], multiSelect: true),
        ])
        #expect(!DesignQuestionLogic.answersAtOnce(multi))
        // Cannot submit until every item has at least one pick.
        #expect(!DesignQuestionLogic.canSubmit(multi, picked: [:]))
        #expect(!DesignQuestionLogic.canSubmit(multi, picked: [0: ["Minimal"]]))
        #expect(DesignQuestionLogic.canSubmit(multi, picked: [0: ["Minimal"], 1: ["Sound", "Badge"]]))
        #expect(DesignQuestionLogic.formattedAnswers(multi, picked: [0: ["Minimal"], 1: ["Sound", "Badge"]]) == [
            "Minimal",
            "Badge; Sound",
        ])
    }

    @Test func visibilityAndPromptHelpersMatchAgentState() {
        #expect(DesignModeHelpers.composerPrompt(isWorking: false, hasQuestion: false) == "Ask for a change")
        #expect(DesignModeHelpers.composerPrompt(isWorking: true, hasQuestion: false) == "Add a follow-up…")
        #expect(DesignModeHelpers.composerPrompt(isWorking: true, hasQuestion: true) == "Type your answer…")

        let idleChat = DesignChat(prototype: "doc", chat: "c", isWorking: false)
        let workingChat = DesignChat(prototype: "doc", chat: "c", isWorking: true, status: "Editing…")
        let questionChat = DesignChat(
            prototype: "doc", chat: "c", isWorking: false,
            question: .init(id: "q", items: [.init(question: "Pick?", options: [.init(label: "A")])])
        )
        #expect(!DesignModeHelpers.shouldShowActivePill(isSheetOpen: false, chat: idleChat))
        #expect(DesignModeHelpers.shouldShowActivePill(isSheetOpen: false, chat: workingChat))
        #expect(DesignModeHelpers.shouldShowActivePill(isSheetOpen: false, chat: questionChat))
        #expect(!DesignModeHelpers.shouldShowActivePill(isSheetOpen: true, chat: workingChat))

        // Menu hint must never display over an open design sheet.
        #expect(!DesignModeHelpers.shouldShowMenuHint(
            isDesignSheetOpen: true, showsMenu: false, menuGestureUses: 0, learnedAfter: 2, isExampleLaunch: false
        ))
        #expect(DesignModeHelpers.shouldShowMenuHint(
            isDesignSheetOpen: false, showsMenu: false, menuGestureUses: 0, learnedAfter: 2, isExampleLaunch: false
        ))
        #expect(!DesignModeHelpers.shouldShowMenuHint(
            isDesignSheetOpen: false, showsMenu: false, menuGestureUses: 2, learnedAfter: 2, isExampleLaunch: false
        ))
    }

    @Test func omitsDuplicateOpenQuestionEntryByIDAndLegacyTextFallback() {
        let open = DesignChat.Question(id: "q2", items: [
            .init(question: "How many tabs?", options: [.init(label: "Three")]),
            .init(question: "Which behaviors?", options: [.init(label: "Hide on scroll")], multiSelect: true),
        ])
        // New Macs populate `questionID`, so deduping succeeds even if summary text differs.
        let byIDEntries: [DesignChat.Entry] = [
            .init(id: "e1", kind: .question, text: "Old question?", questionID: "q1"),
            .init(id: "e2", kind: .assistant, text: "Updated colors."),
            .init(id: "e3", kind: .user, text: "Add a tab bar"),
            .init(id: "e4", kind: .question, text: "Formatted differently", questionID: "q2"),
        ]
        let dedupedByID = DesignTranscriptBlock.blocks(of: byIDEntries, openQuestion: open)
        #expect(dedupedByID.count == 3)
        #expect(dedupedByID[0] == .entry(byIDEntries[0]))
        #expect(dedupedByID[2] == .entry(byIDEntries[2]))

        // Legacy Macs omit `questionID`: fall back to matching the joined question text.
        let legacyEntries: [DesignChat.Entry] = [
            .init(id: "q1", kind: .question, text: "Old question?"),
            .init(id: "a1", kind: .assistant, text: "Updated colors."),
            .init(id: "u2", kind: .user, text: "Add a tab bar"),
            .init(id: "q2", kind: .question, text: "How many tabs?\nWhich behaviors?"),
        ]
        let whileOpen = DesignTranscriptBlock.blocks(of: legacyEntries, openQuestion: open)
        #expect(whileOpen.count == 3)
        #expect(whileOpen[0] == .entry(legacyEntries[0]))
        #expect(whileOpen[2] == .entry(legacyEntries[2]))

        // Once answered (`openQuestion == nil`), all entries show normally.
        let afterAnswer = DesignTranscriptBlock.blocks(of: legacyEntries, openQuestion: nil)
        #expect(afterAnswer.count == 4)
    }

    @Test func updatedToastRequiresANewUndoableChangeFromTheCompletedTurn() {
        // First editing turn finishes while sheet is closed -> shows toast.
        #expect(DesignModeHelpers.shouldShowUpdatedToast(
            wasWorking: true, isWorking: false, isSheetOpen: false, hasQuestion: false,
            previousUndo: nil, currentUndo: "c1"
        ))
        // Follow-up plain answer / failed / stopped turn keeps earlier `c1` undo -> must NOT show toast.
        #expect(!DesignModeHelpers.shouldShowUpdatedToast(
            wasWorking: true, isWorking: false, isSheetOpen: false, hasQuestion: false,
            previousUndo: "c1", currentUndo: "c1"
        ))
        // Subsequent editing turn produces new undo `c2` -> shows toast.
        #expect(DesignModeHelpers.shouldShowUpdatedToast(
            wasWorking: true, isWorking: false, isSheetOpen: false, hasQuestion: false,
            previousUndo: "c1", currentUndo: "c2"
        ))
        // Sheet open, question waiting, or no undo entry -> never shows toast.
        #expect(!DesignModeHelpers.shouldShowUpdatedToast(
            wasWorking: true, isWorking: false, isSheetOpen: true, hasQuestion: false,
            previousUndo: nil, currentUndo: "c1"
        ))
        #expect(!DesignModeHelpers.shouldShowUpdatedToast(
            wasWorking: true, isWorking: false, isSheetOpen: false, hasQuestion: true,
            previousUndo: nil, currentUndo: "c1"
        ))
        #expect(!DesignModeHelpers.shouldShowUpdatedToast(
            wasWorking: true, isWorking: false, isSheetOpen: false, hasQuestion: false,
            previousUndo: nil, currentUndo: nil
        ))
    }

    @Test func questionProgressAndCharacterWarnings() throws {
        let multi = DesignChat.Question(id: "q", items: [
            .init(question: "One?", options: [.init(label: "A")]),
            .init(question: "Two?", options: [.init(label: "B")], multiSelect: true),
        ])
        #expect(DesignQuestionLogic.progressCaption(multi, picked: [:]) == "0 of 2 answered")
        #expect(DesignQuestionLogic.progressCaption(multi, picked: [0: ["A"]]) == "1 of 2 answered")
        #expect(DesignQuestionLogic.progressCaption(multi, picked: [0: ["A"], 1: ["B"]]) == "Ready to answer")

        let singleMulti = DesignChat.Question(id: "q2", items: [
            .init(question: "Pick any", options: [.init(label: "A"), .init(label: "B")], multiSelect: true),
        ])
        #expect(DesignQuestionLogic.progressCaption(singleMulti, picked: [:]) == nil)
        #expect(DesignQuestionLogic.progressCaption(singleMulti, picked: [0: ["A", "B"]]) == "2 selected")

        #expect(DesignModeHelpers.characterWarning(count: 100) == nil)
        let near = try #require(DesignModeHelpers.characterWarning(count: 7200))
        #expect(near.text == "800 left" && !near.isOver)
        let over = try #require(DesignModeHelpers.characterWarning(count: 8050))
        #expect(over.text == "50 over limit" && over.isOver)

        let offCopy = DesignModeHelpers.unavailableCopy(for: .macWithoutDesign)
        #expect(offCopy.title.contains("Off"))
        #expect(offCopy.symbol == "switch.2")
        let disconnectedCopy = DesignModeHelpers.unavailableCopy(for: .noMac)
        #expect(disconnectedCopy.symbol == "wifi.slash")

        let caption = DesignModeHelpers.photoDetailCaption(width: 1568, height: 1176, bytes: 245_000)
        #expect(caption.contains("1568 × 1176"))
    }
}
