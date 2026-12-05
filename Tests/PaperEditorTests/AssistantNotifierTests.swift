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

    /// A tool call that failed is a problem line in the chat, but the model goes on from it:
    /// the answer that finishes after it is told as finished.
    @Test func aToolThatFailedAlongTheWayIsNotHowTheAnswerEnded() async throws {
        let (chats, transports, ends, _) = make()
        await chats.current.send("Make a card")
        let line = try #require(transports().first)
        line.onMessage?(["type": "tool_call", "id": "call-1", "name": "edit_document",
                         "input": ["operations": [["op": "set_property", "ref": "nothing", "property": "x", "value": 1]]]])
        #expect(chats.current.entries.contains { $0.kind == .problem })
        line.onMessage?(["type": "text", "delta": "Fixed it: added the card."])
        line.onMessage?(["type": "done"])
        #expect(ends().map(\.1) == [.answered("Fixed it: added the card.")])
    }

    /// What the chat shows of the problem is what is told, not the provider's raw words, and
    /// only the first: the line's exit after it adds nothing.
    @Test func aProblemIsToldAsTheChatShowsIt() async throws {
        let (chats, transports, ends, _) = make()
        // Claude on a key, in defaults of the test's own.
        let defaults = try #require(UserDefaults(suiteName: "AssistantNotifierTests.\(UUID())"))
        defaults.set(true, forKey: AssistantSettings.claudeUsesKeyKey)
        chats.current.defaults = defaults
        await chats.current.send("Make a card")
        transports()[0].onMessage?(["type": "error", "message": #"{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"}}"#])
        #expect(ends().map(\.1) == [.failed("Claude refused the API key. Check it in Settings (Command-comma).")])
    }

    /// Messages queued behind an answer: the chat goes on with them, so only the last answer
    /// is told.
    @Test func queuedMessagesAreToldOnceTheLastIsAnswered() async throws {
        let (chats, transports, ends, _) = make()
        let chat = chats.current
        await chat.send("One")
        await chat.send("Two")
        #expect(chat.queued.count == 1)
        transports()[0].onMessage?(["type": "text", "delta": "First."])
        transports()[0].onMessage?(["type": "done"])
        #expect(ends().isEmpty)
        await eventually(within: 5) { chat.isWorking }
        transports()[0].onMessage?(["type": "text", "delta": "Second."])
        transports()[0].onMessage?(["type": "done"])
        #expect(ends().map(\.1) == [.answered("Second.")])
    }

    /// Showing or deleting a chat is passed on, so what notified about it is read.
    @Test func showingOrDeletingAChatIsPassedOn() async {
        let (chats, _, _, _) = make()
        var selected: [AssistantSession.ID] = []
        var deleted: [AssistantSession.ID] = []
        chats.hooks.selected = { selected.append($0) }
        chats.hooks.deleted = { deleted.append($0) }
        let first = chats.current
        await first.send("One")
        let second = chats.newChat()
        chats.select(first.id)
        #expect(selected == [second.id, first.id])
        chats.delete(second.id)
        #expect(deleted == [second.id])
    }

    /// The Dock counts chats, not notes: a chat that notified twice is one, and it goes once
    /// it is seen.
    @Test func theDockCountsChatsWithANoteNotYetSeen() {
        var unseen = AssistantNotifier.Unseen()
        #expect(unseen.badge == nil)
        let one = UUID(), two = UUID()
        unseen.posted(one)
        unseen.posted(one)
        unseen.posted(two)
        #expect(unseen.badge == "2")
        unseen.seen([one])
        #expect(unseen.badge == "1")
        unseen.seen([one, two])
        #expect(unseen.badge == nil)
        unseen.posted(one)
        unseen.clear()
        #expect(unseen.badge == nil)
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
