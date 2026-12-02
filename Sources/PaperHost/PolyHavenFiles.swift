import CryptoKit
import Foundation
import PaperEngine
import PaperModel

/// The files of the Poly Haven assets scenes show (`PolyHaven.Name`): HDRIs, models packed
/// as USDZ, and a material's maps. Each is downloaded once, from Poly Haven only, checked
/// against the digest Poly Haven gives, and kept as a file on this device under the name of
/// the document asset it becomes (`web.polyhaven.…`); the editor copies the ones a document
/// uses into it. Files are handed to the renderer by where they are, never held in memory:
/// an HDRI is megabytes.
///
/// Arrivals are announced as fonts' and icons' are (`WebAssets.didArrive`, one per asset
/// name), so the hosts and the editor that listen for those draw and keep these too.
public final class PolyHavenFiles {
    public static let shared = PolyHavenFiles()

    /// Fetches one address, at most `maxBytes` of it. Replaced in tests, which must not
    /// reach the web.
    public typealias Transport = @Sendable (URL, Int) async throws -> Data
    public var transport: Transport = PolyHavenFiles.fetchFromPolyHaven

    /// Where files are kept on this device; nil keeps nothing, so nothing is fetched.
    public var folder: URL?

    public init(folder: URL? = PolyHavenFiles.defaultFolder) {
        self.folder = folder
    }

    public nonisolated static var defaultFolder: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Tango/PolyHaven", isDirectory: true)
    }

    /// How many bytes the files on this device take at most; past it the ones used longest
    /// ago are deleted.
    public nonisolated static let mostDiskBytes = 2 * 1024 * 1024 * 1024
    /// The largest file taken: a 4K HDRI is about 25 MB, a model's layer a few.
    public nonisolated static let mostFileBytes = 120_000_000
    /// The largest listing of an asset's files.
    nonisolated static let mostListingBytes = 2_000_000

    /// Jobs on their way, by the name and what it is used as.
    private var inFlight: Set<Job> = []
    /// Jobs that failed, and when: not tried again for a minute.
    private var failed: [Job: Date] = [:]
    private static let retryAfter: TimeInterval = 60
    /// Maps Poly Haven does not have for an asset (some textures have no ARM map), so their
    /// absence does not ask again.
    private var absent: Set<String> = []
    /// Why each job failed last, for the Inspector.
    public private(set) var problems: [String: String] = [:]

    nonisolated struct Job: Hashable, Sendable {
        var name: PolyHaven.Name
        var kind: PolyHaven.Kind
    }

    // MARK: Finding

    /// Where a file of the asset `name` is: the document's copy, this device's, or nil (and,
    /// with `fetches`, its download started). A host that does not fetch (pictures,
    /// papertool) draws only what it already has, the same every time.
    public func file(_ asset: String, assets: [String: Data]) -> URL? {
        if let url = VideoFiles.assetURL(for: asset, assets: assets) { return url }
        guard let url = cacheURL(for: asset), FileManager.default.fileExists(atPath: url.path) else { return nil }
        // Trimming lets go of the files used longest ago: a file is marked used once a run.
        if !touched.contains(asset) {
            touched.insert(asset)
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        }
        return url
    }

    /// Files marked used this run.
    private var touched: Set<String> = []

    /// The HDRI `name` stands for, as a file.
    public func hdri(_ name: PolyHaven.Name, assets: [String: Data], fetches: Bool) -> URL? {
        if let url = file(name.hdriAsset, assets: assets) { return url }
        if fetches { fetch(Job(name: name, kind: .hdri)) }
        return nil
    }

    /// The model `name` stands for, as a USDZ.
    public func model(_ name: PolyHaven.Name, assets: [String: Data], fetches: Bool) -> URL? {
        if let url = file(name.modelAsset, assets: assets) { return url }
        if fetches { fetch(Job(name: name, kind: .model)) }
        return nil
    }

    /// The maps of the material (or, `as` `.model`, the normal and ARM maps of the model)
    /// `name` stands for, each a file or nil.
    public func texture(_ name: PolyHaven.Name, as kind: PolyHaven.Kind = .texture, assets: [String: Data], fetches: Bool) -> PolyHaven.TextureSet<URL> {
        let names = kind == .model ? name.modelMaps : name.textureAssets
        let found = PolyHaven.TextureSet(
            baseColor: names.baseColor.flatMap { file($0, assets: assets) },
            normal: names.normal.flatMap { file($0, assets: assets) },
            arm: names.arm.flatMap { file($0, assets: assets) }
        )
        // Any map missing is asked for (one the cache let go of comes back), unless Poly
        // Haven was found to have no such map. A model's download brings its maps too.
        let missing = [names.baseColor, names.normal, names.arm].compactMap { $0 }.filter { file($0, assets: assets) == nil }
        if fetches, missing.contains(where: { !absent.contains($0) }), !inFlight.contains(Job(name: name, kind: .model)) {
            fetch(Job(name: name, kind: kind))
        }
        return found
    }

    /// Keeps the latest listing of `kind` (slimmed) for documents to carry. A document copies
    /// it in only when it has none, so the one it saved is never replaced; this device's is
    /// the newest, so a document that has none gets the one its patches just chose from.
    public func keepListing(_ listing: Data, of kind: PolyHaven.Kind) {
        let name = PolyHaven.listingAsset(kind)
        guard let folder, let slim = PolyHaven.slimmed(listing), slim != data(named: name) else { return }
        if !Self.write([name: slim], in: folder).isEmpty {
            NotificationCenter.default.post(name: WebAssets.didArrive, object: name)
        }
    }

    /// A kept file's bytes, read now: for the editor to copy it into a document.
    public func data(named asset: String) -> Data? {
        guard let url = cacheURL(for: asset) else { return nil }
        return try? Data(contentsOf: url, options: .mappedIfSafe)
    }

    /// Whether files for `name` used as `kind` are on their way.
    public func isFetching(_ name: PolyHaven.Name, as kind: PolyHaven.Kind) -> Bool {
        inFlight.contains(Job(name: name, kind: kind))
    }

    /// Why the files for `name` could not be had, if they could not.
    public func problem(_ name: PolyHaven.Name, as kind: PolyHaven.Kind) -> String? {
        problems[Job(name: name, kind: kind).key]
    }

    private func cacheURL(for asset: String) -> URL? {
        guard asset.hasPrefix(PolyHaven.assetPrefix), !asset.contains("/"), let folder else { return nil }
        return folder.appendingPathComponent(asset)
    }

    // MARK: Fetching

    /// Starts the download of what `job` needs unless it is on its way or failed a moment ago.
    func fetch(_ job: Job) {
        guard let folder, !inFlight.contains(job) else { return }
        if let when = failed[job], Date().timeIntervalSince(when) < Self.retryAfter { return }
        inFlight.insert(job)
        let transport = transport
        Task { [weak self] in
            let result: Result<[String: Data], Error>
            do {
                result = .success(try await Self.download(job, transport: transport))
            } catch {
                result = .failure(error)
            }
            let written: [String]? = switch result {
            case .success(let files): await Task.detached(priority: .utility) { Self.write(files, in: folder) }.value
            case .failure: nil
            }
            self?.finished(job, result, written: written)
        }
    }

    private func finished(_ job: Job, _ result: Result<[String: Data], Error>, written: [String]?) {
        inFlight.remove(job)
        switch result {
        case .success(let files) where written?.isEmpty == false:
            problems[job.key] = nil
            if job.kind != .hdri {
                let maps = job.kind == .model ? job.name.modelMaps : job.name.textureAssets
                for asset in maps.all where files[asset] == nil { absent.insert(asset) }
            }
            for name in written ?? [] { NotificationCenter.default.post(name: WebAssets.didArrive, object: name) }
        case .success:
            failed[job] = Date()
            problems[job.key] = "The files could not be kept on this device."
        case .failure(let error):
            failed[job] = Date()
            problems[job.key] = (error as? Problem)?.message ?? "Poly Haven could not be reached."
        }
    }

    /// What `job` needs, by the asset each file is kept as: the listing of the asset's
    /// files, then each file, checked.
    nonisolated static func download(_ job: Job, transport: Transport) async throws -> [String: Data] {
        guard let filesURL = PolyHaven.filesURL(job.name.slug) else { throw Problem("That is not a Poly Haven asset.") }
        let listing = try await transport(filesURL, mostListingBytes)
        guard let files = try? JSONSerialization.jsonObject(with: listing) as? [String: Any] else {
            throw Problem("Poly Haven has no asset called “\(job.name.slug)”.")
        }
        let resolution = job.name.resolution
        var out: [String: Data] = [:]
        switch job.kind {
        case .hdri:
            guard let file = File(files, ["hdri", resolution, "hdr"]) else {
                throw Problem("“\(job.name.slug)” is not an HDRI at \(resolution.uppercased()).")
            }
            out[job.name.hdriAsset] = try await file.fetch(transport)
        case .texture, .model:
            if job.kind == .model {
                out[job.name.modelAsset] = try await model(files, resolution: resolution, slug: job.name.slug, transport: transport)
            }
            // A model's color is in its USDZ: only its normal and ARM maps are taken.
            let maps = job.kind == .model ? job.name.modelMaps : job.name.textureAssets
            for (asset, key) in [(maps.baseColor, "Diffuse"), (maps.normal, "nor_gl"), (maps.arm, "arm")] {
                guard let asset, let file = File(files, [key, resolution, "jpg"]) else { continue }
                out[asset] = try await file.fetch(transport)
            }
            if job.kind == .texture, out.isEmpty {
                throw Problem("“\(job.name.slug)” is not a texture at \(resolution.uppercased()).")
            }
        }
        return out
    }

    /// A model's USD layer and the pictures it names, packed. Pictures Model I/O cannot read
    /// (Poly Haven's EXR normal maps) are left out: the model's own maps, taken as a
    /// texture's, stand for them.
    nonisolated static func model(_ files: [String: Any], resolution: String, slug: String, transport: Transport) async throws -> Data {
        guard let usd = File(files, ["usd", resolution, "usd"]) else {
            throw Problem("“\(slug)” is not a model at \(resolution.uppercased()).")
        }
        let layer = try await usd.fetch(transport)
        let root = (usd.url.lastPathComponent as NSString).pathExtension.isEmpty ? "\(slug).usdc" : usd.url.lastPathComponent
        var entries = [USDZPacker.Entry(path: root, data: layer)]
        let pictures = ["jpg", "jpeg", "png"]
        for (path, value) in usd.include.sorted(by: { $0.key < $1.key }) {
            guard pictures.contains((path as NSString).pathExtension.lowercased()), USDZPacker.isSafe(path) else { continue }
            let include = value
            entries.append(USDZPacker.Entry(path: path, data: try await include.fetch(transport)))
        }
        guard let packed = USDZPacker.pack(entries) else { throw Problem("“\(slug)” could not be packed.") }
        return packed
    }

    /// One file in a listing: where it is, how large and its digest.
    nonisolated struct File: Sendable {
        var url: URL
        var size: Int
        var md5: String
        /// What the file names beside it, by the path it names each by.
        var include: [String: File]

        init?(_ files: [String: Any], _ path: [String]) {
            var here: Any? = files
            for key in path { here = (here as? [String: Any])?[key] }
            self.init(here)
        }

        init?(_ value: Any?) {
            guard let object = value as? [String: Any], let address = object["url"] as? String,
                  let url = URL(string: address), PolyHaven.isAllowed(url),
                  let md5 = object["md5"] as? String
            else { return nil }
            self.url = url
            self.size = (object["size"] as? NSNumber)?.intValue ?? 0
            self.md5 = md5.lowercased()
            self.include = (object["include"] as? [String: Any] ?? [:]).compactMapValues { File($0) }
        }

        /// The file, or an error when it is larger than allowed or not what Poly Haven said.
        func fetch(_ transport: Transport) async throws -> Data {
            guard size <= PolyHavenFiles.mostFileBytes else { throw Problem("“\(url.lastPathComponent)” is too large.") }
            let data = try await transport(url, size > 0 ? size + 1 : PolyHavenFiles.mostFileBytes)
            let digest = Insecure.MD5.hash(data: data).map { String(format: "%02x", $0) }.joined()
            guard digest == md5, size == 0 || data.count == size else {
                throw Problem("“\(url.lastPathComponent)” did not arrive whole.")
            }
            return data
        }
    }

    /// Writes the files, then trims the folder; the names written.
    nonisolated static func write(_ files: [String: Data], in folder: URL, limit: Int = mostDiskBytes) -> [String] {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var written: [String] = []
        for (name, data) in files.sorted(by: { $0.key < $1.key }) where name.hasPrefix(PolyHaven.assetPrefix) && !name.contains("/") {
            if (try? data.write(to: folder.appendingPathComponent(name), options: .atomic)) != nil { written.append(name) }
        }
        WebAssets.trim(folder, to: limit)
        return written
    }

    nonisolated struct Problem: Error {
        var message: String
        init(_ message: String) { self.message = message }
    }

    // MARK: Sending

    private nonisolated static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 60
        return URLSession(configuration: configuration, delegate: RedirectGuard(), delegateQueue: nil)
    }()

    /// Redirects stay on Poly Haven.
    private nonisolated final class RedirectGuard: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            guard PolyHaven.isAllowed(request.url) else {
                completionHandler(nil)
                task.cancel()
                return
            }
            completionHandler(request)
        }
    }

    /// Cancels a download that is, or says it will be, larger than `maxBytes`.
    private nonisolated final class Cap: NSObject, URLSessionDownloadDelegate, Sendable {
        let maxBytes: Int64

        init(maxBytes: Int) { self.maxBytes = Int64(maxBytes) }

        func urlSession(
            _ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
            totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64
        ) {
            if totalBytesWritten > maxBytes || totalBytesExpectedToWrite > maxBytes { downloadTask.cancel() }
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
    }

    /// Asks Poly Haven, naming the app as its terms ask.
    public nonisolated static func fetchFromPolyHaven(_ url: URL, maxBytes: Int) async throws -> Data {
        guard PolyHaven.isAllowed(url) else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.setValue(PrototypeNetwork.appUserAgent, forHTTPHeaderField: "User-Agent")
        request.httpShouldHandleCookies = false
        // Stopped as soon as it says it is larger, or grows larger, than allowed: never
        // written whole to disk first.
        let (file, response) = try await session.download(for: request, delegate: Cap(maxBytes: maxBytes))
        defer { try? FileManager.default.removeItem(at: file) }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { throw URLError(.badServerResponse) }
        let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size <= maxBytes else { throw URLError(.dataLengthExceedsMaximum) }
        let data = try Data(contentsOf: file)
        return data
    }
}

nonisolated extension PolyHavenFiles.Job {
    var key: String { "\(kind.rawValue) \(name)" }
}
