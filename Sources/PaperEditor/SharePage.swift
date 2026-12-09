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

/// The one `.html` file a shared prototype is (Web/BUNDLE.md): a small page around the
/// player, with the bundle, the engine and the player inline, so it opens from a file, a
/// mail or any static host with no requests of its own (no fonts, no scripts from elsewhere).
///
/// Around the player: the title, the note, and an Open in Tango button that saves the
/// `.tangoz` the bundle carries ("Open it in Tango on a Mac, or in Tango Player on an
/// iPhone"). Served over http(s) to a computer, it shows a QR code of its own address so a
/// phone can open the same page. Light or dark as the system is.
nonisolated public enum SharePage {
    /// The page for `bundle`.
    public static func html(_ bundle: ShareBundle, runtime: WebRuntime) throws -> Data {
        let json = HTMLText.scriptSafeJSON(try bundle.json())
        let title = HTMLText.escaped(bundle.title.isEmpty ? "Prototype" : bundle.title)
        let note = bundle.note.trimmingCharacters(in: .whitespacesAndNewlines)
        let fileName = HTMLText.escaped(prototypeFileName(for: bundle.title))
        var page = """
        <!doctype html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
        <meta name="color-scheme" content="light dark">
        <meta name="generator" content="Tango">
        <title>\(title)</title>
        <style>\(style)</style>
        </head>
        <body>
        <main>
        <header><h1>\(title)</h1></header>
        <div id="tango" style="aspect-ratio: \(aspect(bundle))"></div>

        """
        if !note.isEmpty {
            page += "<p class=\"note\">\(paragraphs(note))</p>\n"
        }
        if bundle.prototype != nil {
            page += """
            <section class="open">
            <button type="button" id="open-in-tango" data-filename="\(fileName)">Open in Tango</button>
            <p class="help">Open it in Tango on a Mac, or in Tango Player on an iPhone.</p>
            </section>

            """
        }
        page += """
        <figure id="qr" hidden><div class="code"></div><figcaption>Scan to open this page on a phone</figcaption></figure>
        <footer>Made with Tango</footer>
        </main>
        <script type="application/json" id="tango-bundle">
        """
        var data = Data(page.utf8)
        data.append(json)
        data.append(Data("</script>\n<script type=\"application/octet-stream\" id=\"tango-engine\">".utf8))
        data.append(Data(runtime.engineBlock.utf8))
        data.append(Data("</script>\n<script type=\"module\">".utf8))
        data.append(Data(HTMLText.scriptSafeJavaScript(runtime.player).utf8))
        data.append(Data("\nTango.boot(document.getElementById(\"tango\"))</script>\n<script>".utf8))
        data.append(Data(HTMLText.scriptSafeJavaScript(runtime.qr).utf8))
        data.append(Data(HTMLText.scriptSafeJavaScript(shell).utf8))
        data.append(Data("</script>\n</body>\n</html>\n".utf8))
        return data
    }

    /// The name the Open in Tango button saves the prototype under: the title, without what
    /// a file name cannot have.
    public static func prototypeFileName(for title: String) -> String {
        "\(fileStem(title)).\(DocumentPackage.archiveFileExtension)"
    }

    /// The page's own file name: `<Title>.html`.
    public static func pageFileName(for title: String) -> String { "\(fileStem(title)).html" }

    static func fileStem(_ title: String) -> String {
        let banned = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters).union(.newlines)
        let cleaned = title.unicodeScalars.map { banned.contains($0) ? "-" : String($0) }.joined()
            .trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: ".")))
        return cleaned.isEmpty ? "Prototype" : String(cleaned.prefix(120))
    }

    /// The screen's shape with room for the iPhone drawn around it, for the box the player
    /// sits in before it has drawn.
    private static func aspect(_ bundle: ShareBundle) -> String {
        guard bundle.width > 0, bundle.height > 0, bundle.width.isFinite, bundle.height.isFinite else { return "9 / 19" }
        let pad = 48.0
        return "\(Int((bundle.width + pad).rounded())) / \(Int((bundle.height + pad).rounded()))"
    }

    /// The note's lines, escaped, kept as lines.
    private static func paragraphs(_ text: String) -> String {
        text.components(separatedBy: .newlines).map(HTMLText.escaped).joined(separator: "<br>")
    }

    private static let style = """
    :root { color-scheme: light dark; --text: #1d1d1f; --secondary: #6e6e73; --back: #f5f5f7; --card: #fff; --accent: #0071e3; --line: rgba(0,0,0,0.1); }
    @media (prefers-color-scheme: dark) { :root { --text: #f5f5f7; --secondary: #a1a1a6; --back: #000; --card: #1c1c1e; --accent: #2997ff; --line: rgba(255,255,255,0.14); } }
    * { box-sizing: border-box; }
    html, body { margin: 0; background: var(--back); color: var(--text); }
    body { font: 15px/1.45 -apple-system, BlinkMacSystemFont, "Helvetica Neue", "Segoe UI", Roboto, sans-serif; -webkit-font-smoothing: antialiased; }
    main { max-width: 560px; margin: 0 auto; padding: 28px 20px 40px; display: flex; flex-direction: column; align-items: center; gap: 18px; }
    h1 { margin: 0; font-size: 22px; font-weight: 600; letter-spacing: -0.01em; text-align: center; }
    #tango { width: 100%; max-height: min(86vh, 980px); max-width: calc(min(86vh, 980px) * 0.5); touch-action: none; }
    .note { margin: 0; max-width: 46ch; color: var(--text); text-align: center; white-space: normal; overflow-wrap: anywhere; }
    .open { display: flex; flex-direction: column; align-items: center; gap: 6px; }
    #open-in-tango, #open-in-player { appearance: none; border: 0; border-radius: 980px; padding: 9px 20px; font: inherit; font-weight: 500; color: #fff; background: var(--accent); cursor: pointer; text-decoration: none; }
    #open-in-tango:focus-visible, #open-in-player:focus-visible { outline: 3px solid color-mix(in srgb, var(--accent) 45%, transparent); outline-offset: 2px; }
    .help, footer, figcaption { margin: 0; color: var(--secondary); font-size: 13px; text-align: center; }
    [hidden] { display: none !important; }
    #qr { margin: 8px 0 0; display: flex; flex-direction: column; align-items: center; gap: 8px; }
    #qr .code { width: 148px; height: 148px; padding: 8px; border-radius: 12px; background: #fff; color: #000; }
    #qr .code svg { display: block; width: 100%; height: 100%; }
    footer { margin-top: 6px; font-size: 12px; }
    @media (max-width: 600px) {
      main { padding: 0 0 32px; gap: 14px; }
      header { order: 1; padding: 0 20px; }
      #tango { max-width: none; max-height: none; height: 100svh; aspect-ratio: auto !important; }
      .note, .open, footer { padding: 0 20px; }
      .note { order: 2; } .open { order: 3; } footer { order: 4; }
    }
    """

    /// What the page does besides playing: saves the prototype, and offers the page to a
    /// phone. Plain script, after the player's.
    private static let shell = """

    (function () {
      "use strict";
      var touch = matchMedia("(pointer: coarse)").matches || navigator.maxTouchPoints > 0;
      var iOS = /iPad|iPhone|iPod/.test(navigator.userAgent) || (navigator.platform === "MacIntel" && navigator.maxTouchPoints > 1);

      // Open in Tango: the .tangoz the bundle carries, saved under the prototype's name. On a
      // Mac, Tango opens it; on an iPhone, the Files app hands it to Tango Player.
      var button = document.getElementById("open-in-tango");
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
