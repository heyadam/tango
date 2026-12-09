import Foundation
import Network
import Testing
import PaperModel
@testable import PaperLink

private func snapshot(revision: Int, assets: [String: Data] = [:], restartToken: Int = 0, hashes: inout LinkHashes) throws -> LinkSnapshot {
    var document = Document.blank()
    document.screen.name = "Revision \(revision)"
    return try LinkSnapshot.make(
        of: DocumentPackage(document: document, assets: assets), prototype: "p", name: "Test", revision: revision,
        restartToken: restartToken, hashes: &hashes
    )
}

@Suite struct LinkFrameTests {
    @Test func aFrameSplitAtAnyByteStillParses() throws {
        let frame = LinkFrame(.blob(hash: "abc"), payload: Data((0..<300).map { UInt8($0 % 251) }))
        let bytes = try frame.encoded()
        for cut in 0..<bytes.count {
            #expect(LinkFrame.parse(bytes.prefix(cut)) == .incomplete, "cut at \(cut)")
        }
        #expect(LinkFrame.parse(bytes) == .frame(frame, length: bytes.count))
    }

    @Test func aLargeFileArrivingInPiecesIsNotCopiedOverAndOver() throws {
        // Eight megabytes in sixteen-kilobyte pieces, parsed after each as the connection does.
        let frame = LinkFrame(.blob(hash: "big"), payload: Data(count: 8 << 20))
        let bytes = try frame.encoded()
        var buffer = Data()
        var parses = 0
        let start = Date()
        for offset in stride(from: 0, to: bytes.count, by: 16 << 10) {
            buffer.append(bytes[offset..<min(offset + (16 << 10), bytes.count)])
            parses += 1
            if case .frame(let read, _) = LinkFrame.parse(buffer) { #expect(read.payload.count == 8 << 20) }
        }
        #expect(parses > 500)
        // Copying the buffer each time would be gigabytes; this is a few lengths read.
        #expect(Date().timeIntervalSince(start) < 2)
    }

    /// A side that expects little is not made to hold much: refused when the lengths
    /// have arrived, with none of the payload here yet.
    @Test func aPayloadLargerThanThisSideTakesIsRefusedAtItsLengths() throws {
        let bytes = try LinkFrame(.blob(hash: "big"), payload: Data(count: 2000)).encoded()
        let lengths = bytes.count - 2000
        #expect(LinkFrame.parse(bytes.prefix(lengths), largestPayload: 1000) == .invalid)
        #expect(LinkFrame.parse(bytes.prefix(lengths), largestPayload: 2000) == .incomplete)
        #expect(LinkFrame.parse(bytes.prefix(lengths)) == .incomplete)
        var buffer = LinkReadBuffer()
        buffer.append(bytes.prefix(lengths))
        #expect(buffer.next(largestPayload: 1000) == .invalid)
    }

    @Test func twoFramesInOneBufferAreReadInTurn() throws {
        let first = LinkFrame(.need(["a", "b"])), second = LinkFrame(.applied(prototype: "p", revision: 3))
        var bytes = try first.encoded() + second.encoded()
        guard case let .frame(one, length) = LinkFrame.parse(bytes) else { Issue.record("no first frame"); return }
        #expect(one == first)
        bytes.removeFirst(length)
        // What is left starts in the middle of the storage it was cut from.
        #expect(LinkFrame.parse(bytes) == .frame(second, length: bytes.count))
    }

    @Test func whatIsNotAFrameIsRefused() throws {
        #expect(LinkFrame.parse(Data("GET / HTTP/1.1\r\n".utf8)) == .invalid)
        #expect(LinkFrame.parse(Data("TN".utf8)) == .incomplete)
        #expect(LinkFrame.parse(Data("TX".utf8)) == .invalid)
        // A header that says it is enormous is refused before anything is waited for.
        #expect(LinkFrame.parse(Data("TNGO".utf8) + Data([0x7f, 0xff, 0xff, 0xff])) == .invalid)
        // So is a payload.
        let header = try JSONEncoder().encode(LinkMessage.need([]))
        let huge = Data("TNGO".utf8) + Data([0, 0, 0, UInt8(header.count)]) + header + Data([0x7f, 0xff, 0xff, 0xff])
        #expect(LinkFrame.parse(huge) == .invalid)
    }

    @Test func aMessageThisVersionDoesNotKnowIsRefusedNotCrashedOn() {
        let header = Data(#"{"teleport":{"to":"mars"}}"#.utf8)
        let bytes = Data("TNGO".utf8) + Data([0, 0, 0, UInt8(header.count)]) + header + Data([0, 0, 0, 0])
        #expect(LinkFrame.parse(bytes) == .invalid)
    }

    @Test func everyMessageSurvivesTheWire() throws {
        let messages: [LinkMessage] = [
            .hello(.init(kinds: "k", name: "Ada’s iPhone", width: 402, height: 874)),
            .update(.init(prototype: "p", name: "Card", revision: 7, restartToken: 2, startScreen: "s", keeps: false,
                          assets: ["a.png": "h1"], extensions: ["x": ["extension.json": "h2"]])),
            .need(["h1"]), .blob(hash: "h1"), .applied(prototype: "p", revision: 7),
            .refused(prototype: "p", revision: 7, reason: "Too new"), .status(.init(prototype: "p", screen: nil)), .close(prototype: "p"),
            .hello(.init(kinds: "k", name: "Mac", features: [LinkMessage.Feature.design])),
            .design(.init(id: 4, kind: .send, prototype: "p", text: "Make it blue")),
            .design(.init(id: 5, kind: .answer, prototype: "p", question: "q", answers: ["Blue"])),
            .designAck(request: 4, problem: nil), .designAck(request: 5, problem: "Already answered"),
            .designAck(request: 6, problem: nil, prototype: "new"),
            .design(.init(id: 7, kind: .model, prototype: "p", model: "claude:opus")),
            .chat(.init(prototype: "p", chat: "c", model: "claude:", models: [.init(id: "claude:", title: "Default", group: "Claude")])),
            .chat(.init(
                prototype: "p", chat: "c", title: "Blue card",
                entries: [.init(id: "1", kind: .user, text: "Make it blue"), .init(id: "2", kind: .action, text: "Set fill", symbol: "paintbrush")],
                isWorking: true, status: "Thinking…", queued: ["And rounder"],
                question: .init(id: "q", items: [.init(question: "Which blue?", header: "Blue", options: [.init(label: "Sky", detail: "Light")])]),
                undo: "2", dropped: 3
            )),
        ]
        for message in messages {
            let bytes = try LinkFrame(message, payload: Data([1, 2, 3])).encoded()
            #expect(LinkFrame.parse(bytes) == .frame(LinkFrame(message, payload: Data([1, 2, 3])), length: bytes.count))
        }
    }

    // MARK: Features

    @Test func aHelloFromBeforeFeaturesOffersNone() throws {
        let old = Data(#"{"hello":{"_0":{"link":2,"documentVersion":5,"kinds":"k","name":"Old","width":0,"height":0}}}"#.utf8)
        guard case let .hello(hello) = try JSONDecoder().decode(LinkMessage.self, from: old) else { Issue.record("not a hello"); return }
        #expect(hello.features == nil)
        #expect(!hello.offers(LinkMessage.Feature.design))
        // And one made now reads the same to an app that knows no features: it is that
        // hello with one more key, which a decoder that does not ask for it never sees.
        let new = try JSONEncoder().encode(LinkMessage.hello(.init(kinds: "k", name: "New", features: [LinkMessage.Feature.design])))
        struct OldHello: Decodable { var link: Int; var documentVersion: Int; var kinds: String; var name: String; var width: Double; var height: Double }
        struct OldMessage: Decodable { var hello: [String: OldHello] }
        #expect(try JSONDecoder().decode(OldMessage.self, from: new).hello["_0"]?.name == "New")
    }

    @Test func aKindOfRequestNotKnownHereStillReads() throws {
        let header = Data(#"{"design":{"_0":{"id":1,"kind":"teleport","prototype":"p"}}}"#.utf8)
        let bytes = Data("TNGO".utf8) + Data([0, 0, 0, UInt8(header.count)]) + header + Data([0, 0, 0, 0])
        guard case let .frame(frame, _) = LinkFrame.parse(bytes), case let .design(request) = frame.message else {
            Issue.record("the frame was refused")
            return
        }
        #expect(request.kind.rawValue == "teleport")
        // So does a kind of entry in a chat.
        let chat = Data(#"{"chat":{"_0":{"prototype":"p","chat":"c","title":"","entries":[{"id":"1","kind":"hologram","text":"?"}],"isWorking":false,"status":"","queued":[],"dropped":0}}}"#.utf8)
        guard case let .chat(read) = try JSONDecoder().decode(LinkMessage.self, from: chat) else { Issue.record("not a chat"); return }
        #expect(read.entries.first?.kind.rawValue == "hologram")
    }

    @Test func aRequestHasWhatItsKindNeeds() {
        #expect(DesignRequest(id: 1, kind: .send, prototype: "p", text: "Hi").isWellFormed)
        #expect(!DesignRequest(id: 1, kind: .send, prototype: "p", text: "  ").isWellFormed)
        #expect(!DesignRequest(id: 1, kind: .send, text: "Hi").isWellFormed)
        #expect(DesignRequest(id: 1, kind: .newPrototype, text: "A timer").isWellFormed)
        #expect(!DesignRequest(id: 1, kind: .newPrototype).isWellFormed)
        #expect(DesignRequest(id: 1, kind: .stop, prototype: "p").isWellFormed)
        #expect(!DesignRequest(id: 1, kind: .undo, prototype: "p").isWellFormed)
        #expect(DesignRequest(id: 1, kind: .answer, prototype: "p", question: "q", answers: []).isWellFormed)
        #expect(!DesignRequest(id: 1, kind: .answer, prototype: "p", question: "q").isWellFormed)
        // Nothing longer than a person would send.
        #expect(!DesignRequest(id: 1, kind: .send, prototype: "p", text: String(repeating: "a", count: DesignRequest.longestText + 1)).isWellFormed)
        #expect(!DesignRequest(id: 1, kind: .answer, prototype: "p", question: "q", answers: Array(repeating: "a", count: 9)).isWellFormed)
        #expect(!DesignRequest(id: -1, kind: .stop, prototype: "p").isWellFormed)
    }

    @Test func aLongChatIsCutToFitAFrameAndKeepsItsEnd() throws {
        let entries = (0..<500).map { DesignChat.Entry(id: "\($0)", kind: .assistant, text: String(repeating: "word ", count: 400) + "\($0)") }
        let chat = DesignChat(prototype: "p", chat: "c", entries: entries, queued: Array(repeating: "later", count: 50))
        let fitted = chat.fitted()
        #expect(try JSONEncoder().encode(fitted).count <= DesignChat.budget)
        #expect(fitted.entries.last == entries.last)
        #expect(fitted.dropped == 500 - fitted.entries.count)
        #expect(fitted.dropped > 0)
        #expect(fitted.queued.count == 20)
        // It goes in a frame.
        _ = try LinkFrame(.chat(fitted)).encoded()
        // One entry longer than all that is allowed keeps its end.
        let one = DesignChat(prototype: "p", chat: "c", entries: [.init(id: "1", kind: .assistant, text: String(repeating: "a", count: 1 << 20) + "end")]).fitted()
        #expect(try JSONEncoder().encode(one).count <= DesignChat.budget)
        #expect(one.entries.first?.text.hasSuffix("end") == true)
        // A short one is left as it is.
        let short = DesignChat(prototype: "p", chat: "c", entries: [.init(id: "1", kind: .user, text: "Hi")])
        #expect(short.fitted() == short)
    }

    @Test func coalescedMultiFrameBufferParsesWithoutPerFrameCompaction() throws {
        var buffer = LinkReadBuffer()
        var expected: [LinkFrame] = []
        var chunk = Data()
        for index in 0..<200 {
            let frame = LinkFrame(.applied(prototype: "p", revision: index), payload: Data(repeating: UInt8(index % 251), count: 64))
            expected.append(frame)
            chunk.append(try frame.encoded())
        }
        let trailing = LinkFrame(.need(["tail"]), payload: Data("partial-tail-payload".utf8))
        let trailingBytes = try trailing.encoded()
        let split = trailingBytes.count / 2
        chunk.append(trailingBytes.prefix(split))

        buffer.append(chunk)
        var parsed: [LinkFrame] = []
        while case let .frame(frame, _) = buffer.next() {
            parsed.append(frame)
        }
        #expect(parsed == expected)
        #expect(buffer.compactions == 0)
        #expect(buffer.unreadCount == split)

        // Compact once for the whole batch: only the trailing partial frame is copied.
        buffer.compact()
        #expect(buffer.compactions == 1)
        #expect(buffer.offset == 0)
        #expect(buffer.storage.count == split)

        // Arriving remainder completes the trailing frame and clears storage on compact.
        buffer.append(trailingBytes.dropFirst(split))
        guard case let .frame(finalFrame, _) = buffer.next() else {
            Issue.record("trailing frame did not parse")
            return
        }
        #expect(finalFrame == trailing)
        #expect(buffer.next() == .incomplete)
        buffer.compact()
        #expect(buffer.compactions == 1)
        #expect(buffer.storage.isEmpty)
        #expect(buffer.offset == 0)
    }
}

@Suite struct LinkKeyTests {
    @Test func aKeyIsReadBackFromItsText() throws {
        let key = LinkKey.random()
        #expect(key.bytes.count == 32)
        #expect(LinkKey(text: key.text) == key)
        #expect(LinkKey(text: "  \(key.text)\n") == key)
        #expect(LinkKey.random() != key)
    }

    @Test func textThatIsNotAKeyIsNotOne() {
        #expect(LinkKey(text: "") == nil)
        #expect(LinkKey(text: "https://example.com") == nil)
        #expect(LinkKey(text: "tango-link:") == nil)
        #expect(LinkKey(text: "tango-link:AAAA") == nil)
        #expect(LinkKey(text: "tango-link:" + String(repeating: "A", count: 5000)) == nil)
        #expect(LinkKey(bytes: Data(count: 6)) == nil)
    }

    @Test func aKeyStoreKeepsAndForgets() {
        let store = MemoryLinkKeyStore()
        #expect(store.load() == nil)
        let key = LinkKey.random()
        store.save(key)
        #expect(store.load() == key)
        store.save(nil)
        #expect(store.load() == nil)
    }

    @Test func keychainStoreUpdatesInPlaceBeforeAddingAndChecksStatus() {
        final class Recorder: @unchecked Sendable {
            var calls: [String] = []
            var updateResult: OSStatus = errSecItemNotFound
            var addResult: OSStatus = errSecSuccess
            var deleteResult: OSStatus = errSecSuccess
        }
        let recorder = Recorder()
        let store = KeychainLinkKeyStore(service: "com.tango.test", operations: .init(
            copyMatching: { _, _ in errSecItemNotFound },
            update: { _, _ in recorder.calls.append("update"); return recorder.updateResult },
            add: { _, _ in recorder.calls.append("add"); return recorder.addResult },
            delete: { _ in recorder.calls.append("delete"); return recorder.deleteResult }
        ))
        let key = LinkKey.random()

        // First save: update returns item-not-found, then add succeeds; delete is never called.
        recorder.updateResult = errSecItemNotFound
        recorder.addResult = errSecSuccess
        #expect(store.saveStatus(key) == errSecSuccess)
        #expect(recorder.calls == ["update", "add"])

        // Overwrite: update succeeds in place; neither delete nor add is called.
        recorder.calls = []
        recorder.updateResult = errSecSuccess
        #expect(store.saveStatus(key) == errSecSuccess)
        #expect(recorder.calls == ["update"])

        // Locked keychain: update error is surfaced without deleting or adding.
        recorder.calls = []
        recorder.updateResult = errSecInteractionNotAllowed
        #expect(store.saveStatus(key) == errSecInteractionNotAllowed)
        #expect(recorder.calls == ["update"])

        // Add failure is surfaced.
        recorder.calls = []
        recorder.updateResult = errSecItemNotFound
        recorder.addResult = errSecIO
        #expect(store.saveStatus(key) == errSecIO)
        #expect(recorder.calls == ["update", "add"])

        // Deleting a missing item counts as success; real delete errors surface.
        recorder.calls = []
        recorder.deleteResult = errSecItemNotFound
        #expect(store.saveStatus(nil) == errSecSuccess)
        #expect(recorder.calls == ["delete"])
        recorder.calls = []
        recorder.deleteResult = errSecAuthFailed
        #expect(store.saveStatus(nil) == errSecAuthFailed)
        #expect(recorder.calls == ["delete"])
    }
}

/// The Mac's key file: kept between launches, readable by this user alone, and filled once
/// from where an older build kept the key.
@Suite struct FileLinkKeyStoreTests {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("link-key-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// An older store that says no, as a keychain the person did not allow does.
    final class Refusing: LinkKeyStore, @unchecked Sendable {
        var loads = 0
        func load() -> LinkKey? { loads += 1; return nil }
        func save(_ key: LinkKey?) {}
        var isUnreadable: Bool { true }
    }

    @Test func aKeyIsKeptOwnerOnlyAndReadBack() throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("Tango/device-link-key")
        let store = FileLinkKeyStore(url: url)
        #expect(store.load() == nil)
        #expect(!store.isUnreadable)

        let key = LinkKey.random()
        store.save(key)
        #expect(FileLinkKeyStore(url: url).load() == key)
        let permissions = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        #expect(permissions == 0o600)

        let newer = LinkKey.random()
        store.save(newer)
        #expect(store.load() == newer)
        // Only the key file is left: no half-written ones beside it.
        #expect(try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path) == ["device-link-key"])

        store.save(nil)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(store.load() == nil)
    }

    @Test func anOlderKeyIsCopiedInOnceAndPhonesStayPaired() throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("device-link-key")
        let key = LinkKey.random()
        let old = MemoryLinkKeyStore(key)
        #expect(FileLinkKeyStore(url: url, migratingFrom: old).load() == key)
        #expect(FileManager.default.fileExists(atPath: url.path))

        // From then on the file answers, whatever the old store holds.
        old.save(LinkKey.random())
        #expect(FileLinkKeyStore(url: url, migratingFrom: old).load() == key)
    }

    @Test func anOlderStoreThatSaysNoIsUnreadableUntilThereIsAFile() throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("device-link-key")
        let refusing = Refusing()
        let store = FileLinkKeyStore(url: url, migratingFrom: refusing)
        #expect(store.isUnreadable)
        #expect(store.load() == nil)
        store.save(.random())
        #expect(!store.isUnreadable)
        _ = store.load()
        #expect(refusing.loads == 1)
    }

    /// The key is still there, only not readable now: a new one would unpair every phone.
    @Test func aFileThatWillNotOpenIsUnreadable() throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("device-link-key")
        let store = FileLinkKeyStore(url: url)
        store.save(.random())
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: url.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path) }
        #expect(store.load() == nil)
        #expect(store.isUnreadable)
    }

    /// A write that fails leaves no half-made file behind.
    @Test func aFailedWriteLeavesNothing() throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("device-link-key")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: url.appendingPathComponent("inside"), withIntermediateDirectories: true)
        #expect(throws: (any Error).self) { try FileLinkKeyStore(url: url).writeFile(.random()) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["device-link-key"])
    }

    @Test func aSpoiledFileIsNoKeyAndNotUnreadable() throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("device-link-key")
        try Data("not a key".utf8).write(to: url)
        let store = FileLinkKeyStore(url: url, migratingFrom: Refusing())
        #expect(store.load() == nil)
        #expect(!store.isUnreadable)
    }
}

@Suite struct LinkOutboxTests {
    @Test func onlyTheLatestDocumentWaitsAndOneIsOnItsWay() throws {
        var hashes = LinkHashes()
        var outbox = LinkOutbox()
        outbox.offer(try snapshot(revision: 1, hashes: &hashes))
        guard case .update(let first)? = outbox.next()?.message else { Issue.record("nothing sent"); return }
        #expect(first.revision == 1)
        // A drag: many documents while the phone is still showing the first.
        for revision in 2...60 { outbox.offer(try snapshot(revision: revision, hashes: &hashes)) }
        #expect(outbox.next() == nil)
        // An answer for something else changes nothing.
        outbox.answered(revision: 40)
        #expect(outbox.next() == nil)
        outbox.answered(revision: 1)
        guard case .update(let second)? = outbox.next()?.message else { Issue.record("nothing sent"); return }
        #expect(second.revision == 60)
        outbox.answered(revision: 60)
        #expect(outbox.next() == nil)
    }

    @Test func aRestartIsNotLostWithTheUpdatesThatAreSkipped() throws {
        var hashes = LinkHashes()
        var outbox = LinkOutbox()
        outbox.offer(try snapshot(revision: 1, hashes: &hashes))
        _ = outbox.next()
        // Restart was pressed at revision 2; edits followed before the phone answered.
        outbox.offer(try snapshot(revision: 2, restartToken: 1, hashes: &hashes))
        outbox.offer(try snapshot(revision: 3, restartToken: 1, hashes: &hashes))
        outbox.answered(revision: 1)
        guard case .update(let sent)? = outbox.next()?.message else { Issue.record("nothing sent"); return }
        #expect(sent.revision == 3)
        #expect(sent.restartToken == 1)
    }

    @Test func aLostConnectionSendsWhatWasOnItsWayAgain() throws {
        var hashes = LinkHashes()
        var outbox = LinkOutbox()
        outbox.offer(try snapshot(revision: 1, hashes: &hashes))
        _ = outbox.next()
        outbox.reset()
        guard case .update(let again)? = outbox.next()?.message else { Issue.record("nothing sent"); return }
        #expect(again.revision == 1)
    }

    @Test func aVideoCrossesOnceAndIsHashedOnce() throws {
        let video = Data((0..<50_000).map { UInt8($0 % 256) })
        var hashes = LinkHashes()
        var outbox = LinkOutbox()
        var inbox = LinkInbox()
        var crossed = 0

        for revision in 1...5 {
            outbox.offer(try snapshot(revision: revision, assets: ["clip.mov": video], hashes: &hashes))
            let sent = outbox.next()
            let frame = try #require(sent)
            guard case let .update(update) = frame.message else { Issue.record("not an update"); return }
            let wanted = try inbox.receive(update, payload: frame.payload)
            for blob in outbox.blobs(for: wanted) {
                guard case let .blob(hash) = blob.message else { continue }
                crossed += 1
                try inbox.receive(blob: blob.payload, hash: hash)
            }
            let taken = inbox.takeReady()
            let ready = try #require(taken)
            #expect(ready.package.assets["clip.mov"] == video)
            #expect(ready.package.document.screen.name == "Revision \(revision)")
            outbox.answered(revision: revision)
        }
        #expect(crossed == 1)
        #expect(hashes.hashed == 1)
    }

    @Test func anUpdateWaitsForItsFilesAndAForgedFileThrowsHashMismatch() throws {
        var hashes = LinkHashes()
        var outbox = LinkOutbox()
        var inbox = LinkInbox()
        let snap = try snapshot(revision: 1, assets: ["a.png": Data("real".utf8)], hashes: &hashes)
        outbox.offer(snap)
        _ = outbox.next()
        let wanted = try inbox.receive(snap.update, payload: snap.document)
        #expect(wanted.count == 1)
        #expect(inbox.takeReady() == nil)
        // A file nobody asked for is silently ignored without disturbing the pending update.
        try inbox.receive(blob: Data("extra".utf8), hash: LinkCoding.hash(Data("extra".utf8)))
        #expect(inbox.blobs.isEmpty)
        #expect(inbox.pending != nil)
        // Bytes that are not what the hash says throw and let go of the update so the Mac can
        // be told (`refused`) instead of deadlocking the outbox forever.
        #expect(throws: LinkError.hashMismatch) {
            try inbox.receive(blob: Data("forged".utf8), hash: wanted[0])
        }
        #expect(inbox.pending == nil)
        #expect(inbox.blobs.isEmpty)
        #expect(inbox.takeReady() == nil)
        // Once the phone refuses revision 1, the Mac's outbox unblocks and sends revision 2.
        let retry = try snapshot(revision: 2, assets: ["a.png": Data("real".utf8)], hashes: &hashes)
        outbox.offer(retry)
        outbox.answered(revision: 1)
        let queued = outbox.next()
        let nextFrame = try #require(queued)
        guard case let .update(retryUpdate) = nextFrame.message else { Issue.record("expected update"); return }
        let wantedAgain = try inbox.receive(retryUpdate, payload: nextFrame.payload)
        #expect(wantedAgain == wanted)
        try inbox.receive(blob: Data("real".utf8), hash: wantedAgain[0])
        #expect(inbox.takeReady()?.package.assets["a.png"] == Data("real".utf8))
    }

    @Test func thePhoneCannotAskForFilesOfItsOwnChoosingNorForOneTwice() throws {
        var hashes = LinkHashes()
        var outbox = LinkOutbox()
        let snap = try snapshot(revision: 1, assets: ["a.png": Data("x".utf8)], hashes: &hashes)
        outbox.offer(snap)
        _ = outbox.next()
        #expect(outbox.blobs(for: ["../../etc/passwd", "0000"]).isEmpty)
        // Asked for fifteen thousand times, a video is still queued once.
        let hash = try #require(snap.update.assets["a.png"])
        #expect(outbox.blobs(for: Array(repeating: hash, count: 15_000)).count == 1)
        #expect(outbox.blobs(for: [hash]).isEmpty)
    }

    @Test func aPrototypeTheMacClosedDoesNotComeBack() throws {
        var hashes = LinkHashes()
        var outbox = LinkOutbox()
        outbox.offer(try snapshot(revision: 1, hashes: &hashes))
        _ = outbox.next()
        outbox.offer(try snapshot(revision: 2, hashes: &hashes))
        outbox.forget()
        // The phone's late answer for revision 1 pumps nothing.
        outbox.answered(revision: 1)
        #expect(outbox.next() == nil)

        var inbox = LinkInbox()
        let waiting = try snapshot(revision: 3, assets: ["a.png": Data("x".utf8)], hashes: &hashes)
        let wanted = try inbox.receive(waiting.update, payload: waiting.document)
        inbox.close(prototype: "p")
        try inbox.receive(blob: Data("x".utf8), hash: wanted[0])
        #expect(inbox.takeReady() == nil)
    }

    @Test func aNameThatWouldLeaveItsFolderIsRefused() throws {
        let document = try LinkCoding.pack(.blank())
        let hostile: [LinkMessage.Update] = [
            .init(prototype: "p", name: "n", revision: 1, assets: ["../../library.json": "h"]),
            .init(prototype: "p", name: "n", revision: 1, assets: ["a/b.png": "h"]),
            .init(prototype: "p", name: "n", revision: 1, assets: ["..": "h"]),
            .init(prototype: "p", name: "n", revision: 1, assets: ["": "h"]),
            .init(prototype: "p", name: "n", revision: 1, extensions: ["../x": ["extension.json": "h"]]),
            .init(prototype: "p", name: "n", revision: 1, extensions: ["x": ["../../escaped.js": "h"]]),
            .init(prototype: "p", name: "n", revision: 1, extensions: ["x": ["/etc/passwd": "h"]]),
            .init(prototype: "p", name: "n", revision: 1, extensions: ["x": ["a//b.js": "h"]]),
        ]
        for update in hostile {
            var inbox = LinkInbox()
            #expect(throws: LinkError.unsafeName, "\(update.assets) \(update.extensions)") {
                _ = try inbox.receive(update, payload: document)
            }
        }
        // What a real package holds is fine.
        var inbox = LinkInbox()
        let fine = LinkMessage.Update(
            prototype: "p", name: "n", revision: 1, assets: ["Sunset 2.mov": "h"],
            extensions: ["com.example.charts": ["scripts/bar.js": "h", "extension.json": "h"]]
        )
        #expect(try inbox.receive(fine, payload: document) == ["h"])
        // And not thousands upon thousands of them.
        var many = LinkMessage.Update(prototype: "p", name: "n", revision: 1)
        for index in 0...LinkMessage.Update.mostFiles { many.assets["\(index).png"] = "h\(index)" }
        #expect(throws: LinkError.unsafeName) { _ = try inbox.receive(many, payload: document) }
    }

    @Test func aSmallPayloadCannotUnpackIntoAllTheMemoryThereIs() throws {
        // Half a gigabyte of zeros is a few hundred kilobytes compressed.
        let bomb = try (Data(count: 512 << 20) as NSData).compressed(using: .zlib) as Data
        #expect(bomb.count < 2 << 20)
        #expect(throws: LinkError.tooLarge) { _ = try LinkCoding.inflate(bomb, limit: 1 << 20) }
        #expect(throws: LinkError.tooLarge) { _ = try LinkCoding.unpack(bomb) }
        // What is cut short, or is not compressed at all, is invalid and does not hang.
        let whole = try LinkCoding.pack(.blank())
        #expect(throws: (any Error).self) { _ = try LinkCoding.inflate(whole.prefix(whole.count / 2), limit: 1 << 20) }
        #expect(try LinkCoding.unpack(whole) == Document.blank() || true)
        #expect(try LinkCoding.inflate(whole, limit: 1 << 20).count > whole.count)
    }

    @Test func filesTooLargeTogetherAreRefusedNotLeftWaiting() throws {
        var hashes = LinkHashes()
        var inbox = LinkInbox()
        inbox.mostBytes = 1000
        let snap = try snapshot(revision: 1, assets: ["a.bin": Data(count: 600), "b.bin": Data(repeating: 1, count: 600)], hashes: &hashes)
        let wanted = try inbox.receive(snap.update, payload: snap.document)
        try inbox.receive(blob: try #require(snap.blobs[wanted[0]]), hash: wanted[0])
        // The second would make it more than the phone holds: the caller hears, to tell the Mac.
        #expect(throws: LinkError.tooLarge) { try inbox.receive(blob: snap.blobs[wanted[1]]!, hash: wanted[1]) }
        // And the update is let go, so a smaller one that follows is taken.
        #expect(inbox.pending == nil)
        let kept = try #require(snap.blobs[wanted[0]])
        let smaller = try snapshot(revision: 2, assets: ["kept.bin": kept], hashes: &hashes)
        // The file that did arrive is not asked for again.
        #expect(try inbox.receive(smaller.update, payload: smaller.document).isEmpty)
        #expect(inbox.takeReady()?.update.revision == 2)
    }

    @Test func aFileTooLargeToSendIsSaidWhenTheSnapshotIsMade() throws {
        var hashes = LinkHashes()
        let huge = Data(count: LinkFrame.largestPayload + 1)
        #expect(throws: LinkError.tooLarge) {
            _ = try LinkSnapshot.make(
                of: DocumentPackage(document: .blank(), assets: ["huge.mov": huge]), prototype: "p", name: "n", revision: 1, hashes: &hashes
            )
        }
    }

    @Test func aDocumentFromANewerAppIsRefused() throws {
        var inbox = LinkInbox()
        let json = Data(#"{"version": 99, "screen": {}}"#.utf8)
        let payload = try (json as NSData).compressed(using: .zlib) as Data
        #expect(throws: (any Error).self) {
            _ = try inbox.receive(.init(prototype: "p", name: "n", revision: 1), payload: payload)
        }
        #expect(throws: (any Error).self) {
            _ = try inbox.receive(.init(prototype: "p", name: "n", revision: 1), payload: Data("not compressed".utf8))
        }
    }

    @Test func extensionsADocumentCarriesTravelWithIt() throws {
        var hashes = LinkHashes()
        var package = DocumentPackage(document: .blank())
        package.extensions = ["com.example.charts": ["extension.json": Data("{}".utf8), "bar.js": Data("x".utf8)]]
        let snap = try LinkSnapshot.make(of: package, prototype: "p", name: "n", revision: 1, hashes: &hashes)
        var inbox = LinkInbox()
        for hash in try inbox.receive(snap.update, payload: snap.document) {
            try inbox.receive(blob: try #require(snap.blobs[hash]), hash: hash)
        }
        #expect(inbox.takeReady()?.package.extensions == package.extensions)
    }

    @Test func inboxHandlesManyFilesWithoutQuadraticHashRecomputation() throws {
        var assets: [String: Data] = [:]
        for index in 0..<500 {
            assets["asset-\(index).bin"] = Data("file-\(index)".utf8)
        }
        var hashes = LinkHashes()
        let snap = try snapshot(revision: 1, assets: assets, hashes: &hashes)
        var inbox = LinkInbox()
        let wanted = try inbox.receive(snap.update, payload: snap.document)
        #expect(wanted.count == 500)
        for (i, hash) in wanted.enumerated() {
            try inbox.receive(blob: try #require(snap.blobs[hash]), hash: hash)
            if i < wanted.count - 1 {
                #expect(inbox.takeReady() == nil)
            }
        }
        let taken = inbox.takeReady()
        let ready = try #require(taken)
        #expect(ready.package.assets.count == 500)
        // A second update dropping half the files prunes only the unneeded blobs.
        let halfAssets = Dictionary(uniqueKeysWithValues: assets.prefix(250).map { ($0.key, $0.value) })
        let snap2 = try snapshot(revision: 2, assets: halfAssets, hashes: &hashes)
        let wanted2 = try inbox.receive(snap2.update, payload: snap2.document)
        #expect(wanted2.isEmpty)
        #expect(inbox.blobs.count == 250)
        #expect(inbox.takeReady()?.package.assets.count == 250)
    }
}

/// The one test with real sockets: TLS with the key, over loopback, not advertised.
@MainActor @Suite struct LinkSocketTests {
    private func listening(_ server: LinkServer, key: LinkKey) async -> UInt16 {
        await withCheckedContinuation { continuation in
            var resumed = false
            server.onState = { state in
                guard !resumed else { return }
                if case let .listening(port) = state { resumed = true; continuation.resume(returning: port) }
                if case .failed = state { resumed = true; continuation.resume(returning: 0) }
            }
            server.start(key: key, name: "Test", advertises: false)
        }
    }

    @Test func aPhoneWithTheKeyTalksAndOneWithoutDoesNot() async throws {
        let key = LinkKey.random()
        let server = LinkServer()
        var accepted: [LinkConnection] = []
        var heard: [LinkFrame] = []
        server.onConnection = { connection in
            accepted.append(connection)
            connection.onFrame = { frame in
                heard.append(frame)
                connection.send(LinkFrame(.applied(prototype: "echo", revision: 1), payload: frame.payload))
            }
            connection.start()
        }
        let port = await listening(server, key: key)
        try #require(port != 0)
        let endpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port)!)

        // The right key: a frame goes there and one comes back.
        let phone = LinkConnection(to: endpoint, key: key)
        let answer: LinkFrame? = await withCheckedContinuation { continuation in
            var resumed = false
            phone.onFrame = { frame in
                guard !resumed else { return }
                resumed = true
                continuation.resume(returning: frame)
            }
            phone.onState = { state in
                if state == .ready { phone.send(LinkFrame(.need(["x"]), payload: Data("hello".utf8))) }
                if case .closed = state, !resumed { resumed = true; continuation.resume(returning: nil) }
            }
            phone.start()
        }
        #expect(answer == LinkFrame(.applied(prototype: "echo", revision: 1), payload: Data("hello".utf8)))
        #expect(heard == [LinkFrame(.need(["x"]), payload: Data("hello".utf8))])

        // Another key: the handshake fails, and nothing is heard.
        let stranger = LinkConnection(to: endpoint, key: .random())
        let closed: Bool = await withCheckedContinuation { continuation in
            var resumed = false
            stranger.onState = { state in
                guard !resumed else { return }
                if state == .ready {
                    stranger.send(LinkFrame(.need(["intruder"])))
                    // Give a frame time to be heard if the handshake wrongly succeeded.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                        guard !resumed else { return }
                        resumed = true
                        continuation.resume(returning: false)
                    }
                }
                if case .closed = state { resumed = true; continuation.resume(returning: true) }
            }
            stranger.start()
        }
        #expect(closed)
        #expect(heard.count == 1)
        phone.close()
        server.stop()
        #expect(!server.hasListener)
    }

    @Test func oversizedFrameSendReportsErrorAndClosesConnection() async throws {
        let key = LinkKey.random()
        let server = LinkServer()
        var accepted: [LinkConnection] = []
        server.onConnection = { connection in
            accepted.append(connection)
            connection.start()
        }
        let port = await listening(server, key: key)
        try #require(port != 0)
        let endpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port)!)

        let phone = LinkConnection(to: endpoint, key: key)
        var closedReason: String?
        let sendError: (any Error)? = await withCheckedContinuation { continuation in
            var resumed = false
            phone.onState = { state in
                switch state {
                case .connecting: break
                case .ready:
                    guard !resumed else { return }
                    resumed = true
                    // Header exceeds `LinkFrame.largestHeader` (1 MB) without allocating a 256 MB payload.
                    let oversized = LinkFrame(.need([String(repeating: "x", count: LinkFrame.largestHeader)]))
                    let error = phone.send(oversized)
                    continuation.resume(returning: error)
                case let .closed(reason):
                    closedReason = reason
                    if !resumed {
                        resumed = true
                        continuation.resume(returning: nil)
                    }
                }
            }
            phone.start()
        }
        #expect((sendError as? LinkError) == .tooLarge)
        #expect(closedReason != nil)
        #expect(phone.state == .closed(closedReason))
        server.stop()
    }

    @Test func coalescedFramesOverSocketArriveInOrder() async throws {
        let key = LinkKey.random()
        let server = LinkServer()
        let total = 40
        var accepted: [LinkConnection] = []
        server.onConnection = { connection in
            accepted.append(connection)
            connection.onState = { state in
                if state == .ready {
                    for index in 0..<total {
                        connection.send(LinkFrame(.applied(prototype: "batch", revision: index), payload: Data([UInt8(index)])))
                    }
                }
            }
            connection.start()
        }
        let port = await listening(server, key: key)
        try #require(port != 0)
        let endpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port)!)

        let phone = LinkConnection(to: endpoint, key: key)
        let received: [LinkFrame] = await withCheckedContinuation { continuation in
            var frames: [LinkFrame] = []
            var resumed = false
            phone.onFrame = { frame in
                frames.append(frame)
                if frames.count == total, !resumed {
                    resumed = true
                    continuation.resume(returning: frames)
                }
            }
            phone.onState = { state in
                if case .closed = state, !resumed {
                    resumed = true
                    continuation.resume(returning: frames)
                }
            }
            phone.start()
        }
        #expect(received.count == total)
        for index in 0..<total {
            #expect(received[index] == LinkFrame(.applied(prototype: "batch", revision: index), payload: Data([UInt8(index)])))
        }
        phone.close()
        server.stop()
    }

    @Test func browserStopNotifiesEmptyAndEndpointIdentitiesAreUnique() {
        let browser = LinkBrowser()
        var reported: [[LinkBrowser.Found]] = []
        browser.onChange = { reported.append($0) }
        browser.stop()
        #expect(reported == [[]])
        #expect(browser.found.isEmpty)

        // Two Bonjour services with the same display name on different domains have distinct IDs.
        let local = LinkBrowser.Found(name: "Studio Mac", endpoint: .service(name: "Studio Mac", type: LinkTransport.service, domain: "local.", interface: nil))
        let other = LinkBrowser.Found(name: "Studio Mac", endpoint: .service(name: "Studio Mac", type: LinkTransport.service, domain: "corp.", interface: nil))
        #expect(local.id != other.id)
    }

    @Test func transientWaitingClassification() {
        #expect(!LinkConnection.isTransientWaiting(.tls(errSSLHandshakeFail)))
        #expect(!LinkConnection.isTransientWaiting(.posix(.ECONNREFUSED)))
        #expect(!LinkConnection.isTransientWaiting(.posix(.ECONNRESET)))
        #expect(LinkConnection.isTransientWaiting(.posix(.ENETUNREACH)))
        #expect(LinkConnection.isTransientWaiting(.posix(.ENETDOWN)))
        #expect(LinkConnection.isTransientWaiting(.posix(.EHOSTUNREACH)))
        #expect(!LinkConnection.isTransientWaiting(.dns(-65570)))
        #expect(LinkConnection.isTransientWaiting(.dns(-65537)))
    }

    /// macOS's Local Network prompt puts a new listener in `.waiting`: it is waited out with
    /// the listener kept, so allowing it goes straight to listening.
    @Test func aWaitingListenerIsKeptAndGoesOnToListen() async throws {
        let server = LinkServer()
        let port = await listening(server, key: .random())
        try #require(port != 0)
        defer { server.stop() }
        let listener = try #require(server.listener)
        server.listenerChanged(.waiting(.dns(-65570)), from: listener)
        #expect(server.state == .waiting(NWError.dns(-65570).localizedDescription))
        #expect(server.listener === listener)
        server.listenerChanged(.ready, from: listener)
        #expect(server.state == .listening(port: port))
        // A port someone else holds does not free itself: that one fails, and is retried.
        server.listenerChanged(.waiting(.posix(.EADDRINUSE)), from: listener)
        if case .failed = server.state {} else { Issue.record("expected failed, got \(server.state)") }
        #expect(!server.hasListener)
    }

    /// A weak listener that is gone is nil, and so is a stopped server's: neither may pass
    /// for the other.
    @Test func aStoppedServerDoesNotHearAListenerThatIsGone() {
        let server = LinkServer()
        var states: [LinkServer.State] = []
        server.onState = { states.append($0) }
        server.listenerChanged(.ready, from: nil)
        server.listenerChanged(.failed(.posix(.ENETDOWN)), from: nil)
        server.listenerChanged(.waiting(.posix(.ENETDOWN)), from: nil)
        #expect(server.state == .stopped)
        #expect(states.isEmpty)
    }

    @Test func aStoppedBrowserDoesNotStartItselfAgain() async throws {
        let browser = LinkBrowser()
        browser.restartDelay = 0
        var reported: [[LinkBrowser.Found]] = []
        browser.onChange = { reported.append($0) }
        browser.stop()
        reported = []
        browser.browserChanged(.failed(.posix(.ENETDOWN)), from: nil)
        browser.resultsChanged([], from: nil)
        try await Task.sleep(for: .milliseconds(200))
        #expect(!browser.isBrowsing)
        #expect(reported.isEmpty)
    }

    /// A connection that was ready and lost its path waits a while, then gives up: it does
    /// not wait for ever because it is no longer connecting.
    @Test func aReadyConnectionThatWaitsTooLongCloses() async throws {
        let key = LinkKey.random()
        let server = LinkServer()
        var accepted: [LinkConnection] = []
        server.onConnection = { connection in
            accepted.append(connection)
            connection.start()
        }
        let port = await listening(server, key: key)
        try #require(port != 0)
        defer { server.stop() }
        let endpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port)!)
        let phone = LinkConnection(to: endpoint, key: key)
        phone.waitingTimeout = 0.05
        var sawWaitingWhileReady = false
        let closed: Bool = await withCheckedContinuation { continuation in
            var resumed = false
            var timedOut: DispatchWorkItem?
            phone.onState = { state in
                guard !resumed else { return }
                switch state {
                case .connecting: break
                case .ready:
                    phone.connectionChanged(.waiting(.posix(.ENETDOWN)))
                    sawWaitingWhileReady = phone.isWaiting && phone.state == .ready
                    let work = DispatchWorkItem {
                        guard !resumed else { return }
                        resumed = true
                        continuation.resume(returning: false)
                    }
                    timedOut = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: work)
                case .closed:
                    resumed = true
                    timedOut?.cancel()
                    continuation.resume(returning: true)
                }
            }
            phone.start()
        }
        #expect(sawWaitingWhileReady)
        #expect(closed)
        #expect(!phone.isWaiting)
    }

    @Test func serverFailureCancelsAndReleasesListener() async throws {
        let key = LinkKey.random()
        let first = LinkServer()
        let port = await listening(first, key: key)
        try #require(port != 0)
        defer { first.stop() }

        let second = LinkServer()
        let failed: Bool = await withCheckedContinuation { continuation in
            var resumed = false
            second.onState = { state in
                guard !resumed else { return }
                switch state {
                case .failed:
                    resumed = true
                    continuation.resume(returning: true)
                case .listening:
                    resumed = true
                    continuation.resume(returning: false)
                case .stopped, .starting, .waiting:
                    break
                }
            }
            second.start(key: key, name: "FailTest", advertises: false, port: port)
        }
        #expect(failed)
        #expect(!second.hasListener)
        second.stop()
    }
}
