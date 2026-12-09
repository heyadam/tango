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
    private(set) var port: UInt16?
    var linkVersion = LinkMessage.version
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
                connection?.send(.hello(.init(link: self.linkVersion, kinds: PrototypeHost.kinds, name: "Fake Mac")))
            }
            connection.onFrame = { [weak self, weak connection] frame in
                guard let self else { return }
                self.heard.append(frame.message)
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

    @Test func throttledMotionFlushesTrailingAngleAndCancelsOnStopOrDisconnect() async throws {
        let (mac, phone, endpoint) = try await start()
        defer { mac.stop(); phone.unpair() }
        phone.connect(to: endpoint, name: "Mac")
        try await wait("the hello") { phone.link == .connected("Mac") && mac.heard.contains { if case .hello = $0 { true } else { false } } }
        try mac.offer(Gallery.item("card")!.package(), prototype: "doc", name: "Card", revision: 1)
        try await wait("the prototype") { phone.live?.id == "doc" }

        func motions() -> [LinkMessage.Motion] {
            mac.heard.compactMap {
                if case let .motion(m) = $0 { return m }
                return nil
            }
        }

        // First sample sends immediately; second and third inside motionInterval coalesce so
        // only the trailing angle (pitch 25) flushes once the interval passes.
        phone.sendMotion(prototype: "doc", (pitch: 10, roll: 0, yaw: 0), now: 100.0)
        try await wait("first motion") { motions().count == 1 }
        phone.sendMotion(prototype: "doc", (pitch: 15, roll: 0, yaw: 0), now: 100.01)
        phone.sendMotion(prototype: "doc", (pitch: 25, roll: 1, yaw: 2), now: 100.02)
        try await wait("trailing coalesced motion") { motions().count == 2 }
        #expect(motions()[1].angles?.pitch == 25)
        #expect(motions()[1].angles?.roll == 1)

        // Sending nil (sensors stopped) cancels any queued trailing angle instead of sending stale motion after stop.
        phone.sendMotion(prototype: "doc", (pitch: 30, roll: 0, yaw: 0), now: 100.04)
        try await wait("third window motion") { motions().count == 3 }
        phone.sendMotion(prototype: "doc", (pitch: 40, roll: 0, yaw: 0), now: 100.05)
        phone.sendMotion(prototype: "doc", nil, now: 100.055)
        try await wait("nil stop motion") { motions().count == 4 }
        try await Task.sleep(for: .milliseconds(80))
        #expect(motions().count == 4)
        #expect(motions().last?.angles == nil)

        // Closing the prototype also cancels a queued trailing motion.
        phone.sendMotion(prototype: "doc", (pitch: 50, roll: 0, yaw: 0), now: 100.1)
        try await wait("fifth motion") { motions().count == 5 }
        phone.sendMotion(prototype: "doc", (pitch: 60, roll: 0, yaw: 0), now: 100.11)
        // A nil stop from an older non-live prototype must not cancel the live prototype's pending sample.
        phone.sendMotion(prototype: "old", nil, now: 100.112)
        try await wait("nil stop for old prototype and flushed live motion") { motions().count == 7 }
        #expect(motions()[5].prototype == "old" && motions()[5].angles == nil)
        #expect(motions()[6].prototype == "doc" && motions()[6].angles?.pitch == 60)

        // Closing live prototype cancels a queued trailing motion.
        phone.sendMotion(prototype: "doc", (pitch: 70, roll: 0, yaw: 0), now: 100.2)
        try await wait("live motion before close") { motions().count == 8 }
        phone.sendMotion(prototype: "doc", (pitch: 75, roll: 0, yaw: 0), now: 100.21)
        phone.closeLive()
        try await Task.sleep(for: .milliseconds(80))
        #expect(motions().count == 8)

        // Re-open live prototype, queue a throttled reading, and disconnect before flush.
        try mac.offer(Gallery.item("card")!.package(), prototype: "doc", name: "Card", revision: 2)
        try await wait("re-opened prototype") { phone.live?.id == "doc" }
        phone.sendMotion(prototype: "doc", (pitch: 80, roll: 0, yaw: 0), now: 100.3)
        try await wait("ninth motion") { motions().count == 9 }
        phone.sendMotion(prototype: "doc", (pitch: 85, roll: 0, yaw: 0), now: 100.31)
        mac.stop()
        try await wait("disconnect") { phone.link != .connected("Mac") }
        try await Task.sleep(for: .milliseconds(80))
        #expect(motions().count == 9)
    }
}
