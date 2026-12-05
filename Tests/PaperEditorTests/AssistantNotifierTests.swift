import Foundation
import PaperModel
import Testing
@testable import PaperEditor

/// How a chat says its answer ended, and what a notification about it says
/// (`AssistantSession.onTurnEnded`, `AssistantNotifier`).
@Suite struct AssistantNotifierTests {
    /// Chats with a fake line each, and every end they reported.
    private func make() -> (AssistantChats, () -> [FakeTransport], () -> [(AssistantSession.ID, AssistantSession.TurnEnd)], () -> Int) {
        var made: [FakeTransport] = []
        var ends: [(AssistantSession.ID, AssistantSession.TurnEnd)] = []
        var starts = 0
        let chats = AssistantChats(store: DocumentStore()) {
            let transport = FakeTransport()
            made.append(transport)
            return transport
        }
        chats.onTurnEnded = { session, end in ends.append((session.id, end)) }
        chats.onTurnStarted = { _ in starts += 1 }
        return (chats, { made }, { ends }, { starts })
    }

    @Test func aFinishedAnswerReportsWhatItLastSaid() async throws {
        let (chats, transports, ends, starts) = make()
        await chats.current.send("Make a card")
        #expect(starts() == 1 && ends().isEmpty)
        let line = try #require(transports().first)
        line.onMessage?(["type": "text", "delta": "Added a card with a title."])
        line.onMessage?(["type": "done"])
        #expect(ends().count == 1)
        #expect(ends().first?.0 == chats.current.id)
        #expect(ends().first?.1 == .answered("Added a card with a title."))
    }

    /// A chat in the background reports too: it is not the one shown.
    @Test func aChatOutOfSightReportsItsEnd() async throws {
        let (chats, transports, ends, _) = make()
        let first = chats.current
        await first.send("One")
        _ = chats.newChat()
        transports()[0].onMessage?(["type": "text", "delta": "Done."])
        transports()[0].onMessage?(["type": "done"])
        #expect(ends().map(\.0) == [first.id])
    }

    @Test func aQuestionReportsWhatItAsks() async throws {
        let (chats, transports, ends, _) = make()
        await chats.current.send("Build a tab bar")
        let questions: [[String: Any]] = [[
            "question": "How many tabs?", "header": "Tabs", "multiSelect": false,
            "options": [["label": "Three"], ["label": "Five"]],
        ]]
        transports()[0].onMessage?(["type": "tool_call", "id": "q-1", "name": "ask_user", "input": ["questions": questions]])
        #expect(ends().map(\.1) == [.asking("How many tabs?")])
        #expect(chats.current.isWorking)
    }

    @Test func aProblemReportsTheProblem() async throws {
        let (chats, transports, ends, _) = make()
        await chats.current.send("Make a card")
        transports()[0].onMessage?(["type": "error", "message": "The model is overloaded."])
        transports()[0].onMessage?(["type": "done"])
        #expect(ends().map(\.1) == [.failed("The model is overloaded.")])
    }

    /// Ended by the person (Stop, a new conversation in the same chat, the window closing):
    /// they know, so nothing is reported.
    @Test func whatThePersonEndsIsNotReported() async throws {
        let (chats, transports, ends, _) = make()
        let chat = chats.current
        await chat.send("One")
        chat.stop()
        transports()[0].onMessage?(["type": "done"])
        #expect(!chat.isWorking)

        await chat.send("Two")
        chat.newChat()
        #expect(!chat.isWorking)

        await chat.send("Three")
        chats.closeAll()
        #expect(ends().isEmpty)

        // The next answer, not stopped, is.
        await chat.send("Four")
        let line = try #require(transports().last)
        line.onMessage?(["type": "done"])
        #expect(ends().map(\.1) == [.answered("")])
    }

    @Test func aNoteSaysWhoAnsweredAndWhat() {
        let chat = UUID()
        let answered = AssistantNotifier.note(
            for: .answered("**Done.** I added a `Card` view with a [title](https://example.com)."),
            chat: chat, title: "Make a card", document: "Recipe"
        )
        #expect(answered == .init(
            title: "Make a card", subtitle: "Recipe", body: "Done. I added a Card view with a title.", chat: chat
        ))
        #expect(AssistantNotifier.note(for: .answered(""), chat: chat, title: "T", document: "D").body == "Finished.")
        #expect(AssistantNotifier.note(for: .asking("How many tabs?"), chat: chat, title: "T", document: "D").body
            == "Needs your answer: How many tabs?")
        #expect(AssistantNotifier.note(for: .failed("Overloaded."), chat: chat, title: "T", document: "D").body
            == "Stopped: Overloaded.")
    }

    @Test func aLongAnswerIsCutAtAWord() {
        let text = Array(repeating: "word", count: 100).joined(separator: " ")
        let body = AssistantNotifier.note(for: .answered(text), chat: UUID(), title: "T", document: "D").body
        #expect(body.count <= AssistantNotifier.bodyLength + 1)
        #expect(body.hasSuffix("word…"))
    }

    @Test func markdownBecomesOneLineOfWords() {
        let markdown = """
        ## What changed

        - Added a **header**
        - Made the list *scroll*
        1. Then `Tab Bar`

        > Try it in the Viewer.
        """
        #expect(AssistantNotifier.plain(markdown)
            == "What changed Added a header Made the list scroll Then Tab Bar Try it in the Viewer.")
        #expect(AssistantNotifier.plain("2 * 3 = 6") == "2 * 3 = 6")
    }

    @Test func notesGoOnlyWhileTheWindowIsNotInFront() {
        #expect(!AssistantNotifier.shouldNotify(enabled: true, appIsActive: true, windowIsInFront: true))
        #expect(AssistantNotifier.shouldNotify(enabled: true, appIsActive: false, windowIsInFront: true))
        #expect(AssistantNotifier.shouldNotify(enabled: true, appIsActive: true, windowIsInFront: false))
        #expect(!AssistantNotifier.shouldNotify(enabled: false, appIsActive: false, windowIsInFront: false))
    }
}
