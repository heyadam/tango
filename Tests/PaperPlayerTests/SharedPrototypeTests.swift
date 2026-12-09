import Foundation
import Synchronization
import Testing
import PaperEngine
import PaperGallery
import PaperModel
@testable import PaperPlayer

/// Answers requests from what a test registered for the request's host: a status, headers
/// and a body, or a redirect. Keyed by host so tests running together do not share answers.
nonisolated final class StubProtocol: URLProtocol, @unchecked Sendable {
    enum Answer: Sendable {
        case body(status: Int, data: Data, headers: [String: String] = [:])
        case redirect(to: String)
    }

    static let answers = Mutex<[String: Answer]>([:])
    static let cookiesSeen = Mutex<[String]>([])

    static func answer(_ host: String, _ answer: Answer) {
        answers.withLock { $0[host] = answer }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        // An answer for the host and path wins over one for the host.
        guard let url = request.url, let host = url.host(),
              let answer = Self.answers.withLock({ $0[host + url.path] ?? $0[host] }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        if let cookie = request.value(forHTTPHeaderField: "Cookie") { Self.cookiesSeen.withLock { $0.append(cookie) } }
        switch answer {
        case let .body(status, data, headers):
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            // In pieces, as a network gives them.
            var offset = 0
            while offset < data.count {
                let end = min(data.count, offset + 64 * 1024)
                client?.urlProtocol(self, didLoad: data[offset..<end])
                offset = end
            }
            client?.urlProtocolDidFinishLoading(self)
        case let .redirect(target):
            let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: ["Location": target])!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: URL(string: target)!), redirectResponse: response)
        }
    }

    override func stopLoading() {}
}

@Suite struct SharedPrototypeTests {
    private func configuration() -> URLSessionConfiguration {
        let configuration = SharedPrototype.configuration()
        configuration.protocolClasses = [StubProtocol.self]
        return configuration
    }

    private func folder() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("tango-shared-\(UUID().uuidString)", isDirectory: true)
    }

    // MARK: Links

    @Test func onlyAnHTTPSLinkInsideATangoOpenLinkIsTaken() {
        let good = URL(string: "tango://open?url=https%3A%2F%2Fexample.com%2Fp%2FCard.tangoz")!
        #expect(SharedPrototype.link(from: good) == URL(string: "https://example.com/p/Card.tangoz"))
        #expect(SharedPrototype.link(from: URL(string: "TANGO://OPEN?url=https://example.com/a.tangoz")!) != nil)
        #expect(SharedPrototype.link(from: URL(string: "tango:open?url=https://example.com/a.tangoz")!) != nil)
        for bad in [
            "tango://open?url=http://example.com/a.tangoz",
            "tango://open?url=file:///etc/passwd",
            "tango://open?url=javascript:alert(1)",
            "tango://open?url=https://user:secret@example.com/a.tangoz",
            "tango://open?url=https:///a.tangoz",
            "tango://open",
            "tango://open?link=https://example.com/a.tangoz",
            "tango://play?url=https://example.com/a.tangoz",
            "tango://open?url=https://a.com/1.tangoz&url=https://b.com/2.tangoz",
            "https://example.com/a.tangoz",
            // This device and its network: a page may not send the phone to them.
            "tango://open?url=https://127.0.0.1/a.tangoz",
            "tango://open?url=https://%5B::1%5D/a.tangoz",
            "tango://open?url=https://192.168.1.10/a.tangoz",
            "tango://open?url=https://10.0.0.2:8443/a.tangoz",
            "tango://open?url=https://0x7f.1/a.tangoz",
            "tango://open?url=https://localhost/a.tangoz",
            "tango://open?url=https://nas.local/a.tangoz",
            "tango://open?url=https://router/a.tangoz",
            "tango://open?url=https://files.lan/a.tangoz",
            "tango://open?url=https://169.254.169.254/a.tangoz",
        ] {
            #expect(SharedPrototype.link(from: URL(string: bad)!) == nil, "\(bad)")
        }
        #expect(SharedPrototype.name(for: URL(string: "https://example.com/p/My%20Card.tangoz")!) == "My Card")
        #expect(SharedPrototype.name(for: URL(string: "https://example.com")!) == "example.com")
    }

    @Test func theSessionKeepsNothing() {
        let configuration = SharedPrototype.configuration()
        #expect(configuration.httpCookieStorage == nil)
        #expect(!configuration.httpShouldSetCookies)
        #expect(configuration.urlCache == nil)
        #expect(configuration.urlCredentialStorage == nil)
        #expect(configuration.timeoutIntervalForResource == SharedPrototype.timeout)
    }

    // MARK: Downloading

    @Test func aDownloadReturnsItsBytes() async throws {
        let body = Data((0..<300_000).map { UInt8($0 % 256) })
        StubProtocol.answer("ok.test", .body(status: 200, data: body))
        let data = try await SharedPrototype.download(URL(string: "https://ok.test/a.tangoz")!, configuration: configuration())
        #expect(data == body)
    }

    @Test func aDownloadOverItsLimitStops() async throws {
        // Said up front.
        StubProtocol.answer("said.test", .body(status: 200, data: Data(count: 10), headers: ["Content-Length": "999999999"]))
        await #expect(throws: SharedPrototype.DownloadError.tooLarge) {
            try await SharedPrototype.download(URL(string: "https://said.test/a")!, configuration: configuration())
        }
        // Not said: counted as it comes.
        StubProtocol.answer("unsaid.test", .body(status: 200, data: Data(count: 200_000)))
        await #expect(throws: SharedPrototype.DownloadError.tooLarge) {
            try await SharedPrototype.download(URL(string: "https://unsaid.test/a")!, configuration: configuration(), mostBytes: 100_000)
        }
    }

    @Test func aFailedOrInsecureDownloadSaysWhy() async throws {
        StubProtocol.answer("missing.test", .body(status: 404, data: Data("not found".utf8)))
        await #expect(throws: SharedPrototype.DownloadError.status(404)) {
            try await SharedPrototype.download(URL(string: "https://missing.test/a")!, configuration: configuration())
        }
        await #expect(throws: SharedPrototype.DownloadError.notAllowed) {
            try await SharedPrototype.download(URL(string: "http://plain.test/a")!, configuration: configuration())
        }
        // Sent on from https to http: refused.
        StubProtocol.answer("downgrade.test", .redirect(to: "http://ok.test/a.tangoz"))
        await #expect(throws: SharedPrototype.DownloadError.notAllowed) {
            try await SharedPrototype.download(URL(string: "https://downgrade.test/a")!, configuration: configuration())
        }
        // Sent on to another https place on the same host: followed.
        StubProtocol.answer("moved.test/a", .redirect(to: "https://moved.test/b.tangoz"))
        StubProtocol.answer("moved.test/b.tangoz", .body(status: 200, data: Data("here".utf8)))
        let data = try await SharedPrototype.download(URL(string: "https://moved.test/a")!, configuration: configuration())
        #expect(data == Data("here".utf8))
    }

    /// The person agreed to a host: a redirect elsewhere (an open redirect on a site they
    /// trust, say) would be a source they never saw, so it is refused, naming both.
    @Test func aRedirectToAnotherHostOrThisNetworkIsRefused() async throws {
        StubProtocol.answer("trusted.test", .redirect(to: "https://elsewhere.test/a.tangoz"))
        StubProtocol.answer("elsewhere.test", .body(status: 200, data: Data("there".utf8)))
        await #expect(throws: SharedPrototype.DownloadError.redirected(from: "trusted.test", to: "elsewhere.test")) {
            try await SharedPrototype.download(URL(string: "https://trusted.test/a")!, configuration: configuration())
        }
        #expect(SharedPrototype.DownloadError.redirected(from: "trusted.test", to: "elsewhere.test").errorDescription?
            .contains("elsewhere.test") == true)
        StubProtocol.answer("inward.test", .redirect(to: "https://192.168.1.1/a.tangoz"))
        await #expect(throws: SharedPrototype.DownloadError.notAllowed) {
            try await SharedPrototype.download(URL(string: "https://inward.test/a")!, configuration: configuration())
        }
        #expect(SharedPrototype.mayRedirect(from: URL(string: "https://Share.test/a")!, to: URL(string: "https://share.test./b")!))
        #expect(!SharedPrototype.mayRedirect(from: URL(string: "https://share.test/a")!, to: URL(string: "http://share.test/b")!))
    }

    // MARK: Keeping

    @Test func aDownloadedPrototypeIsKeptAndPlays() async throws {
        let folder = folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = PlayerLibrary(folder: folder) { _, _ in }
        let package = Gallery.item("card")!.package()
        StubProtocol.answer("share.test", .body(status: 200, data: try package.archived()))
        let entry = try #require(await library.add(downloadingFrom: URL(string: "https://share.test/p/Card%20Deck.tangoz")!, configuration: configuration()))
        #expect(entry.name == "Card Deck")
        // It came from a link: what it plays may not reach this device's network.
        #expect(entry.link == "share.test")
        #expect(!entry.reachesLocalNetwork)
        #expect(library.package(for: entry)?.document == package.document)
        await library.written()
        #expect(library.package(for: entry)?.assets == package.assets)

        // Not a prototype: nothing kept, and a reason.
        StubProtocol.answer("junk.test", .body(status: 200, data: Data("<html>".utf8)))
        #expect(await library.add(downloadingFrom: URL(string: "https://junk.test/x.tangoz")!, configuration: configuration()) == nil)
        #expect(library.problem?.contains("could not be read") == true)
        StubProtocol.answer("gone.test", .body(status: 410, data: Data()))
        #expect(await library.add(downloadingFrom: URL(string: "https://gone.test/x.tangoz")!, configuration: configuration()) == nil)
        #expect(library.problem?.contains("410") == true)
        #expect(library.entries.count == 1)
    }

    /// A `.tangoz` from Files or AirDrop is kept as a `.tango` is, and its inbox copy goes.
    @Test func aSharedFileIsKeptAndItsInboxCopyDeleted() async throws {
        let root = folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let inbox = root.appendingPathComponent("Documents/Inbox", isDirectory: true)
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        let library = PlayerLibrary(folder: root.appendingPathComponent("Prototypes"), inbox: inbox) { _, _ in }
        let package = Gallery.item("video")!.package()
        let copy = inbox.appendingPathComponent("Sunset Scrubber.tangoz")
        try package.writeArchive(to: copy)
        let entry = try #require(await library.add(fileAt: copy))
        #expect(entry.name == "Sunset Scrubber")
        // From Files or AirDrop: as one from the Mac, it reaches the local network.
        #expect(entry.link == nil && entry.reachesLocalNetwork)
        await library.written()
        #expect(!FileManager.default.fileExists(atPath: copy.path))
        let kept = try #require(library.package(for: entry))
        #expect(kept.document == package.document)
        #expect(kept.assets == package.assets)
        // The same prototype as a package is the same entry.
        let folderCopy = root.appendingPathComponent("Card.tango")
        try package.write(to: folderCopy)
        #expect(await library.add(fileAt: folderCopy)?.id == entry.id)

        // Known by its first bytes, whatever its name.
        let renamed = inbox.appendingPathComponent("download.bin")
        try Gallery.item("card")!.package().writeArchive(to: renamed)
        #expect(await library.add(fileAt: renamed) != nil)

        // A damaged one says why, and its inbox copy goes.
        let damaged = inbox.appendingPathComponent("Damaged.tangoz")
        try Data(try package.archived().prefix(1000)).write(to: damaged)
        #expect(await library.add(fileAt: damaged) == nil)
        #expect(library.problem?.contains("Damaged") == true)
        await library.written()
        #expect(!FileManager.default.fileExists(atPath: damaged.path))

        // One from a newer tango is kept to open later.
        let newer = inbox.appendingPathComponent("Future.tangoz")
        var future = DocumentPackage()
        future.document.version = 99
        try future.writeArchive(to: newer)
        #expect(await library.add(fileAt: newer) == nil)
        #expect(library.problem?.contains("newer tango") == true)
        await library.written()
        #expect(FileManager.default.fileExists(atPath: newer.path))
    }

    /// Every gallery example survives the trip through one file whole.
    @Test func everyGalleryExampleRoundTripsThroughAnArchive() throws {
        for item in Gallery.items {
            let package = try item.load()
            let read = try DocumentPackage(archive: try package.archived())
            #expect(read.document == package.document, "\(item.id)")
            #expect(read.assets == package.assets, "\(item.id)")
            #expect(read.extensions == package.extensions, "\(item.id)")
        }
    }

    /// A link's prototype is kept as one from that link after the library is read again,
    /// and a library written before links were remembered reads with none.
    @Test func whereAPrototypeCameFromIsKept() async throws {
        let folder = folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = PlayerLibrary(folder: folder) { _, _ in }
        StubProtocol.answer("kept.test", .body(status: 200, data: try Gallery.item("card")!.package().archived()))
        let entry = try #require(await library.add(downloadingFrom: URL(string: "https://kept.test/Card.tangoz")!, configuration: configuration()))
        await library.written()
        let again = PlayerLibrary(folder: folder) { _, _ in }
        #expect(again.entries.first(where: { $0.id == entry.id })?.link == "kept.test")

        let old = Data(#"[{"id":"abc","name":"Old","saved":0}]"#.utf8)
        let read = try JSONDecoder().decode([PlayerLibrary.Entry].self, from: old)
        #expect(read.first?.link == nil)
        #expect(read.first?.reachesLocalNetwork == true)
    }

    /// Two prototypes with the same document and other assets are two entries: the second
    /// does not quietly replace what the first kept.
    @Test func theSameDocumentWithOtherAssetsIsAnotherEntry() async throws {
        let folder = folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = PlayerLibrary(folder: folder) { _, _ in }
        var first = Gallery.item("card")!.package()
        first.assets["extra.png"] = Data([1, 2, 3])
        var second = first
        second.assets["extra.png"] = Data([4, 5, 6])
        let one = try #require(await library.add(archive: try first.archived(), name: "One"))
        let two = try #require(await library.add(archive: try second.archived(), name: "Two"))
        #expect(one.id != two.id)
        #expect(library.entries.count == 2)
        // The same bytes again are the same entry.
        #expect(await library.add(archive: try first.archived(), name: "One")?.id == one.id)
        #expect(library.entries.count == 2)
    }

    /// A download is read with the download's limit, not the Mac's: the zip bomb whose
    /// entries share one blob is refused, and so is one whose files add up past 256 MB.
    @Test func aDownloadedArchiveIsReadWithThePhonesLimit() async throws {
        let folder = folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = PlayerLibrary(folder: folder) { _, _ in }
        var package = DocumentPackage()
        package.assets["a.bin"] = Data(count: 10)
        var data = try package.archived()
        // Declare the asset as larger than a download may be (and the document after it as
        // starting past it): refused by the total, before anything is read.
        func u16(_ at: Int) -> Int { Int(data[at]) | Int(data[at + 1]) << 8 }
        let end = data.count - 22
        var cursor = u16(end + 16) | u16(end + 18) << 16
        for _ in 0..<u16(end + 10) {
            let name = String(decoding: data[(cursor + 46)..<(cursor + 46 + u16(cursor + 28))], as: UTF8.self)
            if name == "assets/a.bin" {
                let size = SharedPrototype.mostBytes + 1
                for offset in [20, 24] {
                    for byte in 0..<4 { data[cursor + offset + byte] = UInt8(size >> (8 * byte) & 0xFF) }
                }
            }
            cursor += 46 + u16(cursor + 28) + u16(cursor + 30) + u16(cursor + 32)
        }
        #expect(await library.add(archive: data, name: "Big") == nil)
        #expect(library.problem?.contains("too large") == true)
        #expect(library.entries.isEmpty)
    }
}
