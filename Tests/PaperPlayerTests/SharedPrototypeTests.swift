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
        guard let url = request.url, let host = url.host(),
              let answer = Self.answers.withLock({ $0[host] }) else {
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
        // Sent on to another https place: followed.
        StubProtocol.answer("moved.test", .redirect(to: "https://target.test/a.tangoz"))
        StubProtocol.answer("target.test", .body(status: 200, data: Data("here".utf8)))
        let data = try await SharedPrototype.download(URL(string: "https://moved.test/a")!, configuration: configuration())
        #expect(data == Data("here".utf8))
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
        let entry = try #require(library.add(fileAt: copy))
        #expect(entry.name == "Sunset Scrubber")
        await library.written()
        #expect(!FileManager.default.fileExists(atPath: copy.path))
        let kept = try #require(library.package(for: entry))
        #expect(kept.document == package.document)
        #expect(kept.assets == package.assets)
        // The same prototype as a package is the same entry.
        let folderCopy = root.appendingPathComponent("Card.tango")
        try package.write(to: folderCopy)
        #expect(library.add(fileAt: folderCopy)?.id == entry.id)

        // Known by its first bytes, whatever its name.
        let renamed = inbox.appendingPathComponent("download.bin")
        try Gallery.item("card")!.package().writeArchive(to: renamed)
        #expect(library.add(fileAt: renamed) != nil)

        // A damaged one says why, and its inbox copy goes.
        let damaged = inbox.appendingPathComponent("Damaged.tangoz")
        try Data(try package.archived().prefix(1000)).write(to: damaged)
        #expect(library.add(fileAt: damaged) == nil)
        #expect(library.problem?.contains("Damaged") == true)
        await library.written()
        #expect(!FileManager.default.fileExists(atPath: damaged.path))

        // One from a newer tango is kept to open later.
        let newer = inbox.appendingPathComponent("Future.tangoz")
        var future = DocumentPackage()
        future.document.version = 99
        try future.writeArchive(to: newer)
        #expect(library.add(fileAt: newer) == nil)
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
}
