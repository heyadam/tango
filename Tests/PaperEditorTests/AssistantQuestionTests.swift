import AppKit
import Foundation
import PaperModel
import Testing
@testable import PaperEditor

/// The assistant asking the person something in the middle of an answer (`ask_user`), driven
/// with a fake line.
@Suite struct AssistantQuestionTests {
    private func make(_ store: DocumentStore = DocumentStore()) -> (AssistantSession, FakeTransport) {
        let transport = FakeTransport()
        return (AssistantSession(store: store) { transport }, transport)
    }

    /// Plays the model asking `count` questions in one call.
    private func ask(_ transport: FakeTransport, call: String = "q-1", count: Int = 1, multi: Bool = false) {
        let questions = (1...count).map { number -> [String: Any] in
            [
                "question": "How many tabs \(number)?", "header": "Tabs", "multiSelect": multi,
                "options": [["label": "Three", "description": "Home, Search, Profile"], ["label": "Five"]],
            ]
        }
        transport.onMessage?(["type": "tool_call", "id": call, "name": "ask_user", "input": ["questions": questions]])
    }

    @Test func aQuestionWaitsForThePersonAndTheAnswerGoesOn() async throws {
        let (session, transport) = make()
        await session.send("Build a tab bar")
        let start = try #require(transport.sent("start").first)
        #expect(start["questions"] as? Bool == true)
        #expect((start["systemPrompt"] as? String)?.contains("call `ask_user`") == true)
        #expect((ProcessTransport.outgoing(start, apiKey: nil)["tools"] as? [[String: Any]])?.contains { $0["name"] as? String == "ask_user" } == true)

        ask(transport)
        // Nothing is answered yet: the model's call waits on the person.
        #expect(transport.sent("tool_result").isEmpty && session.isWorking)
        #expect(session.status == "Waiting for your answer…")
        let question = try #require(session.entries.last?.question)
        #expect(session.entries.last?.kind == .question && session.waitingQuestion == question.id)
        #expect(question.state == .waiting && question.items.map(\.header) == ["Tabs"])
        #expect(question.items[0].options.map(\.label) == ["Three", "Five"])
        #expect(question.items[0].options[0].detail == "Home, Search, Profile")

        session.answer(question.id, ["Five"])
        let result = try #require(transport.sent("tool_result").first)
        #expect(result["id"] as? String == "q-1" && result["isError"] as? Bool == false)
        #expect((result["text"] as? String)?.contains("\"How many tabs 1?\" = \"Five\"") == true)
        #expect(session.waitingQuestion == nil && session.status == "Working…" && session.isWorking)
        #expect(session.entries.last?.question?.state == .answered(["Five"]))
        // Answered, it is not answered again.
        session.answer(question.id, ["Three"])
        #expect(transport.sent("tool_result").count == 1)

        transport.onMessage?(["type": "text", "delta": "Five tabs it is."])
        transport.onMessage?(["type": "done"])
        #expect(!session.isWorking && session.entries.map(\.kind) == [.user, .question, .assistant])
    }

    @Test func whatIsTypedWhileAQuestionWaitsIsTheAnswer() async throws {
        let store = DocumentStore()
        let (session, transport) = make(store)
        await session.send("Build a tab bar")
        ask(transport, count: 2, multi: true)
        await session.send("  Four, with a big plus in the middle ")
        // Not a message of its own: nothing waits its turn and nothing new is said to the model.
        #expect(session.queued.isEmpty && transport.sent("user").count == 1)
        let text = try #require(transport.sent("tool_result").first?["text"] as? String)
        #expect(text.contains("\"How many tabs 1?\" = \"Four, with a big plus in the middle\""))
        #expect(text.contains("\"How many tabs 2?\" = \"Four, with a big plus in the middle\""))
        #expect(session.entries.last?.question?.state == .answered(Array(repeating: "Four, with a big plus in the middle", count: 2)))
        // With nothing waiting, what is typed while the answer goes on waits its turn as before.
        await session.send("And a search field")
        #expect(session.queued.map(\.text) == ["And a search field"])
    }

    @Test func whatIsAttachedGoesWithATypedAnswerAndIsUsedUp() async throws {
        let store = DocumentStore()
        let card = try #require(store.addView(.view, name: "Card"))
        let (session, transport) = make(store)
        await session.send("Build a tab bar", references: [])
        ask(transport)
        let picture = try #require(AssistantMediaLoader.picture(NSImage(size: NSSize(width: 8, height: 8), flipped: false) { rect in
            NSColor.red.setFill()
            rect.fill()
            return true
        }, name: "Mock"))
        store.assistantReferences = [AssistantReference(.view(card)), AssistantReference(.media(picture))]
        await session.send("Like this one")
        let result = try #require(transport.sent("tool_result").first)
        let text = try #require(result["text"] as? String)
        #expect(text.contains("= \"Like this one\"") && text.contains("The person attached these") && text.contains("Card"))
        #expect(text.contains("Picture \"Mock\": image 1."))
        #expect((result["images"] as? [String])?.count == 1 && (result["imageMediaTypes"] as? [String])?.count == 1)
        // Used up by the answer: they do not ride along with the next message.
        #expect(store.assistantReferences.isEmpty)
    }

    @Test func anAnswerLeftOutIsTheModelsToDecide() async throws {
        let (session, transport) = make()
        await session.send("Build a tab bar")
        ask(transport, count: 2)
        let question = try #require(session.openQuestion)
        session.answer(question.id, ["Three, Five"])
        let text = try #require(transport.sent("tool_result").first?["text"] as? String)
        #expect(text.contains("\"How many tabs 1?\" = \"Three, Five\"") && text.contains("\"How many tabs 2?\" = \"No answer: decide for yourself\""))
    }

    @Test func stoppingOrSteeringDismissesTheQuestion() async throws {
        let (session, transport) = make()
        await session.send("Build a tab bar")
        ask(transport)
        let question = try #require(session.openQuestion)
        session.stop()
        // The line answers the waiting call itself when it is interrupted.
        #expect(transport.sent("interrupt").count == 1 && transport.sent("tool_result").isEmpty)
        #expect(session.waitingQuestion == nil && session.entries.last?.question?.state == .dismissed)
        session.answer(question.id, ["Five"])
        #expect(transport.sent("tool_result").isEmpty)
        transport.onMessage?(["type": "done"])
        #expect(!session.isWorking)

        await session.send("Again")
        ask(transport, call: "q-2")
        await session.steer("No, make it a sidebar")
        #expect(session.entries.last { $0.kind == .question }?.question?.state == .dismissed)
        #expect(session.queued.map(\.text) == ["No, make it a sidebar"] && transport.sent("tool_result").isEmpty)
    }

    @Test func theLineClosingDismissesTheQuestion() async throws {
        let (session, transport) = make()
        await session.send("Build a tab bar")
        ask(transport)
        transport.onClose?(nil)
        #expect(!session.isWorking && session.waitingQuestion == nil)
        #expect(session.entries.first { $0.kind == .question }?.question?.state == .dismissed)
        // A new chat forgets it.
        session.newChat()
        #expect(session.openQuestion == nil && session.entries.isEmpty)
    }

    @Test func whereNobodyCanAnswerTheToolIsNotOfferedAndAStrayCallIsAnsweredAtOnce() async throws {
        let (session, transport) = make()
        // An agent on its copy is such a chat.
        #expect(!session.child(store: DocumentStore()).asksQuestions)
        session.asksQuestions = false
        await session.send("Build a tab bar")
        let start = try #require(transport.sent("start").first)
        #expect(start["questions"] == nil)
        let prompt = try #require(start["systemPrompt"] as? String)
        #expect(!prompt.contains("ask_user") && prompt.contains("ask one short question"))
        #expect((ProcessTransport.outgoing(start, apiKey: nil)["tools"] as? [[String: Any]])?.count == 6)

        ask(transport)
        let result = try #require(transport.sent("tool_result").first)
        #expect(result["text"] as? String == QuestionTool.nobody && result["isError"] as? Bool == false)
        #expect(session.waitingQuestion == nil && !session.entries.contains { $0.kind == .question })
    }

    @Test func aQuestionThatCannotBeShownIsRefused() async throws {
        let (session, transport) = make()
        await session.send("Build a tab bar")
        func call(_ id: String, _ input: [String: Any]) -> [String: Any]? {
            transport.onMessage?(["type": "tool_call", "id": id, "name": "ask_user", "input": input])
            return transport.sent("tool_result").last { $0["id"] as? String == id }
        }
        #expect(call("a", [:])?["isError"] as? Bool == true)
        #expect(call("b", ["questions": [["question": " ", "options": ["A", "B"]]]])?["isError"] as? Bool == true)
        let one = call("c", ["questions": [["question": "Which?", "options": [["label": "Only"]]]]])
        #expect(one?["isError"] as? Bool == true && (one?["text"] as? String)?.contains("at least two") == true)
        #expect(session.waitingQuestion == nil && !session.entries.contains { $0.kind == .question })

        // Choices may be bare labels, one question may come without the list around it, and
        // what is past the most that fit is left out.
        #expect(call("d", ["question": "Which?", "options": ["A", "B", "C", "D", "E", ""]]) == nil)
        let shown = try #require(session.openQuestion)
        #expect(shown.items.count == 1 && shown.items[0].options.map(\.label) == ["A", "B", "C", "D"] && !shown.items[0].multiSelect)
        // One question at a time: a second call while the first waits is sent back.
        let second = call("e", ["questions": [["question": "And?", "options": ["A", "B"]]]])
        #expect(second?["isError"] as? Bool == true && session.openQuestion?.id == shown.id)
    }

    @Test func toolListsHaveAskUserOnlyWhereSomeoneCanAnswer() throws {
        let six = ["get_document", "edit_document", "view_prototype", "interact_prototype", "undo", "redo"]
        #expect(ChatRequest.tools(agents: false).map(\.name) == six)
        #expect(ChatRequest.tools(agents: false, questions: true).map(\.name) == six + ["ask_user"])
        #expect(ChatRequest.tools(agents: true, questions: true).map(\.name) == six + ["ask_user", "run_agents", "message_agent", "adopt_agent"])
        #expect(ChatRequest.sidecarTools(questions: true).count == 7 && ChatRequest.sidecarTools().count == 6)
        for dialect in [ChatTransport.Dialect.completions, .responses, .anthropic] {
            #expect(ChatRequest.tools(for: dialect, questions: true).count == 7 && ChatRequest.tools(for: dialect).count == 6)
        }
        // Outside agents have their own ways to ask the person.
        #expect(!AgentServer.tools.contains { $0["name"] as? String == "ask_user" })
        // Every provider takes the schema as it is.
        let schema = try JSONSerialization.data(withJSONObject: QuestionTool.tool.parameters)
        let plain = try JSONSerialization.data(withJSONObject: ChatRequest.plain(QuestionTool.tool.parameters))
        #expect(try JSONSerialization.jsonObject(with: schema) as? NSDictionary == JSONSerialization.jsonObject(with: plain) as? NSDictionary)
    }
}
