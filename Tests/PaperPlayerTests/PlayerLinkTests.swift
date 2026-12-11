import Foundation
import Network
import Testing
import PaperEngine
import PaperGallery
import PaperFixtures
import PaperHost
import PaperLink
import PaperModel
@testable import PaperPlayer

/// A Mac that does only what a test asks: listens on loopback with the key, says hello
/// with whatever version it is given, and sends prototypes, damaged if asked.
final class FakeMac {
    let server = LinkServer()
    private(set) var connections: [LinkConnection] = []
    private(set) var heard: [LinkMessage] = []
    /// What came with each message heard that had something with it (a picture).
    private(set) var payloads: [Data] = []
    private(set) var port: UInt16?
    var linkVersion = LinkMessage.version
    /// What its hello says it offers; nil is a tango from before there were features.
    var features: [String]?
    var models: [DesignChat.Model]?
    /// Sends every file with other bytes than its hash says.
    var damagesFiles = false
    private var outbox = LinkOutbox()
    private var hashes = LinkHashes()

    init(key: LinkKey) {
        server.onState = { [weak self] state in
            if case let .listening(port) = state { self?.port = port }
        }
        server.onConnection = { [weak self] connection in
            guard let self else { return connection.close() }
            self.connections.append(connection)
            connection.onState = { [weak self, weak connection] state in
                guard let self, state == .ready else { return }
                connection?.send(.hello(.init(link: self.linkVersion, kinds: PrototypeHost.kinds, name: "Fake Mac", features: self.features, models: self.models, model: self.models?.first?.id)))
            }
            connection.onFrame = { [weak self, weak connection] frame in
                guard let self else { return }
                self.heard.append(frame.message)
                if !frame.payload.isEmpty { self.payloads.append(frame.payload) }
                switch frame.message {
                case let .need(wanted):
                    for blob in self.outbox.blobs(for: wanted) {
                        guard self.damagesFiles, case let .blob(hash: hash) = blob.message else {
                            connection?.send(blob)
                            continue
                        }
                        connection?.send(LinkFrame(.blob(hash: hash), payload: Data("not this".utf8)))
                    }
                case let .applied(_, revision), let .refused(_, revision, _):
                    self.outbox.answered(revision: revision)
                    self.pump()
                default: break
                }
            }
            connection.start()
        }
        server.start(key: key, name: "Fake", advertises: false)
    }

    var endpoint: NWEndpoint? {
        port.flatMap { NWEndpoint.Port(rawValue: $0) }.map { .hostPort(host: .ipv4(.loopback), port: $0) }
    }

    func offer(_ package: DocumentPackage, prototype: String, name: String, revision: Int) throws {
        outbox.offer(try LinkSnapshot.make(of: package, prototype: prototype, name: name, revision: revision, hashes: &hashes))
        pump()
    }

    private func pump() {
        guard let connection = connections.last, let frame = outbox.next() else { return }
        connection.send(frame)
    }

    /// Sends the phone any message, as the Mac would.
    func send(_ message: LinkMessage) {
        connections.last?.send(message)
    }

    /// Says hello again, as the Mac does when what it offers changes.
    func helloAgain() {
        send(.hello(.init(link: linkVersion, kinds: PrototypeHost.kinds, name: "Fake Mac", features: features, models: models, model: models?.first?.id)))
    }

    /// The requests for the assistant the phone has sent, in order.
    var requests: [DesignRequest] {
        heard.compactMap { if case let .design(request) = $0 { request } else { nil } }
    }

    func stop() {
        for connection in connections { connection.close() }
        server.stop()
    }
}

/// `PlayerStore` against a `FakeMac` over loopback TLS: what the phone does when the Mac
/// is another version, sends a damaged file, renames or replaces its prototype.
@Suite(.serialized) struct PlayerLinkTests {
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

    private func start(_ configure: (FakeMac) -> Void = { _ in }) async throws -> (FakeMac, PlayerStore, NWEndpoint) {
        let key = LinkKey.random()
        let mac = FakeMac(key: key)
        configure(mac)
        try await wait("the Mac to listen") { mac.endpoint != nil }
        let phone = PlayerStore(
            keys: MemoryLinkKeyStore(key), deviceName: "Test iPhone", screen: CGSize(width: 402, height: 874), sendsRequests: false
        )
        return (mac, phone, try #require(mac.endpoint))
    }

    @Test func aMacOfAnotherVersionIsNotTriedAgainAndAgain() async throws {
        let (mac, phone, endpoint) = try await start { $0.linkVersion = LinkMessage.version + 1 }
        defer { mac.stop(); phone.unpair() }
        phone.searches = true
        phone.foundChanged([LinkBrowser.Found(name: "Old Mac", endpoint: endpoint)])
        try await wait("the phone to hear the Mac's version") { phone.notice?.contains("different versions") == true }
        try await wait("the connection to end") { phone.link == .searching }
        #expect(phone.incompatible == [endpoint])
        // Before, the phone tried again after 1, 2, 4… seconds, for ever: past the first is enough.
        try await Task.sleep(for: .seconds(1.5))
        #expect(mac.connections.count == 1)
        // The Mac goes away and comes back (updated, perhaps): it is tried once more.
        phone.foundChanged([])
        #expect(phone.incompatible.isEmpty)
        phone.foundChanged([LinkBrowser.Found(name: "Old Mac", endpoint: endpoint)])
        try await wait("the phone to try the Mac again") { mac.connections.count == 2 }
        // A new code is a new start too.
        try await wait("the second try to end") { phone.incompatible == [endpoint] }
        phone.pair(with: LinkKey.random())
        #expect(phone.incompatible.isEmpty)
    }

    @Test func aRecenterReachesOnlyThePrototypeItNames() async throws {
        let (mac, phone, endpoint) = try await start()
        defer { mac.stop(); phone.unpair() }
        phone.connect(to: endpoint, name: "Mac")
        try await wait("the hello") { phone.link == .connected("Mac") && mac.heard.contains { if case .hello = $0 { true } else { false } } }
        try mac.offer(Gallery.item("card")!.package(), prototype: "doc", name: "Card", revision: 1)
        try await wait("the prototype") { phone.live?.id == "doc" }
        let host = try #require(phone.live?.host)
        var recentered = 0
        host.onRecenterMotion = { recentered += 1 }

        // One for a prototype the phone is not showing does nothing. The link keeps the
        // order, so by the time the second arrives the first has been dealt with.
        mac.send(.recenterMotion(prototype: "other"))
        mac.send(.recenterMotion(prototype: "doc"))
        try await wait("the recenter for the live one") { recentered == 1 }
        try await Task.sleep(for: .milliseconds(100))
        #expect(recentered == 1)
    }

    @Test func aDamagedFileIsCalledDamagedAndRefused() async throws {
        let (mac, phone, endpoint) = try await start { $0.damagesFiles = true }
        defer { mac.stop(); phone.unpair() }
        phone.connect(to: endpoint, name: "Mac")
        try await wait("the hello") { phone.link == .connected("Mac") && mac.heard.contains { if case .hello = $0 { true } else { false } } }
        try mac.offer(Gallery.item("video")!.package(), prototype: "doc", name: "Video", revision: 1)
        let reason = "A file arrived damaged."
        try await wait("the refusal") { mac.heard.contains(.refused(prototype: "doc", revision: 1, reason: reason)) }
        #expect(phone.notice == "“Video” was not shown. \(reason)")
        // The Mac saying hello again (designing turned on or off there) leaves it said.
        mac.features = [LinkMessage.Feature.design]
        mac.helloAgain()
        try await wait("the second hello") { phone.design.availability == .ready }
        #expect(phone.notice == "“Video” was not shown. \(reason)")
        #expect(phone.live == nil)
    }

    @Test func aRenameFollowsAndAReplacedPrototypeIsStopped() async throws {
        let (mac, phone, endpoint) = try await start()
        defer { mac.stop(); phone.unpair() }
        phone.connect(to: endpoint, name: "Mac")
        try await wait("the hello") { phone.link == .connected("Mac") }
        let card = Gallery.item("card")!.package()
        try mac.offer(card, prototype: "doc", name: "Card", revision: 1)
        try await wait("the prototype") { phone.live?.id == "doc" }
        let first = try #require(phone.live?.host)
        #expect(phone.liveName(of: first) == "Card")

        // Renamed on the Mac: the same host, the new name, for the player's bar too.
        try mac.offer(card, prototype: "doc", name: "Renamed", revision: 2)
        try await wait("the rename") { phone.live?.name == "Renamed" }
        #expect(phone.live?.host === first)
        #expect(phone.liveName(of: first) == "Renamed")
        #expect(!first.isStopped)

        // Another prototype: the first stops, so its speech, video and requests end.
        try mac.offer(DocumentPackage(document: Fixtures.signIn().document), prototype: "other", name: "Sign In", revision: 3)
        try await wait("the other prototype") { phone.live?.id == "other" }
        #expect(first.isStopped)
        #expect(!first.isOnScreen)
        #expect(phone.liveName(of: first) == nil)
        let second = try #require(phone.live?.host)
        #expect(!second.isStopped)

        // Let go of (the person closed it, or unpaired): stopped too.
        phone.closeLive()
        #expect(second.isStopped)
    }

    @Test func comingBackToTheFrontLeavesAConnectionAndItsBrowserAlone() async throws {
        let (mac, phone, endpoint) = try await start()
        defer { mac.stop(); phone.unpair() }
        phone.connect(to: endpoint, name: "Mac")
        try await wait("the hello") { phone.link == .connected("Mac") }
        phone.searches = true
        phone.resumeSearching()
        phone.resumeSearching()
        // Starting the browser again would forget every Mac it found, for nothing.
        #expect(phone.browserStarts == 0)
        #expect(phone.link == .connected("Mac"))
        #expect(mac.connections.count == 1)
    }

    @Test func theMacIsToldTheWindowSizeAsItIsWhenConnecting() async throws {
        let (mac, phone, endpoint) = try await start()
        defer { mac.stop(); phone.unpair() }
        // The scene sets it from the window's geometry, not from a size taken once at launch.
        phone.screen = CGSize(width: 440, height: 956)
        phone.connect(to: endpoint, name: "Mac")
        try await wait("the phone's hello") {
            mac.heard.contains { if case let .hello(hello) = $0 { hello.width == 440 && hello.height == 956 } else { false } }
        }
    }

    @MainActor
    private final class MotionSleepGate {
        private(set) var sleepCount = 0
        private(set) var cancelledCount = 0
        private var waiting: CheckedContinuation<Void, Never>?
        private var gate: CheckedContinuation<Void, any Error>?

        func sleep(_ duration: Duration) async throws {
            sleepCount += 1
            waiting?.resume()
            waiting = nil
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { cont in
                    gate = cont
                }
            } onCancel: {
                Task { @MainActor in
                    self.cancelledCount += 1
                    self.gate?.resume(throwing: CancellationError())
                    self.gate = nil
                }
            }
        }

        func waitUntilWaiting() async {
            if gate != nil { return }
            await withCheckedContinuation { waiting = $0 }
        }

        func flush() {
            gate?.resume()
            gate = nil
        }
    }

    private func startMotionHarness() async throws -> (
        mac: FakeMac, phone: PlayerStore, gate: MotionSleepGate, motions: @MainActor () -> [LinkMessage.Motion]
    ) {
        let gate = MotionSleepGate()
        let (mac, phone, endpoint) = try await start()
        phone.motionSleep = { try await gate.sleep($0) }
        phone.connect(to: endpoint, name: "Mac")
        try await wait("the hello") { phone.link == .connected("Mac") && mac.heard.contains { if case .hello = $0 { true } else { false } } }
        try mac.offer(Gallery.item("card")!.package(), prototype: "doc", name: "Card", revision: 1)
        try await wait("the prototype") { phone.live?.id == "doc" }
        let motions: @MainActor () -> [LinkMessage.Motion] = {
            mac.heard.compactMap {
                if case let .motion(m) = $0 { return m }
                return nil
            }
        }
        return (mac, phone, gate, motions)
    }

    @Test func throttledMotionCoalescesTrailingAngleAndUpdatesSchedule() async throws {
        let (mac, phone, gate, motions) = try await startMotionHarness()
        defer { mac.stop(); phone.unpair() }

        // First sample sends immediately; second and third inside motionInterval coalesce so
        // only the trailing angle (pitch 25) flushes once released.
        phone.sendMotion(prototype: "doc", (pitch: 10, roll: 0, yaw: 0), now: 100.0)
        try await wait("first motion") { motions().count == 1 }
        phone.sendMotion(prototype: "doc", (pitch: 15, roll: 0, yaw: 0), now: 100.01)
        phone.sendMotion(prototype: "doc", (pitch: 25, roll: 1, yaw: 2), now: 100.02)
        await gate.waitUntilWaiting()
        #expect(motions().count == 1)
        gate.flush()
        try await wait("trailing coalesced motion") { motions().count == 2 }
        #expect(motions()[1].angles?.pitch == 25)
        #expect(motions()[1].angles?.roll == 1)

        // A sample inside the next interval after flush (due ~= 100.0333 -> 100.04) is throttled,
        // whereas one past a full interval after the flushed schedule (100.11) sends immediately.
        phone.sendMotion(prototype: "doc", (pitch: 28, roll: 0, yaw: 0), now: 100.04)
        await gate.waitUntilWaiting()
        #expect(gate.sleepCount == 2)
        gate.flush()
        try await wait("second coalesced flush") { motions().count == 3 }
        #expect(motions()[2].angles?.pitch == 28)

        phone.sendMotion(prototype: "doc", (pitch: 30, roll: 0, yaw: 0), now: 100.11)
        try await wait("immediate window motion") { motions().count == 4 }
        #expect(motions()[3].angles?.pitch == 30)
        #expect(gate.sleepCount == 2)
    }

    @Test func stoppingSensorsCancelsPendingTrailingMotion() async throws {
        let (mac, phone, gate, motions) = try await startMotionHarness()
        defer { mac.stop(); phone.unpair() }

        phone.sendMotion(prototype: "doc", (pitch: 40, roll: 0, yaw: 0), now: 100.0)
        try await wait("first motion") { motions().count == 1 }
        phone.sendMotion(prototype: "doc", (pitch: 45, roll: 0, yaw: 0), now: 100.01)
        await gate.waitUntilWaiting()

        phone.sendMotion(prototype: "doc", nil, now: 100.02)
        try await wait("nil stop motion") { motions().count == 2 && gate.cancelledCount == 1 }
        #expect(motions().last?.angles == nil)
    }

    @Test func nonLivePrototypeNilStopPreservesLivePendingMotion() async throws {
        let (mac, phone, gate, motions) = try await startMotionHarness()
        defer { mac.stop(); phone.unpair() }

        phone.sendMotion(prototype: "doc", (pitch: 50, roll: 0, yaw: 0), now: 100.0)
        try await wait("first motion") { motions().count == 1 }
        phone.sendMotion(prototype: "doc", (pitch: 60, roll: 0, yaw: 0), now: 100.01)
        await gate.waitUntilWaiting()

        phone.sendMotion(prototype: "old", nil, now: 100.015)
        try await wait("nil stop for old prototype") { motions().count == 2 }
        #expect(gate.cancelledCount == 0)
        gate.flush()
        try await wait("flushed live motion") { motions().count == 3 }
        #expect(motions()[1].prototype == "old" && motions()[1].angles == nil)
        #expect(motions()[2].prototype == "doc" && motions()[2].angles?.pitch == 60)
    }

    @Test func closingLivePrototypeCancelsPendingTrailingMotion() async throws {
        let (mac, phone, gate, motions) = try await startMotionHarness()
        defer { mac.stop(); phone.unpair() }

        phone.sendMotion(prototype: "doc", (pitch: 70, roll: 0, yaw: 0), now: 100.0)
        try await wait("live motion before close") { motions().count == 1 }
        phone.sendMotion(prototype: "doc", (pitch: 75, roll: 0, yaw: 0), now: 100.01)
        await gate.waitUntilWaiting()

        phone.closeLive()
        try await wait("pending flush cancelled on closeLive") { gate.cancelledCount == 1 }
        #expect(motions().count == 1)
    }

    @Test func disconnectCancelsPendingTrailingMotion() async throws {
        let (mac, phone, gate, motions) = try await startMotionHarness()
        defer { mac.stop(); phone.unpair() }

        phone.sendMotion(prototype: "doc", (pitch: 80, roll: 0, yaw: 0), now: 100.0)
        try await wait("first motion before disconnect") { motions().count == 1 }
        phone.sendMotion(prototype: "doc", (pitch: 85, roll: 0, yaw: 0), now: 100.01)
        await gate.waitUntilWaiting()

        mac.stop()
        try await wait("disconnect and flush cancel") { phone.link != .connected("Mac") && gate.cancelledCount == 1 }
        #expect(motions().count == 1)
    }
}
