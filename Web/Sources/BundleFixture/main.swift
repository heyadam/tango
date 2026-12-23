// Writes the bundle a shared page carries (`Web/BUNDLE.md`) for a gallery example or a
// `.tango` file, on the Mac, so the web player can be tried before the app exports one:
//
//   swift run --package-path Web --scratch-path Web/.build-mac BundleFixture <doc|gallery id> <out.json>
//
// Then `node Web/tools/make-page.mjs <out.json> Web/dist/engine.wasm <page.html>`.
// What only Swift knows goes in here: shaders translated to GLSL, SF Symbols' Lucide
// stand-ins as path data, and the engine's catalogs. No poster and no `.tangoz`.

import Foundation
import PaperEngine
import PaperGallery
import PaperModel

let arguments = CommandLine.arguments.dropFirst()
guard arguments.count == 2, let input = arguments.first, let output = arguments.last else {
    FileHandle.standardError.write(Data("usage: BundleFixture <doc.tango|gallery id> <out.json>\n".utf8))
    exit(2)
}

// MARK: The document

let url: URL
let title: String
if let item = Gallery.item(input), let found = item.url {
    url = found
    title = item.title
} else {
    url = URL(fileURLWithPath: input)
    title = url.deletingPathExtension().lastPathComponent
}
let package: DocumentPackage
do {
    package = try DocumentPackage(contentsOf: url)
} catch {
    FileHandle.standardError.write(Data("Could not open \(input): \(error)\n".utf8))
    exit(1)
}
let documentText: String
if let text = try? String(contentsOf: url.appendingPathComponent(DocumentPackage.documentFileName), encoding: .utf8) {
    documentText = text
} else {
    documentText = String(decoding: try package.document.encoded(), as: UTF8.self)
}

/// What the document's JSON holds: every string, every shader view's source, every `kind`
/// (patches', views'), to say what the web cannot run.
struct Found {
    var strings = Set<String>()
    var shaderSources = Set<String>()
    var kinds = Set<String>()

    mutating func walk(_ value: Any) {
        if let text = value as? String {
            strings.insert(text)
        } else if let array = value as? [Any] {
            for item in array { walk(item) }
        } else if let object = value as? [String: Any] {
            if let shader = object["shader"] as? [String: Any], let source = shader["source"] as? String, !source.isEmpty {
                shaderSources.insert(source)
            }
            if let kind = object["kind"] as? String { kinds.insert(kind) }
            for item in object.values { walk(item) }
        }
    }
}
var found = Found()
found.walk(try JSONSerialization.jsonObject(with: Data(documentText.utf8)))
let strings = found.strings, shaderSources = found.shaderSources, kinds = found.kinds

// The screen's size, as the first frame has it.
let runtime = Runtime(document: package.document)
runtime.tick(dt: 0)
let screen = runtime.resolved.size

// MARK: Assets

func mimeType(_ name: String) -> String {
    switch (name as NSString).pathExtension.lowercased() {
    case "png": "image/png"
    case "jpg", "jpeg": "image/jpeg"
    case "gif": "image/gif"
    case "webp": "image/webp"
    case "heic": "image/heic"
    case "svg": "image/svg+xml"
    case "mov", "mp4", "m4v": "video/mp4"
    case "ttf": "font/ttf"
    case "otf": "font/otf"
    case "json": "application/json"
    case "mp3": "audio/mpeg"
    case "m4a", "aac": "audio/mp4"
    case "wav": "audio/wav"
    case "usdz": "model/vnd.usdz+zip"
    default: "application/octet-stream"
    }
}

var assets: [String: Any] = [:]
for (name, data) in package.assets {
    assets[name] = ["type": mimeType(name), "data": data.base64EncodedString()]
}

// MARK: Shaders

func json(_ value: Value) -> Any {
    switch value {
    case let .number(n): n.isFinite ? n : 0
    case let .bool(b), let .pulse(b): b
    case let .color(c): [c.red, c.green, c.blue, c.alpha]
    case let .point(p): [p.x, p.y]
    case let .size(s): [s.width, s.height]
    case let .text(t): t
    default: 0
    }
}

var shaders: [[String: Any]] = []
for source in shaderSources.sorted() {
    switch ShaderTranslator.translate(source) {
    case let .success(output):
        shaders.append([
            "source": source, "fragment": output.fragment,
            "uniforms": output.uniforms.map { uniform -> [String: Any] in
                ["name": uniform.name, "input": uniform.input, "kind": uniform.kind.rawValue, "default": json(uniform.defaultValue)]
            },
            "readsContent": output.readsContent, "readsBehind": output.readsBehind, "animates": output.animates,
        ])
    case let .failure(problem):
        shaders.append(["source": source, "problem": problem.description])
    }
}

// MARK: Symbols

func entry(_ paths: GlyphPaths, solid: Bool) -> [String: Any] {
    ["box": [paths.minX, paths.minY, paths.width, paths.height], "stroked": paths.stroked, "filled": paths.filled,
     "lineWidth": paths.lineWidth, "solid": solid]
}

var symbols: [String: Any] = [:]
let sfName = /^[a-z0-9]+(\.[a-z0-9]+)*$/
for text in strings {
    var name = text.trimmingCharacters(in: .whitespaces)
    // "sf:heart.fill" is an SF Symbol too; the page looks it up by its bare name.
    if name.hasPrefix("sf:") { name.removeFirst(3) }
    if name.hasPrefix("lucide:") {
        let icon = String(name.dropFirst("lucide:".count))
        if let paths = LucideIcons.pathData(icon) { symbols[name] = entry(paths, solid: false) }
    } else if name.hasPrefix("material"), let icon = IconName(name), icon.set.isMaterial {
        // A Material glyph the document keeps, at the weight it was kept at.
        for weight in stride(from: 100.0, through: 900, by: 100) {
            if let asset = MaterialSymbols.assetName(icon, weight: weight), let svg = package.assets[asset],
               let paths = MaterialSymbols.pathData(svg: svg) {
                symbols[name] = entry(paths, solid: false)
                break
            }
        }
    } else if name.wholeMatch(of: sfName) != nil, let substitute = SymbolSubstitution.substitute(forSF: name),
              let paths = LucideIcons.pathData(substitute.name) {
        symbols[name] = entry(paths, solid: substitute.filled)
    }
}

// MARK: Catalogs

let catalogFolder = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("Sources/PaperEngine/Catalogs")
var catalogs: [String: String] = [:]
for name in Catalogs.names {
    let file = catalogFolder.appendingPathComponent("\(name).json")
    guard let text = try? String(contentsOf: file, encoding: .utf8) else {
        FileHandle.standardError.write(Data("No catalog at \(file.path)\n".utf8))
        exit(1)
    }
    catalogs[name] = text
}

// MARK: What the web cannot do

var unsupported: [String] = []
if kinds.contains(where: { $0.hasPrefix("ai") && $0.dropFirst(2).first?.isUppercase == true }) {
    unsupported.append("AI patches report that they are unavailable.")
}
if kinds.contains("javascript") {
    unsupported.append("JavaScript patches do not run on the web yet.")
}
if !shaders.filter({ $0["problem"] != nil }).isEmpty {
    unsupported.append("Some shader views show their fill: their shader does not run on the web.")
}

let bundle: [String: Any] = [
    "version": 1, "title": title, "note": "",
    "width": screen.width, "height": screen.height,
    "document": documentText, "assets": assets, "shaders": shaders, "symbols": symbols,
    "catalogs": catalogs, "scenes": [String: Any](), "unsupported": unsupported,
]
let data = try JSONSerialization.data(withJSONObject: bundle, options: [.sortedKeys, .withoutEscapingSlashes])
try data.write(to: URL(fileURLWithPath: output))
print("\(output): \(data.count) bytes, \(package.assets.count) assets, \(shaders.count) shaders, \(symbols.count) symbols")
