import CoreGraphics
import Foundation
import ImageIO
import Network
import Testing
import PaperGallery
import PaperLink
import PaperModel
@testable import PaperPlayer

/// Designing from the phone, the phone's side: `PlayerStore.design` against a `FakeMac`
/// over loopback TLS. What it sends, to whom, and what it shows of what comes back.
@Suite(.serialized) struct PlayerDesignTests {
    private func wait(_ what: String, seconds: Double = 30, until done: () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !done() {
            guard Date() < end else {
                Issue.record("Timed out waiting for \(what)")
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    /// A Mac that offers `features`, and a phone connected to it that has heard its hello.
    private func connected(features: [String]? = [LinkMessage.Feature.design], advertisesDesign: Bool = true) async throws -> (FakeMac, PlayerStore) {
        let key = LinkKey.random()
        let mac = FakeMac(key: key)
        mac.features = features
        try await wait("the Mac to listen") { mac.endpoint != nil }
        let phone = PlayerStore(
            keys: MemoryLinkKeyStore(key), deviceName: "Test iPhone", screen: CGSize(width: 402, height: 874),
            sendsRequests: false, advertisesDesign: advertisesDesign
        )
        phone.connect(to: try #require(mac.endpoint), name: "Mac")
        try await wait("the hellos") {
            phone.design.availability != .noMac && mac.heard.contains { if case .hello = $0 { true } else { false } }
        }
        return (mac, phone)
    }

    @Test func aMacThatOffersDesignIsAskedAndOneThatDoesNotIsNot() async throws {
        let (mac, phone) = try await connected()
        defer { mac.stop(); phone.unpair() }
        #expect(phone.design.availability == .ready)
        // The phone said it can, too.
        #expect(mac.heard.contains { if case let .hello(hello) = $0 { hello.offers(LinkMessage.Feature.design) } else { false } })
        #expect(phone.design.send("  Make it blue \n", to: "doc"))
        try await wait("the request") { !mac.requests.isEmpty }
        #expect(mac.requests == [DesignRequest(id: 1, kind: .send, prototype: "doc", text: "Make it blue")])
        #expect(phone.design.sending(to: "doc") == ["Make it blue"])
        #expect(phone.design.sending(to: "other").isEmpty)
        // Nothing to say is not sent.
        #expect(!phone.design.send("   ", to: "doc"))

        // A tango from before designing, or with it turned off: nothing is ever sent, since
        // a message it does not know would end the connection.
        let (old, other) = try await connected(features: nil)
        defer { old.stop(); other.unpair() }
        #expect(other.design.availability == .macWithoutDesign)
        #expect(!other.design.send("Make it blue", to: "doc"))
        #expect(!other.design.newPrototype("A timer"))
        #expect(!other.design.isStartingNew)
        try await Task.sleep(for: .milliseconds(100))
        #expect(old.requests.isEmpty)
        #expect(other.link == .connected("Mac"))
    }

    @Test func anAppFromBeforeDesigningSaysNothingOfItAndIsNotReady() async throws {
        let (mac, phone) = try await connected(advertisesDesign: false)
        defer { mac.stop(); phone.unpair() }
        #expect(mac.heard.contains { if case let .hello(hello) = $0 { !hello.offers(LinkMessage.Feature.design) } else { false } })
        #expect(phone.design.availability == .macWithoutDesign)
    }

    @Test func theMacsChatIsShownAndTakesTheMessageOnItsWay() async throws {
        let (mac, phone) = try await connected()
        defer { mac.stop(); phone.unpair() }
        phone.design.send("Make it blue", to: "doc")
        try await wait("the request") { mac.requests.count == 1 }
        // A chat made before the Mac took the message does not have it: it still shows as
        // on its way.
        mac.send(.chat(.init(prototype: "doc", chat: "c")))
        try await wait("the first chat") { phone.design.chat != nil }
        #expect(phone.design.sending(to: "doc") == ["Make it blue"])

        mac.send(.designAck(request: 1, problem: nil))
        let chat = DesignChat(
            prototype: "doc", chat: "c", entries: [.init(id: "1", kind: .user, text: "Make it blue")], isWorking: true, status: "Thinking…"
        )
        mac.send(.chat(chat))
        try await wait("the chat with the message") { phone.design.chat == chat }
        #expect(phone.design.sending(to: "doc").isEmpty)
        #expect(phone.design.chat(for: "doc") == chat)
        // It is that prototype's chat, not another's.
        #expect(phone.design.chat(for: "other") == nil)
    }

    @Test func whatTheMacWouldNotDoIsSaid() async throws {
        let (mac, phone) = try await connected()
        defer { mac.stop(); phone.unpair() }
        phone.design.send("Make it blue", to: "gone")
        try await wait("the request") { mac.requests.count == 1 }
        mac.send(.designAck(request: 1, problem: "That prototype is no longer open on the Mac."))
        try await wait("the problem") { phone.design.problem != nil }
        #expect(phone.design.problem == "That prototype is no longer open on the Mac.")
        #expect(phone.design.sending(to: "gone").isEmpty)
        // The next thing asked starts clean.
        phone.design.stop("gone")
        #expect(phone.design.problem == nil)
    }

    @Test func stopUndoAndAnswersNameWhatTheMacShowed() async throws {
        let (mac, phone) = try await connected()
        defer { mac.stop(); phone.unpair() }
        // Nothing to undo or answer until the Mac's chat says there is.
        #expect(!phone.design.undo("doc"))
        #expect(!phone.design.answer("doc", ["Sky"]))
        mac.send(.chat(.init(
            prototype: "doc", chat: "c",
            question: .init(id: "q1", items: [.init(question: "Which blue?", options: [.init(label: "Sky"), .init(label: "Navy")])]),
            undo: "e7"
        )))
        try await wait("the chat") { phone.design.chat != nil }
        #expect(phone.design.stop("doc"))
        #expect(phone.design.undo("doc"))
        #expect(phone.design.answer("doc", ["Sky"]))
        try await wait("the requests") { mac.requests.count == 3 }
        #expect(mac.requests == [
            DesignRequest(id: 1, kind: .stop, prototype: "doc"),
            DesignRequest(id: 2, kind: .undo, prototype: "doc", entry: "e7"),
            DesignRequest(id: 3, kind: .answer, prototype: "doc", question: "q1", answers: ["Sky"]),
        ])
        // Not for a prototype the chat is not about.
        #expect(!phone.design.undo("other"))
    }

    /// The Mac's models come with its hello, so there is a choice before there is a chat.
    @Test func aNewPrototypeIsAskedForWithAModelTheMacSaidItOffers() async throws {
        let (mac, phone) = try await connected()
        defer { mac.stop(); phone.unpair() }
        #expect(phone.design.models.isEmpty && phone.design.model == nil)
        mac.models = [.init(id: "default", title: "Default", group: "Claude"), .init(id: "opus", title: "Opus", group: "Claude")]
        mac.helloAgain()
        try await wait("the models") { phone.design.models.count == 2 }
        #expect(phone.design.model == "default")
        #expect(phone.design.newPrototype("A timer", model: "opus"))
        try await wait("the request") { mac.requests.count == 1 }
        #expect(mac.requests == [DesignRequest(id: 1, kind: .newPrototype, text: "A timer", model: "opus")])
        // A Mac that stops offering designing takes its models with it.
        mac.features = nil
        mac.helloAgain()
        try await wait("design taken back") { phone.design.availability == .macWithoutDesign }
        #expect(phone.design.models.isEmpty && phone.design.model == nil)
    }

    @Test func aNewPrototypeAskedForOpensWithItsChatOnce() async throws {
        let (mac, phone) = try await connected()
        defer { mac.stop(); phone.unpair() }
        // One that just arrives is not one that was asked for.
        #expect(!phone.design.takeNewPrototype("new"))
        let photo = try #require(PlayerDesign.jpeg(Self.image(width: 40, height: 30)))
        #expect(phone.design.newPrototype("A timer", picture: photo))
        #expect(phone.design.isStartingNew)
        try await wait("the request") { mac.requests.count == 1 }
        #expect(mac.requests == [DesignRequest(id: 1, kind: .newPrototype, text: "A timer")])
        #expect(mac.payloads == [photo])
        // Asked for one at a time, as the Mac starts them.
        #expect(!phone.design.newPrototype("And another"))
        // Another prototype arriving meanwhile (the Mac changed windows) is not it, before
        // the Mac has said which is or after.
        #expect(!phone.design.takeNewPrototype("other"))
        mac.send(.designAck(request: 1, problem: nil, prototype: "new"))
        try await wait("the Mac to say which it is") { phone.design.newPrototype == "new" }
        #expect(!phone.design.takeNewPrototype("other"))
        #expect(phone.design.isStartingNew)
        try mac.offer(Gallery.item("card")!.package(), prototype: "new", name: "Untitled", revision: 1)
        try await wait("the prototype") { phone.live?.id == "new" }
        #expect(phone.design.takeNewPrototype("new"))
        #expect(!phone.design.takeNewPrototype("new"))
        #expect(!phone.design.isStartingNew && phone.design.newPrototype == nil)

        // One the Mac would not make is not waited for.
        phone.design.newPrototype("Another")
        try await wait("the second request") { mac.requests.count == 2 }
        mac.send(.designAck(request: 2, problem: "tango could not open a new document."))
        try await wait("the problem") { phone.design.problem != nil }
        #expect(!phone.design.isStartingNew)
    }

    @Test func aNewPrototypeThatNeverComesIsNotWaitedForForEver() async throws {
        let (mac, phone) = try await connected()
        defer { mac.stop(); phone.unpair() }
        phone.design.patience = .milliseconds(150)
        // The Mac never answers.
        #expect(phone.design.newPrototype("A timer"))
        #expect(phone.design.isStartingNew)
        try await wait("the wait to end") { !phone.design.isStartingNew }
        #expect(phone.design.problem == "The new prototype did not arrive from your Mac.")

        // The Mac opened it and never sent it.
        #expect(phone.design.newPrototype("A clock"))
        mac.send(.designAck(request: 2, problem: nil, prototype: "new"))
        try await wait("the Mac to say which it is") { phone.design.newPrototype == "new" }
        try await wait("the wait to end") { !phone.design.isStartingNew }
        #expect(phone.design.newPrototype == nil)
        // One that comes after all is played, without its chat.
        #expect(!phone.design.takeNewPrototype("new"))
        // And another can be asked for.
        #expect(phone.design.newPrototype("A watch"))
    }

    @Test func whatIsTooLongToSendSaysSo() async throws {
        let (mac, phone) = try await connected()
        defer { mac.stop(); phone.unpair() }
        #expect(!phone.design.send(String(repeating: "a", count: DesignRequest.longestText + 1), to: "doc"))
        #expect(phone.design.problem?.contains("too long") == true)
        #expect(phone.design.sending(to: "doc").isEmpty)
        // What is sent next clears it.
        #expect(phone.design.send(String(repeating: "a", count: DesignRequest.longestText), to: "doc"))
        #expect(phone.design.problem == nil)
        #expect(!phone.design.send("With a photo", picture: Data(count: DesignRequest.largestPicture + 1), to: "doc"))
        #expect(phone.design.problem?.contains("too large") == true)
        try await wait("the one request") { mac.requests.count == 1 }
    }

    @Test func aModelTheMacOffersCanBeChosen() async throws {
        let (mac, phone) = try await connected()
        defer { mac.stop(); phone.unpair() }
        // Not before the Mac has said which there are.
        #expect(!phone.design.setModel("claude:opus", for: "doc"))
        mac.send(.chat(.init(prototype: "doc", chat: "c", model: "claude:", models: [
            .init(id: "claude:", title: "Default", group: "Claude"), .init(id: "claude:opus", title: "Opus", group: "Claude"),
        ])))
        try await wait("the chat") { phone.design.chat(for: "doc") != nil }
        // Not the one it has, not one it was not offered, not for another prototype.
        #expect(!phone.design.setModel("claude:", for: "doc"))
        #expect(!phone.design.setModel("openai:gpt", for: "doc"))
        #expect(!phone.design.setModel("claude:opus", for: "other"))
        #expect(phone.design.setModel("claude:opus", for: "doc"))
        try await wait("the request") { mac.requests.count == 1 }
        #expect(mac.requests == [DesignRequest(id: 1, kind: .model, prototype: "doc", model: "claude:opus")])
    }

    @Test func turningDesignOffOnTheMacOrLosingItForgetsTheChat() async throws {
        let (mac, phone) = try await connected()
        defer { mac.stop(); phone.unpair() }
        mac.send(.chat(.init(prototype: "doc", chat: "c", entries: [.init(id: "1", kind: .assistant, text: "Done.")])))
        try await wait("the chat") { phone.design.chat != nil }

        // Turned off on the Mac: it says hello again without it, on the same connection.
        mac.features = nil
        mac.helloAgain()
        try await wait("design to go") { phone.design.availability == .macWithoutDesign }
        #expect(phone.design.chat == nil)
        #expect(phone.link == .connected("Mac"))
        // A chat that crossed with that is not shown.
        mac.features = [LinkMessage.Feature.design]
        mac.helloAgain()
        try await wait("design to come back") { phone.design.availability == .ready }

        mac.send(.chat(.init(prototype: "doc", chat: "c")))
        try await wait("the chat again") { phone.design.chat != nil }
        phone.design.send("Hi", to: "doc")
        mac.stop()
        try await wait("the connection to end") { phone.design.availability == .noMac }
        #expect(phone.design.chat == nil)
        #expect(phone.design.sending(to: "doc").isEmpty)
        #expect(!phone.design.send("Hi", to: "doc"))
    }

    // MARK: Pictures

    private static func image(width: Int, height: Int) -> CGImage {
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )!
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()!
    }

    private static func size(of data: Data) -> (Int, Int)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        return (image.width, image.height)
    }

    @Test func aPhotoIsMadeSmallBeforeItIsSent() throws {
        let large = try #require(PlayerDesign.jpeg(Self.image(width: 4000, height: 3000)))
        let sent = try #require(PlayerDesign.picture(from: large))
        let size = try #require(Self.size(of: sent))
        #expect(size == (1568, 1176))
        #expect(sent.count <= DesignRequest.largestPicture)
        // A small one is not made larger.
        let small = try #require(PlayerDesign.jpeg(Self.image(width: 300, height: 200)))
        let kept = try #require(PlayerDesign.picture(from: small))
        let same = try #require(Self.size(of: kept))
        #expect(same == (300, 200))
    }

    @Test func whatIsNotAPictureIsNotSent() {
        #expect(PlayerDesign.picture(from: Data("not a picture".utf8)) == nil)
        #expect(PlayerDesign.picture(from: Data()) == nil)
    }

    @Test func draftsAndPhotosPersistPerPrototypeAndClearOnSendCloseOrDisconnect() async throws {
        let (mac, phone) = try await connected()
        defer { mac.stop(); phone.unpair() }
        let photo = try #require(PlayerDesign.jpeg(Self.image(width: 40, height: 30)))

        try mac.offer(Gallery.item("card")!.package(), prototype: "docA", name: "Card", revision: 1)
        try await wait("docA live") { phone.live?.id == "docA" }

        phone.design.setDraft("Make the hero brighter", for: "docA")
        phone.design.setDraftPhoto(photo, for: "docA")
        phone.design.setDraft("Tighten the list", for: "docB")

        #expect(phone.design.draft(for: "docA") == "Make the hero brighter")
        #expect(phone.design.draftPhoto(for: "docA") == photo)
        #expect(phone.design.draft(for: "docB") == "Tighten the list")

        // Sending clears only that prototype's draft and attached photo.
        #expect(phone.design.send("Make the hero brighter", picture: photo, to: "docA"))
        #expect(phone.design.draft(for: "docA").isEmpty)
        #expect(phone.design.draftPhoto(for: "docA") == nil)
        #expect(phone.design.draft(for: "docB") == "Tighten the list")

        // Replacing or closing the live prototype prunes its draft and attached photo.
        phone.design.setDraft("Draft on docA", for: "docA")
        phone.design.setDraftPhoto(photo, for: "docA")
        try mac.offer(Gallery.item("card")!.package(), prototype: "docB", name: "Other", revision: 1)
        try await wait("docB replaces docA") { phone.live?.id == "docB" }
        #expect(phone.design.draft(for: "docA").isEmpty)
        #expect(phone.design.draftPhoto(for: "docA") == nil)
        #expect(phone.design.draft(for: "docB") == "Tighten the list")

        phone.design.setDraftPhoto(photo, for: "docB")
        mac.send(.close(prototype: "docB"))
        try await wait("docB closed") { phone.live == nil }
        #expect(phone.design.draft(for: "docB").isEmpty)
        #expect(phone.design.draftPhoto(for: "docB") == nil)

        // clearProblem dismisses an active error banner without sending a new request.
        #expect(!phone.design.send(String(repeating: "a", count: DesignRequest.longestText + 1), to: "docC"))
        #expect(phone.design.problem != nil)
        phone.design.clearProblem()
        #expect(phone.design.problem == nil)

        // Disconnecting clears any remaining drafts.
        phone.design.setDraft("Unsent", for: "docC")
        mac.stop()
        try await wait("disconnect") { phone.design.availability == .noMac }
        #expect(phone.design.draft(for: "docC").isEmpty)
    }
}
