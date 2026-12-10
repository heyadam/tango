import AppKit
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

    @Test func linkedPhotoSheetsOpenAndDismissFromEitherDevice() async throws {
        let (mac, phone) = try await pair()
        defer { mac.isEnabled = false; phone.unpair() }
        let store = DocumentStore()
        let template = try #require(ComponentLibrary.template("Photo Picker"))
        let root = try #require(store.insertTemplate(template))
        let patch = try #require(store.viewNode(for: root))
        let multiple = try #require(store.visiblePorts(for: patch).inputs.first { $0.name == "Select Multiple" })
        store.setLiteral(.bool(true), node: patch.id, port: multiple.id)
        mac.publish(.init(prototype: "picker", name: "Picker", package: store.package))
        try await wait("the live picker prototype") { phone.live != nil }
        let mobile = try #require(phone.live?.host.runtime)
        let macHost = PrototypeHost(package: store.package)
        let desktop = macHost.runtime
        let mobileHost = try #require(phone.live?.host)
        let photos = try #require(store.visiblePorts(for: patch).outputs.first { $0.name == "Photos" })
        let output = PortRef(node: patch.id, port: photos.id)
        func makePhoto(_ host: PrototypeHost, width: Int) async throws -> String {
            let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: 8,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            let data = try #require(bitmap.cgImage)
            return try await host.photoPicker.keepLibraryImage(data)
        }
        desktop.onPhotoSelection = { request, names in mac.sendPhotoSelection(request, names: names, prototype: "picker", host: macHost) }
        mac.playPhotoSheet(for: "picker", host: { macHost }) { desktop.receivePhotoSheet($0) }
        desktop.onPhotoSheet = { mac.mirrorPhotoSheet($0, prototype: "picker") }
        for runtime in [desktop, mobile] {
            runtime.previewPhotoSheet = { [weak runtime] request, dark in
                runtime?.photoSheetDidPresent(request, dark: dark)
            }
            runtime.dismissPhotoSheet = { [weak runtime] request in runtime?.finishPickingPhotos(request, names: []) }
            runtime.tick(dt: 0)
        }
        let origin = try #require(store.document.layer(root)).value(.position).pointValue
        let point = Point2(x: origin.x + 40, y: origin.y + 24)
        for (senderHost, receiverHost) in [(macHost, mobileHost), (mobileHost, macHost)] {
            let sender = senderHost.runtime
            let receiver = receiverHost.runtime
            sender.send(.touchDown(point))
            sender.tick(dt: 1 / 60)
            sender.send(.touchUp(point))
            sender.tick(dt: 1 / 60)
            let request = try #require(sender.visiblePhotoSheet)
            try await wait("the paired sheet") { receiver.mirroredPhotoSheet == request }
            #expect(receiver.optionsForPhotoRequest(request).multiple)
            receiver.receivePhotoSheet(.dismiss(request: UUID()))
            #expect(receiver.visiblePhotoSheet == request)
            let names = [try await makePhoto(receiverHost, width: 17), try await makePhoto(receiverHost, width: 31)]
            let previous = sender.outputValue(output)
            let payload = try await receiverHost.photoSelectionPayload(names)
            await #expect(throws: (any Error).self) {
                try await senderHost.receivePhotoSelection(request, payload: payload.dropLast())
            }
            sender.tick(dt: 1 / 60)
            #expect(sender.outputValue(output) == previous)
            receiver.photoSheetDidDismiss(request)
            receiver.finishPickingPhotos(request, names: names)
            try await wait("the originating sheet to close") { sender.visiblePhotoSheet == nil }
            #expect(!sender.isPickingPhoto(request))
            try await wait("both selected images to arrive together") {
                sender.tick(dt: 1 / 60)
                let values = sender.outputValue(output)?.arrayValue ?? []
                return values.count == 2 && sender.outputValue(output) != previous
            }
            let received = try #require(sender.outputValue(output)?.arrayValue.map(\.textValue))
            #expect(received != names)
            #expect(received.map { senderHost.photoPicker.image(named: $0)?.width } == [17, 31])
            sender.receivePhotoSheet(.present(request: UUID(), node: UUID(), multiple: true, dark: false))
            let completed = sender.outputValue(output)
            try await senderHost.receivePhotoSelection(request, payload: payload)
            sender.tick(dt: 1 / 60)
            #expect(sender.outputValue(output) == completed)
        }
    }

    @Test func concurrentPickerOpensKeepTheFirstAndDeliverItsResult() async throws {
        let (mac, phone) = try await pair()
        defer { mac.isEnabled = false; phone.unpair() }
        let package = try #require(Gallery.item("photos")).package()
        mac.publish(.init(prototype: "wall", name: "Photo Wall", package: package))
        try await wait("Photo Wall on the phone") { phone.live != nil && mac.phones.first?.shows != nil }
        let mobile = try #require(phone.live?.host.runtime)
        let desktopHost = PrototypeHost(package: package)
        let desktop = desktopHost.runtime
        mac.playPhotoSheet(for: "wall", host: { desktopHost }) { desktop.receivePhotoSheet($0) }
        desktop.onPhotoSheet = { mac.mirrorPhotoSheet($0, prototype: "wall") }
        desktop.onPhotoSelection = { mac.sendPhotoSelection($0, names: $1, prototype: "wall", host: desktopHost) }
        func tap(_ runtime: Runtime) {
            runtime.previewPhotoSheet = { [weak runtime] in runtime?.photoSheetDidPresent($0, dark: $1) }
            runtime.dismissPhotoSheet = { [weak runtime] in runtime?.finishPickingPhotos($0, names: []) }
            runtime.tick(dt: 0)
            runtime.send(.touchDown(Point2(x: 100, y: 179)))
            runtime.tick(dt: 1 / 60)
            runtime.send(.touchUp(Point2(x: 100, y: 179)))
            runtime.tick(dt: 1 / 60)
        }
        // Both local taps complete before the main actor can receive either link message.
        tap(desktop)
        tap(mobile)
        let first = try #require(desktop.visiblePhotoSheet)
        let competing = try #require(mobile.visiblePhotoSheet)
        #expect(competing != first)
        try await wait("only the competing phone sheet to close") { mobile.visiblePhotoSheet == nil }
        #expect(desktop.visiblePhotoSheet == first && mobile.acceptsPhotoSelection(first))
        let data = try #require(NSImage(systemSymbolName: "photo", accessibilityDescription: nil)?.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let name = try await desktopHost.photoPicker.keepLibraryImage(data)
        desktop.photoSheetDidDismiss(first)
        desktop.finishPickingPhotos(first, names: [name])
        let grid = try #require(package.document.screen.flattened.first { $0.name == "Photo Grid" })
        try await wait("the winner's photo in the phone grid") {
            mobile.tick(dt: 1 / 60)
            return mobile.resolved.find(grid.id)?.children.first?.value(.image).textValue.hasPrefix("library:") == true
        }
    }

    @Test func disconnectDismissesTheOriginatingSheetAndClosedRoutesIgnoreSelections() async throws {
        let (mac, phone) = try await pair()
        defer { mac.isEnabled = false }
        let id = try #require(mac.phones.first?.id)
        let source = DeviceLink.Source(prototype: "wall", name: "Photo Wall", package: try #require(Gallery.item("photos")).package())
        mac.publish(source)
        try await wait("the phone to show the document") { mac.phones.first?.shows != nil }
        var events: [PhotoSheetEvent] = []
        var deliveries = 0
        mac.playPhotoSheet(for: "wall", host: { deliveries += 1; return nil }) { events.append($0) }
        let first = PhotoSheetEvent.present(request: UUID(), node: UUID(), multiple: true, dark: false)
        mac.mirrorPhotoSheet(first, prototype: "wall", from: id)
        let competing = PhotoSheetEvent.present(request: UUID(), node: UUID(), multiple: true, dark: false)
        mac.mirrorPhotoSheet(competing, prototype: "wall")
        #expect(events == [first, .dismiss(request: competing.request)])
        mac.mirrorPhotoSheet(.dismiss(request: first.request), prototype: "wall", from: id)
        let small = Data([1])
        mac.deliverPhotoSelection(UUID(), payload: small, prototype: "wall", from: id)
        mac.deliverPhotoSelection(first.request, payload: Data(count: LinkedPhotoSelection.maxBytes + 1), prototype: "wall", from: id)
        #expect(deliveries == 0)
        mac.deliverPhotoSelection(first.request, payload: small, prototype: "wall", from: id)
        #expect(deliveries == 1)
        mac.mirrorPhotoSheet(competing, prototype: "wall", from: id)
        mac.mirrorPhotoSheet(.dismiss(request: competing.request), prototype: "wall", from: id)
        mac.withdraw(prototype: "wall")
        mac.publish(source)
        mac.deliverPhotoSelection(competing.request, payload: small, prototype: "wall", from: id)
        #expect(deliveries == 1)
        mac.mirrorPhotoSheet(first, prototype: "wall", from: id)
        phone.unpair()
        try await wait("the presenting phone to disconnect") { mac.phones.isEmpty }
        #expect(events.suffix(2) == [first, .dismiss(request: first.request)])
    }

    @Test func onlyACompatiblePhotoHelloNegotiatesPhotoPayloads() {
        let design = DesignRequest.largestPicture
        // The two production limits currently coincide. Use distinct limits to exercise negotiation.
        let photo = design + 1
        var hello = LinkMessage.Hello(kinds: PrototypeHost.kinds, name: "Player")
        #expect(DeviceLink.incomingPayloadLimit(after: nil, photoLimit: photo) == design)
        #expect(DeviceLink.incomingPayloadLimit(after: hello, photoLimit: photo) == design)
        hello.features = [LinkMessage.Feature.photoSelection]
        #expect(DeviceLink.incomingPayloadLimit(after: hello, photoLimit: photo) == photo)
        hello.link += 1
        #expect(DeviceLink.incomingPayloadLimit(after: hello, photoLimit: photo) == design)
    }

    @Test func restartingOrDisconnectingTheSenderRetiresPendingPhotoDelivery() async throws {
        let (mac, phone) = try await pair()
        defer { mac.isEnabled = false }
        let id = try #require(mac.phones.first?.id)
        var source = DeviceLink.Source(prototype: "wall", name: "Photo Wall", package: try #require(Gallery.item("photos")).package())
        mac.publish(source)
        try await wait("Photo Wall before restart") { mac.phones.first?.shows != nil }
        var deliveries = 0
        var events: [PhotoSheetEvent] = []
        mac.playPhotoSheet(for: "wall", host: { deliveries += 1; return nil }) { events.append($0) }
        func open() -> UUID {
            let request = UUID()
            mac.mirrorPhotoSheet(.present(request: request, node: UUID(), multiple: true, dark: false), prototype: "wall", from: id)
            return request
        }
        let interrupted = open()
        source.restartToken += 1
        mac.publish(source)
        #expect(events.last == .dismiss(request: interrupted))
        for disconnect in [false, true] {
            let pending = open()
            mac.mirrorPhotoSheet(.dismiss(request: pending), prototype: "wall", from: id)
            if disconnect {
                phone.unpair()
                try await wait("the sender to disconnect") { mac.phones.isEmpty }
            } else {
                source.restartToken += 1
                mac.publish(source)
            }
            mac.deliverPhotoSelection(pending, payload: Data([1]), prototype: "wall", from: id)
            #expect(deliveries == 0)
        }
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
