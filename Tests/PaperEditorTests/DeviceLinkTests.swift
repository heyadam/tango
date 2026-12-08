import CoreImage
import Foundation
import Network
import Testing
import PaperEngine
import PaperGallery
import PaperHost
import PaperLink
import PaperModel
@testable import PaperPlayer
@testable import PaperEditor

/// The whole path with real sockets on this Mac: the editor's `DeviceLink`, TLS with the
/// key over loopback, the player's `PlayerStore`, and the `Runtime` it runs.
@Suite(.serialized) struct DeviceLinkTests {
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

    private func pair() async throws -> (mac: DeviceLink, phone: PlayerStore) {
        let mac = DeviceLink(keys: MemoryLinkKeyStore(), advertises: false)
        mac.helloWait = 600
        mac.isEnabled = true
        try await wait("the Mac to listen") { mac.port != nil }
        let key = try #require(mac.key)
        let phone = PlayerStore(
            keys: MemoryLinkKeyStore(key), deviceName: "Test iPhone", screen: CGSize(width: 402, height: 874), sendsRequests: false
        )
        phone.connect(to: .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: mac.port!)!), name: "Mac")
        try await wait("the phone to say hello") { mac.phones.count == 1 }
        #expect(mac.phones.first?.name == "Test iPhone")
        #expect(mac.phones.first?.notice == nil)
        return (mac, phone)
    }

    /// The app makes its link at launch. Until the person turns it on, the keychain is not
    /// asked for anything, so a first launch never shows a keychain prompt.
    @Test func theKeyIsNotReadUntilTheLinkIsTurnedOn() async throws {
        final class Counting: LinkKeyStore, @unchecked Sendable {
            let inner = MemoryLinkKeyStore(.random())
            var loads = 0
            func load() -> LinkKey? { loads += 1; return inner.load() }
            func save(_ key: LinkKey?) { inner.save(key) }
        }
        let store = Counting()
        let mac = DeviceLink(keys: store, advertises: false)
        mac.startIfEnabled()
        #expect(store.loads == 0)
        #expect(mac.key == nil)
        mac.isEnabled = true
        #expect(store.loads == 1)
        #expect(mac.key == store.inner.load())
        mac.isEnabled = false
        mac.isEnabled = true
        #expect(store.loads == 1)
        mac.isEnabled = false
    }

    @Test func aPrototypeReachesThePhoneAndEditsFollowWithItsStateKept() async throws {
        let (mac, phone) = try await pair()
        var document = Gallery.item("card")!.make()
        mac.publish(.init(prototype: "doc", name: "Card", package: DocumentPackage(document: document)))
        try await wait("the prototype") { phone.live != nil }
        let host = try #require(phone.live?.host)
        #expect(phone.live?.name == "Card")
        #expect(host.runtime.document == document)

        // The prototype has run a while, with a finger down, when an edit arrives.
        host.send(.touchBegan(id: 0, Point2(x: 200, y: 400)))
        for _ in 0..<30 { host.step(dt: 1.0 / 60) }
        let frames = host.runtime.frameCount
        document.screen.name = "Edited"
        mac.publish(.init(prototype: "doc", name: "Card", package: DocumentPackage(document: document)))
        try await wait("the edit") { host.runtime.document.screen.name == "Edited" }
        // The same host, not a new one, and it did not start over.
        #expect(phone.live?.host === host)
        #expect(host.runtime.frameCount >= frames)
        host.send(.touchEnded(id: 0, Point2(x: 200, y: 400)))
        host.step(dt: 1.0 / 60)

        // Restart on the Mac starts it over on the phone.
        mac.publish(.init(prototype: "doc", name: "Card", package: DocumentPackage(document: document), restartToken: 1))
        try await wait("the restart") { host.runtime.frameCount < frames }
        try await wait("the Mac to hear it was shown") { mac.phones.first?.shows == phone.live?.revision }
        mac.isEnabled = false
    }

    @Test func aDragSendsTheLastDocumentAndNotEveryOneBetween() async throws {
        let (mac, phone) = try await pair()
        let video = Data((0..<200_000).map { UInt8($0 % 253) })
        var document = Gallery.item("card")!.make()
        var crossed = 0
        phone.received = { update, package in
            crossed += 1
            #expect(package.assets["clip.mov"] == video)
        }
        // Sixty documents in a row, as a drag makes them.
        for step in 1...60 {
            document.screen.name = "Step \(step)"
            mac.publish(.init(prototype: "doc", name: "Drag", package: DocumentPackage(document: document, assets: ["clip.mov": video])))
        }
        try await wait("the last step") { phone.live?.host.runtime.document.screen.name == "Step 60" }
        // Far fewer updates than documents: the ones between were never sent.
        #expect(crossed < 60)
        #expect(phone.live?.host.assets["clip.mov"] == video)
        mac.isEnabled = false
    }

    @Test func anotherDocumentReplacesThePrototypeAndAClosedOneGoes() async throws {
        let (mac, phone) = try await pair()
        mac.publish(.init(prototype: "one", name: "One", package: Gallery.item("card")!.package()))
        try await wait("the first") { phone.live?.id == "one" }
        let first = phone.live?.host
        mac.publish(.init(prototype: "two", name: "Two", package: Gallery.item("kit")!.package(), keeps: false))
        try await wait("the second") { phone.live?.id == "two" }
        #expect(phone.live?.host !== first)
        mac.withdraw(prototype: "two")
        try await wait("it to close") { phone.live == nil }
        // It does not come back: nothing of it was left waiting to be sent.
        try await Task.sleep(for: .milliseconds(300))
        #expect(phone.live == nil)
        mac.isEnabled = false
    }

    @Test func thePhonesTiltReachesTheMacAndLetsGoWhenItStops() async throws {
        let (mac, phone) = try await pair()
        mac.publish(.init(prototype: "doc", name: "Card", package: Gallery.item("card")!.package()))
        try await wait("the prototype") { phone.live != nil }
        let host = try #require(phone.live?.host)

        // The player reports a tilt to the patch: the Mac hears it.
        host.onMotion?((pitch: 10, roll: -20, yaw: 5))
        try await wait("the tilt") { mac.phoneMotion != nil }
        #expect(mac.phoneMotion == .init(prototype: "doc", angles: .init(pitch: 10, roll: -20, yaw: 5)))

        // Recentering from the Mac reaches the phone playing it.
        var recentered = 0
        host.onRecenterMotion = { recentered += 1 }
        mac.recenterMotion()
        try await wait("the recenter") { recentered == 1 }

        // Readings closer together than a thirtieth of a second are not all sent.
        let later = ProcessInfo.processInfo.systemUptime + 100
        phone.sendMotion(prototype: "doc", (pitch: 1, roll: 1, yaw: 1), now: later)
        phone.sendMotion(prototype: "doc", (pitch: 2, roll: 2, yaw: 2), now: later + 0.01)
        phone.sendMotion(prototype: "doc", (pitch: 3, roll: 3, yaw: 3), now: later + 0.05)
        try await wait("the third reading") { mac.phoneMotion?.angles?.pitch == 3 }
        // The last reading arrives.
        #expect(mac.phoneMotion?.angles?.roll == 3)

        // Stopping always goes, and the Mac lets go of the Viewer.
        host.onMotion?(nil)
        try await wait("the stop") { mac.phoneMotion == nil }

        // Once the phone stopped, recentering sends nothing: there is no tilt to recenter.
        mac.recenterMotion()
        try await Task.sleep(for: .milliseconds(200))
        #expect(recentered == 1)

        // A tilt for a prototype the Mac is not sending is not followed.
        phone.sendMotion(prototype: "other", (pitch: 4, roll: 4, yaw: 4), now: later + 10)
        try await Task.sleep(for: .milliseconds(200))
        #expect(mac.phoneMotion == nil)

        // The Mac stops sending the prototype while it is tilted: the tilt is let go of,
        // though the phone's own stop may never come.
        host.onMotion?((pitch: 6, roll: 0, yaw: 0))
        try await wait("the tilt before closing") { mac.phoneMotion?.angles?.pitch == 6 }
        mac.withdraw(prototype: "doc")
        #expect(mac.phoneMotion == nil)
        // A late reading for it is not followed.
        try await wait("it to close") { phone.live == nil }
        mac.publish(.init(prototype: "doc", name: "Card", package: Gallery.item("card")!.package()))
        try await wait("the prototype again") { phone.live != nil }
        let reopened = try #require(phone.live?.host)
        mac.publish(.init(prototype: "next", name: "Next", package: Gallery.item("kit")!.package()))
        reopened.onMotion?((pitch: 9, roll: 0, yaw: 0))
        try await Task.sleep(for: .milliseconds(200))
        #expect(mac.phoneMotion == nil)
        try await wait("the next prototype") { phone.live?.id == "next" }
        let host2 = try #require(phone.live?.host)

        // A phone that goes away lets go too.
        host2.onMotion?((pitch: 7, roll: 0, yaw: 0))
        try await wait("the tilt again") { mac.phoneMotion != nil }
        phone.unpair()
        try await wait("the phone to go") { mac.phoneMotion == nil }
        mac.isEnabled = false
    }

    @Test func whatIsDoneOnThePhoneIsPlayedOnTheMac() async throws {
        let (mac, phone) = try await pair()
        var played: [InputEvent] = []
        var screens: [CGSize] = []
        mac.playInput(for: "doc") { event, screen in
            played.append(event)
            screens.append(screen)
        }
        mac.publish(.init(prototype: "doc", name: "Card", package: Gallery.item("card")!.package()))
        try await wait("the prototype") { phone.live != nil }
        let host = try #require(phone.live?.host)
        let finger = { (id: Int) in played.compactMap { event -> Int? in
            if case let .touchBegan(mac, _) = event, PhoneInputs.isPhoneFinger(mac) { return mac - id }
            return nil
        }.first }

        // A finger, a move, a lift, typing: in order, in the prototype's points, the finger
        // with an id of the phone's own.
        host.send(.touchBegan(id: 3, Point2(x: 10, y: 20)))
        host.send(.touchChanged(id: 3, Point2(x: 15, y: 25)))
        host.send(.touchEnded(id: 3, Point2(x: 15, y: 25)))
        host.send(.hover(Point2(x: 1, y: 1)))
        host.send(.text("hi"))
        host.send(.deleteBackward)
        try await wait("the input") { played.count == 5 }
        let base = try #require(finger(3))
        #expect(played == [
            .touchBegan(id: base + 3, Point2(x: 10, y: 20)), .touchChanged(id: base + 3, Point2(x: 15, y: 25)),
            .touchEnded(id: base + 3, Point2(x: 15, y: 25)), .text("hi"), .deleteBackward,
        ])
        #expect(screens.allSatisfy { $0 == host.screenSize })

        // The Mac stops sending the prototype with a finger down: it is let go of there,
        // and the phone's own late release is not played again.
        host.send(.touchBegan(id: 1, Point2(x: 5, y: 5)))
        try await wait("the second finger") { played.count == 6 }
        mac.withdraw(prototype: "doc")
        #expect(played.last == .touchCancelled(id: base + 1))
        try await wait("it to close") { phone.live == nil }
        host.send(.touchCancelled(id: 1))
        try await Task.sleep(for: .milliseconds(200))
        #expect(played.count == 7)

        // A touch that crosses the link as the Mac switches windows is not played in the
        // one left behind.
        mac.publish(.init(prototype: "doc", name: "Card", package: Gallery.item("card")!.package()))
        try await wait("the prototype once more") { phone.live != nil }
        let behind = try #require(phone.live?.host)
        let before = played.count
        mac.publish(.init(prototype: "next", name: "Next", package: Gallery.item("kit")!.package()))
        behind.send(.touchBegan(id: 2, Point2(x: 1, y: 1)))
        try await wait("the next prototype") { phone.live?.id == "next" }
        try await Task.sleep(for: .milliseconds(200))
        #expect(played.count == before)

        // A phone that goes away lets go of what it held.
        mac.publish(.init(prototype: "doc", name: "Card", package: Gallery.item("card")!.package()))
        try await wait("the prototype again") { phone.live?.id == "doc" }
        let again = try #require(phone.live?.host)
        again.send(.keyDown("a"))
        try await wait("the key") { played.count == 8 }
        phone.unpair()
        try await wait("letting go") { played.count == 9 }
        #expect(played.last == .keyUp("a"))
        mac.isEnabled = false
    }

    @Test func aPhoneWithAnotherKeyGetsNothing() async throws {
        let mac = DeviceLink(keys: MemoryLinkKeyStore(), advertises: false)
        mac.isEnabled = true
        try await wait("the Mac to listen") { mac.port != nil }
        mac.publish(.init(prototype: "doc", name: "Secret", package: Gallery.item("card")!.package()))
        let stranger = PlayerStore(
            keys: MemoryLinkKeyStore(.random()), deviceName: "Stranger", screen: .zero, sendsRequests: false
        )
        stranger.connect(to: .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: mac.port!)!), name: "Mac")
        try await wait("the handshake to fail") { stranger.link == .searching }
        #expect(mac.phones.isEmpty)
        #expect(stranger.live == nil)
        mac.isEnabled = false
    }

    @Test func aNewKeyTurnsAwayThePhonesPairedWithTheOld() async throws {
        let (mac, phone) = try await pair()
        let old = mac.key
        mac.newKey()
        #expect(mac.key != old)
        try await wait("the phone to be dropped") { mac.phones.isEmpty && phone.link == .searching }
        // Coming back with the old key, it is turned away.
        try await wait("the Mac to listen again") { mac.port != nil }
        phone.connect(to: .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: mac.port!)!), name: "Mac")
        try await wait("the handshake to fail") { phone.link == .searching }
        #expect(mac.phones.isEmpty)
        mac.isEnabled = false
    }

    @Test func offMeansNothingListensAndNoKeyIsMade() {
        let mac = DeviceLink(keys: MemoryLinkKeyStore(), advertises: false)
        mac.publish(.init(prototype: "doc", name: "Card", package: Gallery.item("card")!.package()))
        #expect(mac.state == .stopped)
        #expect(mac.key == nil)
    }
}

@Suite struct DeviceLinkCodeTests {
    @Test func theCodeAPhoneScansHoldsTheKey() throws {
        let key = LinkKey.random()
        let code = try #require(DeviceLinkPanel.code(for: key.text))
        // Read it back as a camera would, enlarged: a detector wants more than a pixel a module.
        let image = CIImage(cgImage: code).transformed(by: CGAffineTransform(scaleX: 8, y: 8)).samplingNearest()
        let detector = try #require(CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]))
        let read = detector.features(in: image).compactMap { ($0 as? CIQRCodeFeature)?.messageString }
        #expect(read == [key.text])
        #expect(LinkKey(text: read.first ?? "") == key)
    }
}

extension DeviceLinkTests {
    @Test func aConnectionThatNeverSaysHelloIsDropped() async throws {
        let mac = DeviceLink(keys: MemoryLinkKeyStore(), advertises: false)
        mac.helloWait = 0.2
        mac.isEnabled = true
        try await wait("the Mac to listen") { mac.port != nil }
        // It has the key, so the handshake succeeds; then it says nothing.
        let silent = LinkConnection(
            to: .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: mac.port!)!), key: try #require(mac.key)
        )
        var closed = false
        silent.onState = { if case .closed = $0 { closed = true } }
        silent.start()
        try await wait("it to be dropped") { closed }
        #expect(mac.phones.isEmpty)
        mac.isEnabled = false
    }
}
