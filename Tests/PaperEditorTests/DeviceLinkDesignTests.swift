import AppKit
import Foundation
import Network
import Testing
import PaperGallery
import PaperLink
import PaperModel
@testable import PaperPlayer
@testable import PaperEditor

/// Designing from the phone, the whole path with real sockets on this Mac: the player's
/// `PlayerStore.design`, the link, the editor's `DeviceLink`, a window's `PhoneDesignRelay`
/// and its chat, answered by a fake line in place of a model.
@Suite(.serialized) struct DeviceLinkDesignTests {
    private func wait(_ what: String, seconds: Double = 60, until done: () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !done() {
            guard Date() < end else {
                Issue.record("Timed out waiting for \(what)")
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private func pair(allowsDesign: Bool = true, advertisesDesign: Bool = true) async throws -> (mac: DeviceLink, phone: PlayerStore) {
        let mac = DeviceLink(keys: MemoryLinkKeyStore(), advertises: false)
        mac.helloWait = 600
        mac.allowsDesign = allowsDesign
        mac.isEnabled = true
        try await wait("the Mac to listen") { mac.port != nil }
        let key = try #require(mac.key)
        let phone = PlayerStore(
            keys: MemoryLinkKeyStore(key), deviceName: "Test iPhone", screen: CGSize(width: 402, height: 874),
            sendsRequests: false, advertisesDesign: advertisesDesign
        )
        phone.connect(to: .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: mac.port!)!), name: "Mac")
        try await wait("the hellos") { mac.phones.count == 1 && phone.design.availability != .noMac }
        return (mac, phone)
    }

    /// A window on the Mac: its document, its chats on a fake line, and the relay that
    /// shows a phone its chat, sending under `prototype`.
    private struct Window {
        let store: DocumentStore
        let chats: AssistantChats
        let transport: FakeTransport
        let relay: PhoneDesignRelay
    }

    private func window(_ prototype: String, on mac: DeviceLink, store: DocumentStore = DocumentStore()) -> Window {
        let transport = FakeTransport()
        let chats = AssistantChats(store: store) { transport }
        let relay = PhoneDesignRelay(chats: chats, prototype: prototype, interval: 0.02) { [weak mac] in mac?.publish(chat: $0) }
        mac.design(for: prototype) { [weak relay] request, picture, phone in
            guard let relay else { return "The window is gone." }
            return relay.handle(request, picture: picture, from: phone)
        }
        relay.start()
        return Window(store: store, chats: chats, transport: transport, relay: relay)
    }

    private func front(_ window: Window, _ prototype: String, on mac: DeviceLink) {
        mac.publish(.init(prototype: prototype, name: "Doc", package: window.store.package))
    }

    @Test func designIsOfferedOnlyWhileItIsTurnedOnAndTheLinkStaysUp() async throws {
        let (mac, phone) = try await pair(allowsDesign: false)
        defer { mac.isEnabled = false; phone.unpair() }
        #expect(phone.design.availability == .macWithoutDesign)
        #expect(mac.phones.first?.designs == true)

        mac.allowsDesign = true
        try await wait("design to be offered") { phone.design.availability == .ready }
        mac.allowsDesign = false
        try await wait("design to be taken back") { phone.design.availability == .macWithoutDesign }
        // Said in a second hello on the same connection: nothing was dropped for it.
        #expect(mac.phones.count == 1 && phone.link == .connected("Mac"))
    }

    @Test func aMessageFromThePhoneIsAnsweredInTheWindowsChatAndTheChatComesBack() async throws {
        let (mac, phone) = try await pair()
        defer { mac.isEnabled = false; phone.unpair() }
        let window = window("doc", on: mac)
        defer { window.relay.stop() }
        // Something the person has pointed at on the Mac, for a message of their own.
        let pointed = [AssistantReference(.view(window.store.document.screen.id))]
        window.store.assistantReferences = pointed
        front(window, "doc", on: mac)
        try await wait("the prototype and its chat") { phone.live?.id == "doc" && phone.design.chat(for: "doc") != nil }
        #expect(phone.design.chat?.entries.isEmpty == true)

        #expect(phone.design.send("Make a button", to: "doc"))
        try await wait("the message to reach the model") { !window.transport.sent("user").isEmpty }
        #expect((window.transport.sent("user").first?["text"] as? String)?.hasSuffix("Make a button") == true)
        #expect(window.store.assistantReferences == pointed)
        try await wait("the chat to show it") { phone.design.chat?.entries.map(\.kind) == [.user] && phone.design.chat?.isWorking == true }
        #expect(phone.design.sending(to: "doc").isEmpty)
        #expect(phone.design.chat?.title == "Make a button")

        window.transport.onMessage?(["type": "text", "delta": "Here is "])
        window.transport.onMessage?(["type": "text", "delta": "a button."])
        window.transport.onMessage?(["type": "done"])
        try await wait("the answer") { phone.design.chat?.isWorking == false }
        #expect(phone.design.chat?.entries.map(\.kind) == [.user, .assistant])
        #expect(phone.design.chat?.entries.last?.text == "Here is a button.")
        #expect(phone.design.problem == nil)

        // The Mac's own copy of the chat is the same one: it was not a chat of the phone's.
        #expect(window.chats.current.entries.map(\.text) == ["Make a button", "Here is a button."])
    }

    @Test func thePhoneStopsAnAnswerAndAnswersAQuestionByItsChoice() async throws {
        let (mac, phone) = try await pair()
        defer { mac.isEnabled = false; phone.unpair() }
        let window = window("doc", on: mac)
        defer { window.relay.stop() }
        front(window, "doc", on: mac)
        try await wait("the chat") { phone.design.chat(for: "doc") != nil }
        let session = window.chats.current

        phone.design.send("Build a tab bar", to: "doc")
        try await wait("the message") { !window.transport.sent("user").isEmpty }
        window.transport.onMessage?(["type": "tool_call", "id": "q-1", "name": "ask_user", "input": ["questions": [[
            "question": "How many tabs?", "header": "Tabs", "multiSelect": false,
            "options": [["label": "Three", "description": "Home, Search, Profile"], ["label": "Five"]],
        ]]]])
        try await wait("the question") { phone.design.chat?.question != nil }
        let question = try #require(phone.design.chat?.question)
        #expect(question.items.map(\.question) == ["How many tabs?"])
        #expect(question.items[0].options == [.init(label: "Three", detail: "Home, Search, Profile"), .init(label: "Five")])
        #expect(phone.design.chat?.status == "Waiting for your answer…")

        #expect(phone.design.answer("doc", ["Five"]))
        try await wait("the answer to reach the model") { !window.transport.sent("tool_result").isEmpty }
        #expect((window.transport.sent("tool_result").first?["text"] as? String)?.contains("\"How many tabs?\" = \"Five\"") == true)
        try await wait("the question to go") { phone.design.chat?.question == nil }
        // Answered, it is not answered again: the Mac says so.
        #expect(!phone.design.answer("doc", ["Three"]))

        #expect(session.isWorking)
        #expect(phone.design.stop("doc"))
        try await wait("the stop") { window.transport.sent("interrupt").count + window.transport.sent("stop").count > 0 || !session.isWorking || session.status == "Stopping…" }
    }

    @Test func thePhoneTakesBackAnAnswersChanges() async throws {
        let (mac, phone) = try await pair()
        defer { mac.isEnabled = false; phone.unpair() }
        let store = DocumentStore()
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        let window = window("doc", on: mac, store: store)
        defer { window.relay.stop() }
        front(window, "doc", on: mac)
        try await wait("the chat") { phone.design.chat(for: "doc") != nil }
        let empty = store.fullDocument
        // Nothing to take back yet.
        #expect(!phone.design.undo("doc"))

        phone.design.send("Make a card", to: "doc")
        try await wait("the message") { !window.transport.sent("user").isEmpty }
        undo.beginUndoGrouping()
        window.transport.onMessage?(["type": "tool_call", "id": "call-1", "name": "edit_document", "input": ["operations": AssistantToolboxTests.cardBatch]])
        undo.endUndoGrouping()
        window.transport.onMessage?(["type": "done"])
        #expect(store.fullDocument != empty)
        try await wait("the changes to be undoable on the phone") { phone.design.chat?.undo != nil }
        #expect(phone.design.chat?.entries.last?.kind == .changes)
        #expect(phone.design.chat?.undo == phone.design.chat?.entries.last?.id)

        #expect(phone.design.undo("doc"))
        try await wait("the undo") { store.fullDocument == empty }
        try await wait("the phone to hear it cannot be undone twice") { phone.design.chat?.undo == nil }
        #expect(phone.design.chat?.entries.last?.text == "Changes undone")
        #expect(phone.design.problem == nil)
    }

    @Test func aPhotoGoesWithTheMessageAndWhatIsNotOneIsRefused() async throws {
        let (mac, phone) = try await pair()
        defer { mac.isEnabled = false; phone.unpair() }
        let window = window("doc", on: mac)
        defer { window.relay.stop() }
        front(window, "doc", on: mac)
        try await wait("the chat") { phone.design.chat(for: "doc") != nil }

        let context = CGContext(
            data: nil, width: 64, height: 48, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )!
        let photo = try #require(PlayerDesign.jpeg(context.makeImage()!))
        #expect(phone.design.send("Like this", picture: photo, to: "doc"))
        try await wait("the message") { !window.transport.sent("user").isEmpty }
        let images = try #require(window.transport.sent("user").first?["images"] as? [[String: Any]])
        #expect(images.count == 1)
        #expect((images.first?["label"] as? String)?.contains("Photo from Test iPhone") == true)
        // The chips the person pointed at on the Mac are theirs: the photo is not left there.
        #expect(window.store.assistantReferences.isEmpty)

        // A picture far larger than a phone makes one is not decoded.
        let huge = CGContext(
            data: nil, width: AssistantMediaLoader.largestSideRead + 1, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )!
        #expect(AssistantMediaLoader.picture(data: try #require(PlayerDesign.jpeg(huge.makeImage()!)), name: "Huge") == nil)

        // Bytes that are not a picture are not sent to the model with a message.
        #expect(phone.design.send("And this", picture: Data("not a picture".utf8), to: "doc"))
        try await wait("the refusal") { phone.design.problem != nil }
        #expect(phone.design.problem == "The picture could not be read on the Mac.")
        #expect(window.transport.sent("user").count == 1)
        #expect(window.chats.current.queued.isEmpty)
    }

    @Test func aRequestForAPrototypeThatIsNotTheOneSentIsRefused() async throws {
        let (mac, phone) = try await pair()
        defer { mac.isEnabled = false; phone.unpair() }
        let window = window("doc", on: mac)
        defer { window.relay.stop() }
        let other = self.window("other", on: mac)
        defer { other.relay.stop() }
        front(window, "doc", on: mac)
        try await wait("the chat") { phone.design.chat(for: "doc") != nil }

        // The window behind has a chat too, and is not the one a phone's message goes to.
        #expect(phone.design.send("Make a button", to: "other"))
        try await wait("the refusal") { phone.design.problem != nil }
        #expect(phone.design.problem == "That prototype is no longer the one in front on the Mac.")
        #expect(other.transport.sent.isEmpty && window.transport.sent.isEmpty)

        // That window comes to the front: its chat is the one shown, and asked.
        await other.chats.current.send("From the Mac")
        front(other, "other", on: mac)
        try await wait("the other window's chat") { phone.design.chat(for: "other")?.entries.map(\.text) == ["From the Mac"] }
        #expect(phone.design.chat(for: "doc") == nil)
    }

    /// The link's side of it: what the app is handed, and the phone told which prototype
    /// is its new one. The app's own opening of a window (`openNewPrototype`, `EditorView`)
    /// is not run here.
    @Test func aNewPrototypeIsAskedOfTheAppWithThePromptAndThePhoto() async throws {
        let (mac, phone) = try await pair()
        defer { mac.isEnabled = false; phone.unpair() }
        // No window is open, and nothing makes documents: it says so.
        #expect(phone.design.newPrototype("A timer"))
        try await wait("the refusal") { phone.design.problem != nil }
        #expect(!phone.design.isStartingNew)

        var asked: [(String, Data?)] = []
        let launch = PhonePrototypeLaunch(wait: .seconds(600))
        var named: [String?] = []
        mac.makesPrototype = { prompt, picture, model, answer in
            guard launch.begin(answer) else { return }
            asked.append((prompt, picture))
            named.append(model)
        }
        // The Mac's models are the phone's to choose from with no chat yet: said in hello.
        #expect(phone.design.models.isEmpty)
        mac.offersModels = { PhoneDesignRelay.offered([.standard, .opus], starting: .opus) }
        mac.allowsDesign = false
        mac.allowsDesign = true
        try await wait("the models") { phone.design.models.count == 2 }
        #expect(phone.design.models.map(\.id) == [AssistantSession.Model.standard.id, AssistantSession.Model.opus.id])
        #expect(phone.design.model == AssistantSession.Model.opus.id)
        #expect(phone.design.newPrototype("  A timer  ", picture: Data([1, 2, 3]), model: AssistantSession.Model.opus.id))
        try await wait("the request") { asked.count == 1 }
        #expect(asked[0].0 == "A timer" && asked[0].1 == Data([1, 2, 3]))
        #expect(named == [AssistantSession.Model.opus.id])
        // Not answered until its window is open.
        #expect(phone.design.isStartingNew && phone.design.problem == nil && phone.design.newPrototype == nil)

        // Another window coming to the front meanwhile is not the one asked for.
        let other = window("other", on: mac)
        defer { other.relay.stop() }
        front(other, "other", on: mac)
        try await wait("the other prototype") { phone.live?.id == "other" }
        #expect(!phone.design.takeNewPrototype("other"))

        // The window the app opened is sent, and the phone is told it is the one.
        let window = window("new", on: mac)
        defer { window.relay.stop() }
        front(window, "new", on: mac)
        launch.opened(prototype: "new")
        try await wait("the new prototype") { phone.live?.id == "new" && phone.design.newPrototype == "new" }
        #expect(phone.design.takeNewPrototype("new"))
        #expect(!launch.isWaiting)
    }

    @Test func aSecondNewPrototypeIsRefusedWhileTheFirstOpensAndOneThatNeverOpensSaysSo() async throws {
        var answers: [[String?]] = []
        let launch = PhonePrototypeLaunch(wait: .milliseconds(100))
        #expect(launch.begin { answers.append([$0, $1]) })
        // Not lost, and not put in the first one's place: said.
        #expect(!launch.begin { answers.append([$0, $1]) })
        #expect(answers == [[PhonePrototypeLaunch.busy, nil]])
        try await wait("the first to give up") { answers.count == 2 }
        #expect(answers[1] == [PhonePrototypeLaunch.failed, nil])
        // A window that opens late answers nobody, and the next is waited for.
        launch.opened(prototype: "late")
        #expect(answers.count == 2)
        #expect(launch.begin { answers.append([$0, $1]) })
        launch.opened(prototype: "new")
        #expect(answers.last == [nil, "new"])

        // The person's own prompt from the Welcome window is not replaced either.
        WelcomePromptLaunch.shared.clear()
        defer { WelcomePromptLaunch.shared.clear() }
        WelcomePromptLaunch.shared.enqueue(prompt: "Mine", model: .standard)
        var refusal: String?
        PhoneDesignRelay.openNewPrototype(prompt: "The phone's", picture: nil, model: nil) { problem, _ in refusal = problem }
        #expect(refusal == PhonePrototypeLaunch.busy)
        // A model the menu does not offer is not one a phone can name.
        PhoneDesignRelay.openNewPrototype(prompt: "The phone's", picture: nil, model: "nobody's") { problem, _ in refusal = problem }
        #expect(refusal == "That model is not offered on the Mac now.")
        #expect(WelcomePromptLaunch.shared.consume(for: NSObject())?.prompt == "Mine")

        // And the person's own, typed while a phone's waits for its window, takes its
        // place: the phone is told so at once.
        #expect(launch.begin { answers.append([$0, $1]) })
        launch.replaced()
        #expect(answers.last == [PhonePrototypeLaunch.replaced, nil] && !launch.isWaiting)
    }

    @Test func thePhoneChoosesAmongTheModelsTheMacOffers() async throws {
        let (mac, phone) = try await pair()
        defer { mac.isEnabled = false; phone.unpair() }
        let store = DocumentStore()
        let transport = FakeTransport()
        let chats = AssistantChats(store: store, model: .sonnet) { transport }
        let relay = PhoneDesignRelay(chats: chats, prototype: "doc", interval: 0.02, models: { [.sonnet, .opus] }) { [weak mac] in mac?.publish(chat: $0) }
        defer { relay.stop() }
        mac.design(for: "doc") { [weak relay] request, picture, phone in
            guard let relay else { return "The window is gone." }
            return relay.handle(request, picture: picture, from: phone)
        }
        relay.start()
        mac.publish(.init(prototype: "doc", name: "Doc", package: store.package))
        try await wait("the chat") { phone.design.chat(for: "doc") != nil }
        let remembered = AssistantSettings.model()
        defer { AssistantSettings.remember(remembered) }

        let shown = try #require(phone.design.chat(for: "doc"))
        #expect(shown.model == AssistantSession.Model.sonnet.id)
        #expect(shown.models?.map(\.id) == [AssistantSession.Model.sonnet.id, AssistantSession.Model.opus.id])
        #expect(shown.models?.map(\.group) == ["Claude", "Claude"])

        // A chat that has not begun answers with it from now on.
        let first = chats.current
        #expect(phone.design.setModel(AssistantSession.Model.opus.id, for: "doc"))
        try await wait("the model") { phone.design.chat(for: "doc")?.model == AssistantSession.Model.opus.id }
        #expect(chats.current === first && first.model == .opus)

        // Not while it answers: the chat that has begun would be left for a new one.
        await first.send("Make a card")
        try await wait("the answer to begin") { phone.design.chat(for: "doc")?.isWorking == true }
        #expect(phone.design.setModel(AssistantSession.Model.sonnet.id, for: "doc"))
        try await wait("the refusal") { phone.design.problem != nil }
        #expect(first.model == .opus && chats.current === first)

        // Once it has ended, another model is a new chat, which the phone is shown.
        transport.onMessage?(["type": "done"])
        try await wait("the answer to end") { phone.design.chat(for: "doc")?.isWorking == false }
        #expect(phone.design.setModel(AssistantSession.Model.sonnet.id, for: "doc"))
        try await wait("the new chat") { phone.design.chat(for: "doc")?.chat == chats.current.id.uuidString && chats.current !== first }
        #expect(chats.current.model == .sonnet && phone.design.chat(for: "doc")?.entries.isEmpty == true)

        // One the Mac does not offer is not taken from a phone that names it anyway.
        #expect(relay.handle(.init(id: 9, kind: .model, prototype: "doc", model: "openai:made-up"), picture: nil, from: "iPhone") == "That model is not offered on the Mac now.")
    }

    @Test func aPhoneThatCannotDesignIsNeverSentAChat() async throws {
        let (mac, phone) = try await pair(advertisesDesign: false)
        defer { mac.isEnabled = false; phone.unpair() }
        #expect(mac.phones.first?.designs == false)
        let window = window("doc", on: mac)
        defer { window.relay.stop() }
        front(window, "doc", on: mac)
        await window.chats.current.send("From the Mac")
        window.transport.onMessage?(["type": "text", "delta": "Done."])
        window.transport.onMessage?(["type": "done"])
        try await wait("the prototype") { phone.live?.id == "doc" }
        try await Task.sleep(for: .milliseconds(200))
        // A chat would have been a message it cannot read, which ends the connection.
        #expect(phone.link == .connected("Mac") && mac.phones.count == 1)
        #expect(phone.design.chat == nil)
    }

    /// The window says its chat once, when it starts: said before the link or the switch
    /// was on, it is still what a phone is shown when they are.
    @Test func aChatSaidBeforeDesignWasTurnedOnIsShownWhenItIs() async throws {
        let (mac, phone) = try await pair(allowsDesign: false)
        defer { mac.isEnabled = false; phone.unpair() }
        let window = window("doc", on: mac)
        defer { window.relay.stop() }
        front(window, "doc", on: mac)
        try await wait("the prototype") { phone.live?.id == "doc" }
        #expect(phone.design.chat(for: "doc") == nil)

        mac.allowsDesign = true
        try await wait("the chat, with nothing said in it yet") { phone.design.chat(for: "doc")?.entries.isEmpty == true }
    }

    @Test func aPhoneThatConnectsLateIsShownTheChatAsItIs() async throws {
        let (mac, first) = try await pair()
        defer { mac.isEnabled = false; first.unpair() }
        let window = window("doc", on: mac)
        defer { window.relay.stop() }
        front(window, "doc", on: mac)
        await window.chats.current.send("From the Mac")
        try await wait("the first phone's chat") { first.design.chat?.entries.count == 1 }

        let second = PlayerStore(
            keys: MemoryLinkKeyStore(try #require(mac.key)), deviceName: "Second", screen: CGSize(width: 402, height: 874), sendsRequests: false
        )
        defer { second.unpair() }
        second.connect(to: .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: mac.port!)!), name: "Mac")
        try await wait("the second phone's chat") { second.design.chat(for: "doc")?.entries.map(\.text) == ["From the Mac"] }
    }
}

/// What a window's relay makes of its chat, without a link.
@Suite struct PhoneDesignRelayTests {
    private func make(_ store: DocumentStore = DocumentStore()) -> (AssistantChats, FakeTransport) {
        let transport = FakeTransport()
        return (AssistantChats(store: store) { transport }, transport)
    }

    @Test func aChatIsShownInWordsWithWhatCanBeDoneToIt() async throws {
        let (chats, transport) = make()
        let session = chats.current
        #expect(PhoneDesignRelay.snapshot(of: session, prototype: "doc") == DesignChat(
            prototype: "doc", chat: session.id.uuidString, title: "New Chat",
            // The model answering is always said, also when none is offered.
            model: session.model.id,
            models: [.init(id: session.model.id, title: session.model == .standard ? "Default" : session.model.title, group: session.model.provider.name)]
        ))

        await session.send("Make a card")
        transport.onMessage?(["type": "thought", "delta": String(repeating: "think ", count: 200)])
        transport.onMessage?(["type": "tool_call", "id": "call-1", "name": "edit_document", "input": ["operations": AssistantToolboxTests.cardBatch]])
        transport.onMessage?(["type": "text", "delta": "A card."])
        await session.send("And a title")
        let working = PhoneDesignRelay.snapshot(of: session, prototype: "doc")
        #expect(working.isWorking && working.queued == ["And a title"] && working.undo == nil)
        #expect(working.entries.map(\.kind) == [.user, .thought, .action, .assistant])
        // A long thought shows its end.
        #expect(working.entries[1].text.count == PhoneDesignRelay.longestThought + 1 && working.entries[1].text.hasPrefix("…"))
        #expect(working.entries[2].symbol != nil)
        #expect(working.entries.map(\.id) == session.entries.map(\.id.uuidString))

        transport.onMessage?(["type": "tool_call", "id": "q-1", "name": "ask_user", "input": ["questions": [[
            "question": "Which color?", "header": "Color", "multiSelect": true, "options": [["label": "Red"], ["label": "Blue"]],
        ]]]])
        let asking = PhoneDesignRelay.snapshot(of: session, prototype: "doc")
        #expect(asking.entries.last?.kind == .question)
        #expect(asking.question?.id == session.openQuestion?.id.uuidString)
        #expect(asking.question?.items == [.init(question: "Which color?", header: "Color", options: [.init(label: "Red"), .init(label: "Blue")], multiSelect: true)])
    }

    @Test func whatIsAskedIsDoneAsThePersonWouldAtTheMac() async throws {
        let (chats, transport) = make()
        let session = chats.current
        let relay = PhoneDesignRelay(chats: chats, prototype: "doc") { _ in }

        #expect(relay.handle(.init(id: 1, kind: .send, prototype: "doc", text: "Make a card"), picture: nil, from: "iPhone") == nil)
        while transport.sent("user").isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        #expect(session.entries.map(\.text) == ["Make a card"])

        // A question that is not waiting, a change that is not there, a kind not known.
        #expect(relay.handle(.init(id: 2, kind: .answer, prototype: "doc", question: UUID().uuidString, answers: ["Red"]), picture: nil, from: "iPhone") == "That question is no longer waiting.")
        #expect(relay.handle(.init(id: 3, kind: .undo, prototype: "doc", entry: UUID().uuidString), picture: nil, from: "iPhone") == "That change can no longer be undone.")
        #expect(relay.handle(.init(id: 4, kind: .init(rawValue: "teleport"), prototype: "doc"), picture: nil, from: "iPhone")?.contains("does not know") == true)

        #expect(session.isWorking)
        #expect(relay.handle(.init(id: 5, kind: .stop, prototype: "doc"), picture: nil, from: "iPhone") == nil)
        #expect(session.status == "Stopping…" || !session.isWorking)
    }

    /// Stopped and started, or given another id, the chat is still read once a change:
    /// the watch left behind does not answer beside the new one.
    @Test func theChatIsReadOnceAChangeHoweverOftenItWasRetargeted() async throws {
        let (chats, _) = make()
        var reads = 0
        let relay = PhoneDesignRelay(chats: chats, prototype: "a", interval: 0, models: { reads += 1; return [] }) { _ in }
        relay.start()
        defer { relay.stop() }
        for id in ["b", "c", "d", "e"] { relay.retarget(id) }
        relay.stop()
        relay.start()
        try await Task.sleep(for: .milliseconds(50))
        let before = reads
        await chats.current.send("One change, or a few")
        try await Task.sleep(for: .milliseconds(200))
        let once = reads - before
        #expect(once >= 1)

        // The same again with nothing retargeted reads as often: no more for the six watches.
        let (plain, _) = make()
        var plainReads = 0
        let other = PhoneDesignRelay(chats: plain, prototype: "a", interval: 0, models: { plainReads += 1; return [] }) { _ in }
        other.start()
        defer { other.stop() }
        try await Task.sleep(for: .milliseconds(50))
        let plainBefore = plainReads
        await plain.current.send("One change, or a few")
        try await Task.sleep(for: .milliseconds(200))
        // One more at most, for how the changes fell; six watches would be several times it.
        #expect(once <= plainReads - plainBefore + 1)
    }

    /// Several read from one packet reach an idle chat before the first has begun its
    /// answer: one is answered, a few wait, the rest are refused.
    @Test func aBurstIntoAnIdleChatIsHeldToTheSameFew() async throws {
        let (chats, transport) = make()
        let session = chats.current
        let relay = PhoneDesignRelay(chats: chats, prototype: "doc") { _ in }
        #expect(!session.isWorking)
        let answers = (0..<PhoneDesignRelay.mostQueued + 4).map {
            relay.handle(.init(id: $0, kind: .send, prototype: "doc", text: "Burst \($0)"), picture: nil, from: "iPhone")
        }
        #expect(answers.prefix(PhoneDesignRelay.mostQueued + 1).allSatisfy { $0 == nil })
        #expect(answers.suffix(3).allSatisfy { $0?.contains("Too many") == true })
        while transport.sent("user").isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        try await Task.sleep(for: .milliseconds(100))
        // Exactly: one answered, the full few waiting behind it.
        #expect(session.queued.count == PhoneDesignRelay.mostQueued)
        #expect(session.entries.filter { $0.kind == .user }.map(\.text) == ["Burst 0"])
    }

    @Test func onlyAFewMessagesWaitBehindAnAnswer() async throws {
        let (chats, transport) = make()
        let session = chats.current
        let relay = PhoneDesignRelay(chats: chats, prototype: "doc") { _ in }
        #expect(relay.handle(.init(id: 0, kind: .send, prototype: "doc", text: "First"), picture: nil, from: "iPhone") == nil)
        while transport.sent("user").isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        #expect(session.isWorking)
        // All at once, as frames read from one packet are: none has reached the queue yet.
        let answers = (1...PhoneDesignRelay.mostQueued + 2).map {
            relay.handle(.init(id: $0, kind: .send, prototype: "doc", text: "More \($0)"), picture: nil, from: "iPhone")
        }
        #expect(answers.prefix(PhoneDesignRelay.mostQueued).allSatisfy { $0 == nil })
        #expect(answers.suffix(2).allSatisfy { $0?.contains("Too many") == true })
        // In the queue as each was taken, with no wait.
        #expect(session.queued.count == PhoneDesignRelay.mostQueued)
        #expect(relay.handle(.init(id: 99, kind: .send, prototype: "doc", text: "One more"), picture: nil, from: "iPhone")?.contains("Too many") == true)
    }

    @Test func anAnswerStreamingInIsSentAFewTimesNotWithEveryWord() async throws {
        let (chats, transport) = make()
        let session = chats.current
        await session.send("Write a lot")
        var sent: [DesignChat] = []
        let relay = PhoneDesignRelay(chats: chats, prototype: "doc", interval: 0.3) { sent.append($0) }
        relay.start()
        defer { relay.stop() }
        #expect(sent.count == 1)

        var before = sent.count
        for burst in 1...2 {
            for word in 0..<50 { transport.onMessage?(["type": "text", "delta": "\(burst).\(word) "]) }
            // Until the whole of it has gone, however long the main thread is held up.
            while sent.last?.entries.last?.text != session.entries.last?.text { try await Task.sleep(for: .milliseconds(10)) }
            // Fifty changes, a chat or two (one at once, one for what came after it), never
            // fifty: each whole, as it was when it went.
            #expect((1...2).contains(sent.count - before))
            before = sent.count
            try await Task.sleep(for: .milliseconds(350))
        }
        // Nothing changed, nothing sent.
        try await Task.sleep(for: .milliseconds(400))
        #expect(sent.count == before)

        // Stopped, it says no more; and what it is given to show goes under its new id.
        relay.stop()
        transport.onMessage?(["type": "done"])
        try await Task.sleep(for: .milliseconds(100))
        #expect(sent.count == before)
        relay.retarget("moved")
        relay.start()
        #expect(sent.last?.prototype == "moved" && sent.last?.isWorking == false)
    }

    @Test func aPictureFromElsewhereIsReadOnlyIfItIsOneOfASizeAPhoneSends() throws {
        let context = CGContext(
            data: nil, width: 3000, height: 2000, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )!
        let data = try #require(PlayerDesign.jpeg(context.makeImage()!))
        let media = try #require(AssistantMediaLoader.picture(data: data, name: "Photo"))
        #expect(media.name == "Photo" && media.frames.count == 1 && !media.isVideo)
        let read = try #require(NSBitmapImageRep(data: media.frames[0].data))
        #expect(max(read.pixelsWide, read.pixelsHigh) == 1568)
        #expect(AssistantMediaLoader.picture(data: Data("not a picture".utf8), name: "Photo") == nil)
        #expect(AssistantMediaLoader.picture(data: Data(), name: "Photo") == nil)
    }
}
