import CryptoKit
import Foundation
import PaperModel
import Synchronization
import zlib

/// The web player a shared page inlines: the player script (`Web/player/dist/player.js`, which
/// defines `Tango`), the engine (`Web/dist/engine.wasm`) and the page's QR encoder
/// (`Web/page/qr.js`). `scripts/build-web.sh` copies the three into
/// `Sources/PaperEditor/WebPlayer/`, a resource of this module, from where the app and
/// papertool read them; they are build output and not in git.
nonisolated public struct WebRuntime: Sendable {
    public var player: String
    public var engine: Data
    public var qr: String

    public init(player: String, engine: Data, qr: String) {
        self.player = player
        self.engine = engine
        self.qr = qr
    }

    /// The files `scripts/build-web.sh` puts in the folder.
    public static let fileNames = ["player.js", "engine.wasm", "qr.js"]

    public enum LoadError: Error, LocalizedError, Equatable {
        /// Files the folder does not have.
        case missing([String])

        public var errorDescription: String? {
            switch self {
            case let .missing(names):
                "The web player is not built into this copy of Tango (no \(names.joined(separator: ", ")))."
            }
        }

        public var recoverySuggestion: String? {
            "Run scripts/build-web.sh in the repository, then build Tango again."
        }
    }

    /// The runtime built into the app (`Bundle.module`, folder `WebPlayer`).
    public static func bundled() throws -> WebRuntime {
        guard let folder = Bundle.module.url(forResource: "WebPlayer", withExtension: nil) else {
            throw LoadError.missing(fileNames)
        }
        return try load(from: folder)
    }

    /// The runtime in `folder`, which has the three files.
    public static func load(from folder: URL) throws -> WebRuntime {
        let urls = fileNames.map { folder.appendingPathComponent($0) }
        let missing = zip(fileNames, urls).filter { !FileManager.default.fileExists(atPath: $0.1.path) }.map(\.0)
        guard missing.isEmpty else { throw LoadError.missing(missing) }
        return WebRuntime(
            player: try String(contentsOf: urls[0], encoding: .utf8),
            engine: try Data(contentsOf: urls[1]),
            qr: try String(contentsOf: urls[2], encoding: .utf8)
        )
    }

    private static let gzipped = Mutex<[Data: String]>([:])

    /// The engine as the page's `#tango-engine` block holds it: gzipped, then base64. Made
    /// once per engine: gzip -9 of nine megabytes takes a moment.
    public var engineBlock: String {
        let key = Data(SHA256.hash(data: engine))
        if let done = Self.gzipped.withLock({ $0[key] }) { return done }
        let block = Gzip.compress(engine).base64EncodedString()
        Self.gzipped.withLock { $0[key] = block }
        return block
    }
}

/// A gzip stream (RFC 1952: header, deflate, CRC-32 and size), which a browser's
/// `DecompressionStream('gzip')` inflates.
nonisolated enum Gzip {
    static func compress(_ data: Data, level: Int32 = 9) -> Data {
        var stream = z_stream()
        // 15 window bits, plus 16 for a gzip header and trailer rather than zlib's.
        guard deflateInit2_(&stream, level, Z_DEFLATED, 15 + 16, 9, Z_DEFAULT_STRATEGY, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            return Data()
        }
        defer { deflateEnd(&stream) }
        var output = Data(count: Int(deflateBound(&stream, uLong(data.count))) + 32)
        var input = data
        let written: Int = input.withUnsafeMutableBytes { (source: UnsafeMutableRawBufferPointer) -> Int in
            output.withUnsafeMutableBytes { (target: UnsafeMutableRawBufferPointer) -> Int in
                stream.next_in = source.bindMemory(to: Bytef.self).baseAddress
                stream.avail_in = uInt(source.count)
                stream.next_out = target.bindMemory(to: Bytef.self).baseAddress
                stream.avail_out = uInt(target.count)
                guard deflate(&stream, Z_FINISH) == Z_STREAM_END else { return -1 }
                return Int(stream.total_out)
            }
        }
        guard written >= 0 else { return Data() }
        output.count = written
        return output
    }
}

/// Where a page is written: a file, a megabyte at a time (`FileSink`), or bytes in memory.
nonisolated protocol PageSink {
    mutating func append(_ data: Data) throws
}

extension Data: PageSink {}

/// A file written through a buffer, so a page of hundreds of megabytes is never whole in memory.
nonisolated struct FileSink: PageSink {
    let handle: FileHandle
    private var buffer = Data()
    private(set) var written = 0

    init(handle: FileHandle) {
        self.handle = handle
        buffer.reserveCapacity(1 << 20)
    }

    mutating func append(_ data: Data) throws {
        buffer.append(data)
        if buffer.count >= 1 << 20 { try flush() }
    }

    mutating func flush() throws {
        guard !buffer.isEmpty else { return }
        try handle.write(contentsOf: buffer)
        written += buffer.count
        buffer.removeAll(keepingCapacity: true)
    }
}

/// A sink that passes on at most `limit` bytes. Past it nothing more reaches `base`; the rest
/// is only counted, so the page's true size is known for the error.
nonisolated struct LimitedSink<Base: PageSink>: PageSink {
    var base: Base
    let limit: Int
    private(set) var count = 0
    var isOver: Bool { count > limit }

    init(_ base: Base, limit: Int) {
        self.base = base
        self.limit = limit
    }

    mutating func append(_ data: Data) throws {
        count += data.count
        if count <= limit { try base.append(data) }
    }
}

/// The one `.html` file a shared prototype is (Web/BUNDLE.md): a small page around the
/// player, with the bundle, the engine and the player inline, so it opens from a file, a
/// mail or any static host with no requests of its own (no fonts, no scripts from elsewhere).
///
/// Above the player: the title. Below it: the note, and an Open in Tango button that saves
/// the `.tangoz` the bundle carries. The player is never as tall as the window, so the start
/// of what follows is always in view and a phone can scroll to it by dragging outside the
/// drawn iPhone. Served over http(s) to a computer, the page shows a QR code of its own
/// address so a phone can open the same page. Light or dark as the system is.
nonisolated public enum SharePage {
    /// Past this the sheet says the page is large (`sizeWarning`).
    public static let warningBytes = 50_000_000
    /// Past this a page is not written: a browser holds the bundle as one string, and Chrome's
    /// strings stop near 512 MB, after which the page cannot read its own bundle.
    public static let largestBytes = 400_000_000

    public enum SizeError: Error, LocalizedError, Equatable {
        /// About `bytes`, over `limit`; `prototypeBytes` of it the prototype file.
        case tooLarge(bytes: Int, limit: Int, prototypeBytes: Int)

        public var errorDescription: String? {
            switch self {
            case let .tooLarge(bytes, limit, _):
                "The page would be \(megabytes(bytes)), more than a browser can open (\(megabytes(limit)) at most)."
            }
        }

        public var recoverySuggestion: String? {
            switch self {
            case let .tooLarge(_, _, prototype) where prototype > 0:
                "Turning off Include the prototype file saves \(megabytes(prototype)); long videos are what make a page large."
            case .tooLarge:
                "Long videos are what make a page large: shorten them or take them out of the prototype."
            }
        }
    }

    /// "12 MB", in the units Finder shows.
    public static func megabytes(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    /// What the sheet says under a large page, or nil under `warningBytes`.
    public static func sizeWarning(bytes: Int, prototypeBytes: Int) -> String? {
        guard bytes > warningBytes else { return nil }
        let saving = prototypeBytes > 0 ? " Turning off Include the prototype file saves \(megabytes(prototypeBytes))." : ""
        return "Large pages are slow to open on a phone.\(saving)"
    }

    static func base64Length(_ count: Int) -> Int { (count + 2) / 3 * 4 }

    /// The bytes the prototype file takes in the page.
    public static func prototypeBytes(of bundle: ShareBundle) -> Int { bundle.prototype.map { base64Length($0.count) } ?? 0 }

    /// The page's size, worked out from its parts without writing it, for refusing a page
    /// before it is written: exact for what is large (the engine, assets, the prototype),
    /// about right for the JSON around them (text full of markup escapes to more). The limit
    /// itself is counted on the bytes written (`LimitedSink`).
    public static func estimatedSize(of bundle: ShareBundle, runtime: WebRuntime) -> Int {
        var total = 24_000 + runtime.player.utf8.count + runtime.qr.utf8.count + runtime.engineBlock.utf8.count
        total += (bundle.title.utf8.count + bundle.note.utf8.count) * 12 + bundle.document.utf8.count * 2
        total += bundle.poster.map { base64Length($0.count) + 64 } ?? 0
        for (name, asset) in bundle.assets { total += name.utf8.count * 2 + asset.type.utf8.count + base64Length(asset.data.count) + 32 }
        for shader in bundle.shaders {
            total += shader.source.utf8.count * 2 + 256
            if case let .success(output) = shader.translation { total += output.fragment.utf8.count * 2 + output.uniforms.count * 128 }
        }
        for (name, symbol) in bundle.symbols {
            total += name.utf8.count + 128 + (symbol.stroked + symbol.filled).reduce(0) { $0 + $1.utf8.count * 2 }
        }
        total += bundle.catalogs.values.reduce(0) { $0 + $1.utf8.count * 2 } + bundle.scenes.json.count
        total += prototypeBytes(of: bundle) + bundle.unsupported.reduce(0) { $0 + $1.utf8.count * 2 + 4 }
        return total
    }

    /// Throws `SizeError.tooLarge` when the page would be over `limit` by the estimate.
    public static func checkSize(_ bundle: ShareBundle, runtime: WebRuntime, limit: Int = largestBytes) throws {
        let size = estimatedSize(of: bundle, runtime: runtime)
        if size > limit { throw SizeError.tooLarge(bytes: size, limit: limit, prototypeBytes: prototypeBytes(of: bundle)) }
    }

    /// The page for `bundle`, in memory (tests; a page is written with `write(_:runtime:to:)`).
    public static func html(_ bundle: ShareBundle, runtime: WebRuntime, limit: Int = largestBytes) throws -> Data {
        try checkSize(bundle, runtime: runtime, limit: limit)
        var sink = LimitedSink(Data(), limit: limit)
        try write(bundle, runtime: runtime, into: &sink)
        try refuseOver(sink, bundle: bundle)
        return sink.base
    }

    private static func refuseOver<Base>(_ sink: LimitedSink<Base>, bundle: ShareBundle) throws {
        if sink.isOver { throw SizeError.tooLarge(bytes: sink.count, limit: sink.limit, prototypeBytes: prototypeBytes(of: bundle)) }
    }

    /// Writes the page to `url` a megabyte at a time, through a file beside it that then takes
    /// its place (so a reader of the old file, such as a share in progress, keeps it whole).
    /// Never more than `limit` bytes: past it the file beside is removed and a file already
    /// at `url` is left as it was. Returns its size.
    @discardableResult
    public static func write(_ bundle: ShareBundle, runtime: WebRuntime, to url: URL, limit: Int = largestBytes) throws -> Int {
        try checkSize(bundle, runtime: runtime, limit: limit)
        let partial = url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).partial")
        guard FileManager.default.createFile(atPath: partial.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: partial.path])
        }
        do {
            let handle = try FileHandle(forWritingTo: partial)
            defer { try? handle.close() }
            var sink = LimitedSink(FileSink(handle: handle), limit: limit)
            try write(bundle, runtime: runtime, into: &sink)
            try refuseOver(sink, bundle: bundle)
            try sink.base.flush()
            try handle.close()
            guard rename(partial.path, url.path) == 0 else {
                throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
            }
            return sink.base.written
        } catch {
            try? FileManager.default.removeItem(at: partial)
            throw error
        }
    }

    /// The page, piece by piece. Checks for cancellation between the large pieces.
    static func write<Sink: PageSink>(_ bundle: ShareBundle, runtime: WebRuntime, into sink: inout Sink) throws {
        let title = displayTitle(bundle.title)
        let note = bundle.note.trimmingCharacters(in: .whitespacesAndNewlines)
        var page = """
        <!doctype html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
        <meta name="color-scheme" content="light dark">
        <meta name="generator" content="Tango">

        """
        if !note.isEmpty { page += "<meta name=\"description\" content=\"\(HTMLText.escaped(description(note)))\">\n" }
        page += """
        <link rel="icon" href="\(favicon)">
        <title>\(HTMLText.escaped(title))</title>
        <style>\(style)</style>
        </head>
        <body>
        <main>
        <header><h1 id="tango-title">\(HTMLText.escaped(title))</h1></header>
        <div id="tango" style="aspect-ratio: \(aspect(bundle))">
        """
        if let poster = bundle.poster {
            // The first frame, there before any script runs and without one; the player's
            // canvas draws over it and the script below takes it away once it has.
            page += "<img id=\"tango-poster\" alt=\"\(HTMLText.escaped(title))\" src=\"data:\(bundle.posterType);base64,"
            try sink.append(Data(page.utf8))
            try ShareBundle.appendBase64(poster, to: &sink)
            page = "\">"
        }
        page += """
        </div>
        <noscript><p class="help">This prototype runs with JavaScript, which is turned off here. Above is its first screen.</p></noscript>
        <p class="note" id="tango-note"\(note.isEmpty ? " hidden" : "")>\(paragraphs(note))</p>

        """
        if bundle.prototype != nil {
            page += """
            <section class="open">
            <button type="button" id="open-in-tango" data-filename="\(HTMLText.escaped(prototypeFileName(for: bundle.title)))">Open in Tango</button>
            <p class="help" id="open-help">Open it in Tango on a Mac, or in Tango Player on an iPhone.</p>
            </section>

            """
        }
        page += """
        <figure id="qr" hidden><div class="code"></div><figcaption>Scan to open this page on a phone</figcaption></figure>
        <footer>Made with Tango</footer>
        </main>
        <script type="application/json" id="tango-bundle">
        """
        try sink.append(Data(page.utf8))
        // The page shows the poster itself (above), so its bundle leaves it out.
        try bundle.writeJSON(into: &sink, poster: false, transform: HTMLText.scriptSafeJSON)
        try Task.checkCancellation()
        try sink.append(Data("</script>\n<script type=\"application/octet-stream\" id=\"tango-engine\">".utf8))
        try sink.append(Data(runtime.engineBlock.utf8))
        try sink.append(Data("</script>\n<script type=\"module\">".utf8))
        try sink.append(Data(HTMLText.scriptSafeJavaScript(runtime.player).utf8))
        try sink.append(Data(boot.utf8))
        try sink.append(Data("</script>\n<script>".utf8))
        try sink.append(Data(HTMLText.scriptSafeJavaScript(runtime.qr).utf8))
        try sink.append(Data(HTMLText.scriptSafeJavaScript(shell).utf8))
        try sink.append(Data("</script>\n</body>\n</html>\n".utf8))
    }

    /// The title as the page shows it.
    static func displayTitle(_ title: String) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Prototype" : trimmed
    }

    /// The note as one line of at most 200 characters, for `<meta name="description">`.
    static func description(_ note: String) -> String {
        let line = note.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: " ")
        return line.count > 200 ? String(line.prefix(199)) + "…" : line
    }

    /// The name the Open in Tango button saves the prototype under: the title, without what
    /// a file name cannot have.
    public static func prototypeFileName(for title: String) -> String {
        "\(fileStem(title)).\(DocumentPackage.archiveFileExtension)"
    }

    /// The page's own file name: `<Title>.html`.
    public static func pageFileName(for title: String) -> String { "\(fileStem(title)).html" }

    /// Longest a file name's stem may be, in UTF-8 bytes: file systems allow 255 for the
    /// whole name, which leaves room for the extension.
    static let longestStem = 200

    static func fileStem(_ title: String) -> String {
        // Control characters (C0 and C1), not format ones: a zero-width joiner holds an emoji together.
        let control = CharacterSet(charactersIn: Unicode.Scalar(0)...Unicode.Scalar(0x1F)).union(CharacterSet(charactersIn: Unicode.Scalar(0x7F)...Unicode.Scalar(0x9F)))
        let banned = CharacterSet(charactersIn: "/\\:*?\"<>|").union(control).union(.newlines)
        let cleaned = title.unicodeScalars.map { banned.contains($0) ? "-" : String($0) }.joined()
            .trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: ".")))
        guard !cleaned.isEmpty else { return "Prototype" }
        // Whole characters only, so a cut never splits one.
        var stem = "", bytes = 0
        for character in cleaned {
            let size = character.utf8.count
            guard bytes + size <= longestStem else { break }
            stem.append(character)
            bytes += size
        }
        return stem.trimmingCharacters(in: .whitespaces)
    }

    /// The screen's shape with room for the iPhone drawn around it (the player's margin and
    /// bezel, 28 points a side), for the box the player sits in. A screen of no size, or of
    /// an absurd one, is kept to a shape a page can show.
    static func aspect(_ bundle: ShareBundle) -> String {
        guard bundle.width > 0, bundle.height > 0, bundle.width.isFinite, bundle.height.isFinite else { return "9 / 19" }
        let pad = 56.0
        let width = bundle.width.clampedFinite(1...10_000), height = bundle.height.clampedFinite(1...10_000)
        return "\((width + pad).whole) / \((height + pad).whole)"
    }

    /// The note's lines, escaped, kept as lines.
    private static func paragraphs(_ text: String) -> String {
        text.components(separatedBy: .newlines).map(HTMLText.escaped).joined(separator: "<br>")
    }

    /// A rounded square in Tango's blue, so a hosted page asks no server for `/favicon.ico`.
    static let favicon = "data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 32 32'%3E%3Crect width='32' height='32' rx='8' fill='%230071e3'/%3E%3Ccircle cx='16' cy='16' r='7' fill='white'/%3E%3C/svg%3E"

    private static let style = """
    :root { color-scheme: light dark; --text: #1d1d1f; --secondary: #6e6e73; --back: #f5f5f7; --accent: #0071e3; }
    @media (prefers-color-scheme: dark) { :root { --text: #f5f5f7; --secondary: #a1a1a6; --back: #000; --accent: #2997ff; } }
    * { box-sizing: border-box; }
    html, body { margin: 0; background: var(--back); color: var(--text); }
    body { font: 15px/1.45 -apple-system, BlinkMacSystemFont, "Helvetica Neue", "Segoe UI", Roboto, sans-serif; -webkit-font-smoothing: antialiased; -webkit-text-size-adjust: 100%; }
    main { max-width: 560px; margin: 0 auto; display: flex; flex-direction: column; align-items: center; gap: 14px;
      padding: max(20px, env(safe-area-inset-top)) max(16px, env(safe-area-inset-right)) max(32px, env(safe-area-inset-bottom)) max(16px, env(safe-area-inset-left)); }
    h1 { margin: 0; font-size: 22px; font-weight: 600; letter-spacing: -0.01em; text-align: center; overflow-wrap: anywhere; }
    #tango { position: relative; max-width: 100%; flex: none;
      height: clamp(360px, calc(100vh - 160px), 940px); height: clamp(360px, calc(100svh - 160px), 940px); }
    #tango-poster { position: absolute; inset: 28px; width: calc(100% - 56px); height: calc(100% - 56px); object-fit: contain; pointer-events: none; }
    .note { margin: 0; max-width: 46ch; text-align: center; overflow-wrap: anywhere; }
    .open { display: flex; flex-direction: column; align-items: center; gap: 6px; }
    #open-in-tango, #open-in-player { appearance: none; border: 0; border-radius: 980px; padding: 10px 22px; min-height: 44px; font: inherit; font-weight: 500; color: #fff; background: var(--accent); cursor: pointer; text-decoration: none; }
    #open-in-tango:focus-visible, #open-in-player:focus-visible { outline: 3px solid color-mix(in srgb, var(--accent) 45%, transparent); outline-offset: 2px; }
    .help, footer, figcaption { margin: 0; color: var(--secondary); font-size: 13px; text-align: center; }
    [hidden] { display: none !important; }
    #qr { margin: 8px 0 0; display: flex; flex-direction: column; align-items: center; gap: 8px; }
    #qr .code { width: 148px; height: 148px; padding: 8px; border-radius: 12px; background: #fff; color: #000; }
    #qr .code svg { display: block; width: 100%; height: 100%; }
    footer { margin-top: 6px; font-size: 12px; }
    @media (max-width: 600px) { main { gap: 12px; } h1 { font-size: 20px; } }
    """

    /// The end of the player's block: the player started, and the page's poster taken away
    /// once it has drawn (on failure it stays, under the player's message).
    private static let boot = """

    var poster = document.getElementById("tango-poster");
    Tango.boot(document.getElementById("tango")).then(function () { if (poster) poster.remove(); }, function () {});
    """

    /// What the page does besides playing: saves the prototype, and offers the page to a
    /// phone. Plain script; it runs before the player's, which is a module.
    private static let shell = """

    (function () {
      "use strict";
      var touch = matchMedia("(pointer: coarse)").matches || navigator.maxTouchPoints > 0;
      var iOS = /iPad|iPhone|iPod/.test(navigator.userAgent) || (navigator.platform === "MacIntel" && navigator.maxTouchPoints > 1);
      var mac = !iOS && /Macintosh|Mac OS X/.test(navigator.userAgent);

      // Open in Tango: the .tangoz the bundle carries, saved under the prototype's name. On a
      // Mac, Tango opens it; on an iPhone, the Files app hands it to Tango Player.
      var button = document.getElementById("open-in-tango");
      var help = document.getElementById("open-help");
      if (help && iOS) help.textContent = "Saves the prototype to Files. Open it there with Tango Player.";
      else if (help && !mac) help.textContent = "Tango runs on Mac and iPhone.";
      function prototypeBytes() {
        var bundle = JSON.parse(document.getElementById("tango-bundle").textContent);
        if (!bundle.prototype) return null;
        var binary = atob(bundle.prototype);
        var bytes = new Uint8Array(binary.length);
        for (var i = 0; i < binary.length; i++) bytes[i] = binary.charCodeAt(i);
        return bytes;
      }
      if (button) {
        button.addEventListener("click", function () {
          var bytes = prototypeBytes();
          if (!bytes) return;
          var url = URL.createObjectURL(new Blob([bytes], { type: "application/octet-stream" }));
          var link = document.createElement("a");
          link.href = url;
          link.download = button.dataset.filename || "Prototype.tangoz";
          document.body.appendChild(link);
          link.click();
          link.remove();
          setTimeout(function () { URL.revokeObjectURL(url); }, 30000);
        });
      }

      // Tango Player opens tango://open?url=<the .tangoz's address>, which it downloads.
      // This page is one file with the prototype inside it, so the .tangoz has no address of
      // its own and iOS keeps the download above. A hosted page (step 2 of sharing) serves
      // the file beside itself and names it in <meta name="tango-prototype">; then an iPhone
      // gets the link that opens it in the player directly.
      var hosted = document.querySelector('meta[name="tango-prototype"]');
      if (iOS && hosted && button && /^https?:$/.test(location.protocol)) {
        var player = document.createElement("a");
        player.id = "open-in-player";
        player.textContent = "Open in Tango Player";
        player.href = "tango://open?url=" + encodeURIComponent(new URL(hosted.getAttribute("content"), location.href).href);
        button.replaceWith(player);
        if (help) help.textContent = "Opens the prototype in Tango Player.";
      }

      // A computer viewing a page on the web: a code to open the same page on a phone.
      var qr = document.getElementById("qr");
      if (qr && !touch && /^https?:$/.test(location.protocol) && typeof TangoQR !== "undefined") {
        try {
          qr.querySelector(".code").innerHTML = TangoQR.svg(location.href, 2);
          qr.hidden = false;
        } catch (error) {
          // An address too long for a code: no code.
        }
      }
    })();

    """
}
