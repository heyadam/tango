import AppKit
import Foundation
import PaperEngine
import PaperModel
import PaperRender

/// Everything a shared page carries besides the player and the engine: the bundle of
/// Web/BUNDLE.md, made from a document as the Viewer plays it. `SharePage` puts it in the
/// one `.html` file File > Share as HTML… writes (`ShareSheetView`, `papertool share`).
///
/// What goes in, and what is left out:
///
/// - **document**: the whole document (`DocumentStore.fullDocument`, even with a component
///   open: `ShareModel.bundle(for:title:)`), settled as `ViewerSnapshot` settles it, from its
///   own first screen.
/// - **assets**: every asset but those only a 3D scene reads (Poly Haven's files but its
///   listings, models, HDRIs, and the pictures a scene names that no Image or Video view
///   names or can be brought by a cable: `DocumentWalk.cabled`): a cable can choose any
///   other by name while the prototype runs. Converted for browsers by `ShareMedia`; names
///   never change.
/// - **shaders**: every distinct shader source in the tree and in components, including the
///   code that last arrived by cable and shader code stored as a patch's literal text, each
///   translated (`ShaderTranslator`) or reported with its problem.
/// - **symbols**: every symbol the document can be seen to show: stored on views, named by
///   Icon patches' literal inputs, or written as literal text that names a known icon. An SF
///   Symbol is drawn as its Lucide stand-in (`SymbolSubstitution`); a Material one from the
///   SVG the document keeps; one with neither is left out, and the page draws its
///   placeholder.
/// - **catalogs** (`catalogRule`): Lucide whole unless every symbol is fixed (no Icon patch,
///   and every cable into a view's Symbol carries only literals: `DocumentWalk.cabled`), else
///   only the icons used; Material Symbols' names whole
///   when there is an Icon patch (it checks names against it), else only those used; Google
///   Fonts whole when there is a Font patch (it looks families up), else only those used.
/// - **scenes**: what `sceneBaker` gives (Web/SCENES.md).
/// - **prototype**: the `.tangoz` of the document, unless left out. With it, every asset is
///   in the page twice (converted, and as it is inside the archive).
nonisolated public struct ShareBundle: Sendable {
    public static let version = 1

    public struct Options: Sendable, Hashable {
        public var title: String
        public var note: String
        /// Whether the page carries the `.tangoz` its Open in Tango button hands over.
        public var includesPrototype: Bool

        public init(title: String, note: String = "", includesPrototype: Bool = true) {
            self.title = title
            self.note = note
            self.includesPrototype = includesPrototype
        }
    }

    /// An asset as the page gets it.
    public struct Asset: Sendable, Hashable, Encodable {
        public var type: String
        public var data: Data

        public func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(type, forKey: .type)
            try container.encode(data.base64EncodedString(), forKey: .data)
        }

        private enum CodingKeys: String, CodingKey { case type, data }
    }

    /// One shader source: translated, or the problem that keeps it off the web.
    public struct Shader: Sendable, Hashable {
        public var source: String
        public var translation: Result<ShaderTranslator.Output, ShaderTranslator.Problem>
    }

    /// A shader the web cannot run, and a view that uses it, for the share sheet to point at.
    public struct ShaderProblem: Sendable, Hashable, Identifiable {
        /// Unique among a bundle's problems: one view can use two failing sources (its own and
        /// the code a cable brought), and a view inside a component has its id in every one.
        public var id: String { "\(component?.uuidString ?? "-")/\(layer)/\(line)/\(message)" }
        public var layer: LayerID
        public var viewName: String
        /// The component the view is inside, or nil for one in the document's own tree.
        public var component: ComponentID?
        public var line: Int
        public var message: String
    }

    /// A symbol as SVG paths (`GlyphPaths`).
    public struct Symbol: Sendable, Hashable, Encodable {
        public var box: [Double]
        public var stroked: [String]
        public var filled: [String]
        public var lineWidth: Double
        /// Fill the stroked outline too: a filled SF Symbol drawn by a Lucide outline.
        public var solid: Bool

        init(_ paths: GlyphPaths, solid: Bool) {
            box = [paths.minX, paths.minY, paths.width, paths.height]
            stroked = paths.stroked
            filled = paths.filled
            lineWidth = paths.lineWidth
            self.solid = solid
        }
    }

    /// What the scene bake gives the bundle: its `scenes` section, a JSON object by asset
    /// name (Web/SCENES.md), and notes for `unsupported`.
    public struct Scenes: Sendable {
        public var json: Data
        public var notes: [String]

        public init(json: Data = Data("{}".utf8), notes: [String] = []) {
            self.json = json
            self.notes = notes
        }

        public var isEmpty: Bool {
            (try? JSONSerialization.jsonObject(with: json) as? [String: Any])?.isEmpty ?? true
        }
    }

    /// Bakes a document's 3D scenes for the web: the document as the bundle carries it and its
    /// assets. By default `SceneBake` (`Sources/PaperRender/SceneBake.swift`, Web/SCENES.md);
    /// `make(…, sceneBaker:)` or setting this puts another in its place (a test's, or none:
    /// `{ _, _ in Scenes() }`, after which the page is told scenes are not shown).
    public typealias SceneBaker = @MainActor (PaperModel.Document, [String: Data]) async throws -> Scenes
    @MainActor public static var sceneBaker: SceneBaker = { document, assets in
        let (json, notes) = try await SceneBake.bundleJSON(document: document, assets: assets)
        return Scenes(json: json, notes: notes)
    }

    public var title: String
    public var note: String
    /// The screen, in points.
    public var width: Double
    public var height: Double
    /// A picture of the first frame at twice the screen's size: a PNG, or a JPEG when the PNG
    /// would be large (a shader's gradient makes a PNG of megabytes).
    public var poster: Data?

    /// The PNG, or past `largestPNGPoster` bytes the JPEG, whichever is smaller.
    static func posterData(_ bitmap: NSBitmapImageRep) -> Data? {
        guard let png = bitmap.representation(using: .png, properties: [:]) else { return nil }
        guard png.count > largestPNGPoster,
              let jpeg = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.85]),
              jpeg.count < png.count else { return png }
        return jpeg
    }

    static let largestPNGPoster = 300_000

    /// The poster's MIME type, from its first bytes.
    public var posterType: String { poster?.first == 0xFF ? "image/jpeg" : "image/png" }
    /// document.json, as text.
    public var document: String
    public var assets: [String: Asset]
    public var shaders: [Shader]
    public var shaderProblems: [ShaderProblem]
    public var symbols: [String: Symbol]
    /// SF Symbols drawn as a Lucide stand-in.
    public var substitutedSymbols: [String]
    /// Symbols with nothing to draw them on the web.
    public var unavailableSymbols: [String]
    /// The catalogs' JSON, by name (`Catalogs.names`).
    public var catalogs: [String: String]
    public var scenes: Scenes
    /// The `.tangoz`.
    public var prototype: Data?
    /// What the web preview does not do that this prototype uses, for the page to say once.
    public var unsupported: [String]

    // MARK: Making one

    /// The bundle for `package`, played as `runtimeDocument` (the package's own document
    /// when nil). `progress` hears what is being done, such as a video being converted.
    /// Without `drawsPoster` there is no first frame to show while the page loads: for tests
    /// that do not look at it, since drawing one holds the main actor (up to most of a second
    /// for a 3D scene), and tests elsewhere count real time on it.
    @MainActor
    public static func make(
        package: DocumentPackage,
        runtimeDocument: PaperModel.Document? = nil,
        registry: PatchRegistry = .standard,
        options: Options,
        sceneBaker: SceneBaker? = nil,
        drawsPoster: Bool = true,
        progress: (String) -> Void = { _ in }
    ) async throws -> ShareBundle {
        let document = DocumentStore.settled(runtimeDocument ?? package.document, registry: registry)
        let walk = DocumentWalk(document, registry: registry.with(components: document.components))

        progress("Drawing the first frame")
        await Task.yield()
        try Task.checkCancellation()
        let poster = drawsPoster
            ? ViewerSnapshot.bitmap(of: document, assets: package.assets, registry: registry, scale: 2).flatMap(posterData)
            : nil
        let screen = document.screen.value(.size).sizeValue

        var assets: [String: Asset] = [:]
        var mediaNotes: [String] = []
        let sceneOnly = walk.sceneOnlyAssets(among: Set(package.assets.keys))
        for name in package.assets.keys.sorted() where !sceneOnly.contains(name) {
            try Task.checkCancellation()
            let data = package.assets[name]!
            if case .video = ShareMedia.kind(name: name, data: data) { progress("Converting “\(name)” for browsers") }
            let converted = try await ShareMedia.converted(name: name, data: data)
            assets[name] = Asset(type: converted.type, data: converted.data)
            for note in converted.notes where !mediaNotes.contains(note) { mediaNotes.append(note) }
        }
        try Task.checkCancellation()

        let shaders = walk.shaderSources.map { Shader(source: $0, translation: ShaderTranslator.translate($0)) }
        var problems: [ShaderProblem] = []
        for shader in shaders {
            guard case let .failure(problem) = shader.translation else { continue }
            for use in walk.shaderUses[shader.source] ?? [] {
                problems.append(ShaderProblem(
                    layer: use.layer.id, viewName: use.layer.name, component: use.component, line: problem.line, message: problem.message
                ))
            }
        }

        var symbols = resolveSymbols(walk.symbols, assets: package.assets)
        let mentioned = resolveSymbols(Dictionary(uniqueKeysWithValues: walk.mentionedSymbols.map { ($0, 400.0) }), assets: package.assets)
        symbols.entries.merge(mentioned.entries) { kept, _ in kept }
        symbols.lucide.formUnion(mentioned.lucide)
        symbols.material.formUnion(mentioned.material)

        var scenes = Scenes()
        if walk.hasScenes {
            progress("Baking 3D scenes")
            // The bake runs on the main actor (Metal and Model I/O through PaperRender): let
            // the sheet draw its progress first.
            await Task.yield()
            scenes = try await (sceneBaker ?? Self.sceneBaker)(document, package.assets)
            try Task.checkCancellation()
        }

        let prototype: Data? = options.includesPrototype ? try await Self.archived(package) : nil
        try Task.checkCancellation()
        var bundle = ShareBundle(
            title: options.title, note: options.note, width: screen.width.clampedFinite, height: screen.height.clampedFinite,
            poster: poster, document: String(decoding: try document.encoded(), as: UTF8.self),
            assets: assets, shaders: shaders, shaderProblems: problems,
            symbols: symbols.entries, substitutedSymbols: symbols.substituted, unavailableSymbols: symbols.unavailable,
            catalogs: catalogs(for: walk, symbols: symbols),
            scenes: scenes,
            prototype: prototype,
            unsupported: []
        )
        bundle.unsupported = notes(for: walk, package: package, bundle: bundle) + mediaNotes
        return bundle
    }

    /// The `.tangoz` of `package`, off the main actor: zipping the assets of a long video
    /// takes a moment.
    @concurrent
    static func archived(_ package: DocumentPackage) async throws -> Data {
        try package.archived()
    }

    // MARK: Symbols

    struct ResolvedSymbols {
        var entries: [String: Symbol] = [:]
        var substituted: [String] = []
        var unavailable: [String] = []
        /// The Lucide icons the entries draw, for trimming the catalog.
        var lucide: Set<String> = []
        var material: Set<String> = []
    }

    /// Each symbol value as paths: SF through its Lucide stand-in, Lucide from the catalog,
    /// Material from the SVG the document keeps at the weight it is shown at (or any weight).
    static func resolveSymbols(_ uses: [String: Double], assets: [String: Data]) -> ResolvedSymbols {
        var result = ResolvedSymbols()
        for (value, weight) in uses.sorted(by: { $0.key < $1.key }) {
            guard let icon = IconName(value) else { continue }
            switch icon.set {
            case .sf:
                if let substitute = SymbolSubstitution.substitute(forSF: icon.name),
                   let paths = LucideIcons.pathData(substitute.name) {
                    result.entries[value] = Symbol(paths, solid: substitute.filled)
                    result.substituted.append(value)
                    result.lucide.insert(substitute.name)
                } else {
                    result.unavailable.append(value)
                }
            case .lucide:
                if let paths = LucideIcons.pathData(icon.name) {
                    result.entries[value] = Symbol(paths, solid: false)
                    result.lucide.insert(icon.name)
                } else {
                    result.unavailable.append(value)
                }
            case .material, .materialRounded, .materialSharp:
                result.material.insert(icon.name)
                let exact = MaterialSymbols.assetName(icon, weight: weight)
                let fill = icon.filled ? "fill1" : ""
                let prefix = "\(WebAssetNames.prefix)\(icon.set.rawValue).\(icon.name)."
                let any = assets.keys.sorted().first { name in
                    guard name.hasPrefix(prefix), name.hasSuffix(".svg") else { return false }
                    let variant = name.dropFirst(prefix.count).dropLast(4)
                    return fill.isEmpty ? !variant.hasSuffix("fill1") : variant.hasSuffix(fill)
                }
                if let name = exact.flatMap({ assets[$0] != nil ? $0 : nil }) ?? any,
                   let data = assets[name], let paths = MaterialSymbols.pathData(svg: data) {
                    result.entries[value] = Symbol(paths, solid: false)
                } else {
                    result.unavailable.append(value)
                }
            }
        }
        return result
    }

    // MARK: Catalogs

    /// The catalogs as `catalogRule` trims them.
    static func catalogs(for walk: DocumentWalk, symbols: ResolvedSymbols) -> [String: String] {
        var out: [String: String] = [:]
        func whole(_ name: String) -> String? {
            Catalogs.data(name).map { String(decoding: $0, as: UTF8.self) }
        }
        func json(_ object: Any) -> String {
            let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data("{}".utf8)
            return String(decoding: data, as: UTF8.self)
        }
        func parsed(_ name: String) -> [String: Any] {
            guard let text = whole(name), let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { return [:] }
            return object
        }

        if walk.symbolsAreFixed {
            let catalog = parsed("lucide")
            let icons = (catalog["icons"] as? [String: Any] ?? [:]).filter { symbols.lucide.contains($0.key) }
            out["lucide"] = json(["version": catalog["version"] ?? "", "icons": icons, "tags": [String: String]()])
        } else {
            out["lucide"] = whole("lucide")
        }

        if walk.hasIconPatch {
            out["material-symbols"] = whole("material-symbols")
        } else {
            let rows = (parsed("material-symbols")["icons"] as? [[Any]] ?? []).filter {
                ($0.first as? String).map(symbols.material.contains) ?? false
            }
            out["material-symbols"] = json(["icons": rows])
        }

        if walk.hasFontPatch {
            out["google-fonts"] = whole("google-fonts")
        } else {
            let families = Set(walk.fontFamilies.map { $0.lowercased() })
            let rows = (parsed("google-fonts")["families"] as? [[Any]] ?? []).filter {
                ($0.first as? String).map { families.contains($0.lowercased()) } ?? false
            }
            out["google-fonts"] = json(["families": rows])
        }
        return out
    }

    /// How the catalogs were trimmed, in words, for the docs and the report.
    public static let catalogRule = """
        Lucide whole unless every symbol is fixed (no Icon patch, and every cable into a view's \
        Symbol carries only literals through choosing patches or component inputs), else the icons used; Material Symbols' names whole with an Icon patch, else those used; \
        Google Fonts whole with a Font patch, else the families used.
        """

    // MARK: What the web does not do

    static func notes(for walk: DocumentWalk, package: DocumentPackage, bundle: ShareBundle) -> [String] {
        var notes: [String] = []
        if walk.categories.contains(.ai) { notes.append("AI patches are unavailable in the web preview.") }
        if walk.capabilities.contains(.camera) { notes.append("The camera is unavailable in the web preview.") }
        if walk.capabilities.contains(.microphone) { notes.append("The microphone is unavailable in the web preview.") }
        if !walk.capabilities.isDisjoint(with: [.motion, .location]) {
            notes.append("Motion and location come from the browser, which may not have them or may ask first.")
        }
        if walk.kinds.contains("hapticFeedback") { notes.append("Haptics are not felt in a browser.") }
        if !walk.kinds.isDisjoint(with: ["networkRequest", "webSocket"]) {
            notes.append("Network requests run in the browser, under its cross-origin rules: a server that does not allow other sites refuses them.")
        }
        if walk.sceneShapesNotDrawn.contains(.ocean) { notes.append("An Ocean in a 3D scene is not drawn on the web.") }
        if walk.sceneShapesNotDrawn.contains(.light) { notes.append("Lights placed in a 3D scene do not light it on the web; the sun and the environment do.") }
        if walk.hasSceneEffectsNotDrawn {
            notes.append("Some 3D scene effects are not drawn on the web, such as fog, weather, depth of field, sun shafts, relief, color grading, coated, sheen, brushed and worn materials, models' animation, or maps set one by one (normal, ARM, emission, scatter).")
        }
        if walk.kinds.contains(PatchKind.unsplashPhoto) {
            notes.append("Unsplash photos need the key kept on the Mac, so they do not load here.")
        }
        let systemSounds = walk.soundNames.filter { package.assets[$0] == nil }
        if !systemSounds.isEmpty {
            notes.append("System sounds (\(systemSounds.sorted().joined(separator: ", "))) are not played in a browser.")
        }
        let extensions = package.document.usedExtensionIDs
        if !extensions.isEmpty {
            let names = package.carried.filter { extensions.contains($0.id) }.map(\.name).sorted()
            let list = names.isEmpty ? extensions.sorted() : names
            notes.append("Extensions (\(list.joined(separator: ", "))) travel in the prototype file but do not run in the web preview.")
        }
        let failing = bundle.shaders.compactMap { shader -> ShaderTranslator.Problem? in
            if case let .failure(problem) = shader.translation { return problem }
            return nil
        }
        if let first = failing.first {
            let count = failing.count == 1 ? "A shader" : "\(failing.count) shaders"
            notes.append("\(count) cannot run on the web and show\(failing.count == 1 ? "s" : "") the view without the effect (\(first.description)).")
        }
        if !bundle.substitutedSymbols.isEmpty {
            let count = bundle.substitutedSymbols.count
            notes.append("\(count) SF Symbol\(count == 1 ? " is" : "s are") drawn as \(count == 1 ? "a similar open icon" : "similar open icons") (Lucide).")
        }
        if !bundle.unavailableSymbols.isEmpty {
            let count = bundle.unavailableSymbols.count
            notes.append("\(count) symbol\(count == 1 ? " has" : "s have") no web equivalent and show\(count == 1 ? "s" : "") a placeholder: \(bundle.unavailableSymbols.prefix(5).joined(separator: ", "))\(count > 5 ? "…" : "").")
        }
        notes += videoNotes(for: walk, package: package)
        if walk.hasScenes {
            if bundle.scenes.isEmpty, bundle.scenes.notes.isEmpty {
                notes.append("3D scenes are not shown in the web preview.")
            }
            notes += bundle.scenes.notes
        }
        return notes
    }

    /// Video views the page cannot play: one whose source is a web address (the page is one
    /// file and fetches nothing), and one whose source a cable chooses, which may be one.
    static func videoNotes(for walk: DocumentWalk, package: DocumentPackage) -> [String] {
        func quoted(_ views: [String]) -> String {
            let names = views.map { "“\($0)”" }
            return names.count <= 2 ? names.joined(separator: " and ") : names.dropLast().joined(separator: ", ") + " and " + names.last!
        }
        var notes: [String] = []
        let web = walk.videoSources.filter { source in
            source.names?.contains { package.assets[$0] == nil && DocumentWalk.isWebAddress($0) } ?? false
        }.map(\.view)
        if !web.isEmpty {
            notes.append(web.count == 1
                ? "The video in \(quoted(web)) plays from a web address and is not in the page. Import the clip into the document to share it."
                : "The videos in \(quoted(web)) play from web addresses and are not in the page. Import the clips into the document to share them.")
        }
        let cabled = walk.videoSources.filter { $0.names == nil }.map(\.view)
        if !cabled.isEmpty {
            notes.append(cabled.count == 1
                ? "The video in \(quoted(cabled)) is chosen by a cable; one from a web address does not play in the page."
                : "The videos in \(quoted(cabled)) are chosen by cables; one from a web address does not play in the page.")
        }
        return notes
    }

    // MARK: As JSON

    /// The bundle as Web/BUNDLE.md writes it.
    public func json() throws -> Data {
        var out = Data()
        try writeJSON(into: &out)
        return out
    }

    /// The bundle's JSON, a field at a time, each piece through `transform` (the page makes
    /// it safe in a `<script>`, `HTMLText.scriptSafeJSON`). Large bytes (assets, the prototype)
    /// are written as base64 in pieces, never whole, and cancellation is checked between them.
    func writeJSON<Sink: PageSink>(into sink: inout Sink, poster includesPoster: Bool = true, transform: (Data) -> Data = { $0 }) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var first = true
        func key(_ name: String) throws {
            var data = Data((first ? "{" : ",").utf8)
            first = false
            data.append(try encoder.encode(name))
            data.append(0x3A)
            try sink.append(data)
        }
        func field(_ name: String, _ value: some Encodable) throws {
            try key(name)
            try sink.append(transform(try encoder.encode(value)))
        }
        try field("version", Self.version)
        try field("title", title)
        try field("note", note)
        try field("width", width)
        try field("height", height)
        if includesPoster, let poster {
            try key("poster")
            try sink.append(Data("\"data:\(posterType);base64,".utf8))
            try Self.appendBase64(poster, to: &sink)
            try sink.append(Data("\"".utf8))
        }
        try field("document", document)
        try key("assets")
        try sink.append(Data("{".utf8))
        for (index, name) in assets.keys.sorted().enumerated() {
            try Task.checkCancellation()
            let asset = assets[name]!
            var head = Data((index > 0 ? "," : "").utf8)
            head.append(transform(try encoder.encode(name)))
            head.append(Data(":{\"data\":\"".utf8))
            try sink.append(head)
            try Self.appendBase64(asset.data, to: &sink)
            var tail = Data("\",\"type\":".utf8)
            tail.append(transform(try encoder.encode(asset.type)))
            tail.append(0x7D)
            try sink.append(tail)
        }
        try sink.append(Data("}".utf8))
        try field("shaders", shaders.map(ShaderEntry.init))
        try field("symbols", symbols)
        try field("catalogs", catalogs)
        // The scene bake's own JSON, as it made it.
        try key("scenes")
        try sink.append(transform(scenes.isEmpty ? Data("{}".utf8) : scenes.json))
        if let prototype {
            try Task.checkCancellation()
            try key("prototype")
            try sink.append(Data("\"".utf8))
            try Self.appendBase64(prototype, to: &sink)
            try sink.append(Data("\"".utf8))
        }
        try field("unsupported", unsupported)
        try sink.append(Data("}".utf8))
    }

    /// `data` as base64, three quarters of a megabyte at a time. Base64 has no character a
    /// `<script>` or JSON string must escape.
    static func appendBase64<Sink: PageSink>(_ data: Data, to sink: inout Sink) throws {
        let chunk = 3 * 262_144
        var start = data.startIndex
        while start < data.endIndex {
            let end = data.index(start, offsetBy: chunk, limitedBy: data.endIndex) ?? data.endIndex
            try sink.append(data[start..<end].base64EncodedData())
            start = end
        }
    }

    /// A shader as the bundle writes it.
    private struct ShaderEntry: Encodable {
        var source: String
        var fragment: String?
        var uniforms: [UniformEntry]?
        var readsContent: Bool?
        var readsBehind: Bool?
        var animates: Bool?
        var problem: String?

        init(_ shader: Shader) {
            source = shader.source
            switch shader.translation {
            case let .success(output):
                fragment = output.fragment
                uniforms = output.uniforms.map(UniformEntry.init)
                readsContent = output.readsContent
                readsBehind = output.readsBehind
                animates = output.animates
            case let .failure(problem):
                self.problem = problem.description
            }
        }
    }

    private struct UniformEntry: Encodable {
        var name: String
        var input: String
        var kind: String
        var `default`: UniformDefault

        init(_ uniform: ShaderTranslator.Uniform) {
            name = uniform.name
            input = uniform.input
            kind = uniform.kind.rawValue
            `default` = UniformDefault(uniform.defaultValue, kind: uniform.kind)
        }
    }

    /// A uniform's default: a number, a bool, or 2 to 4 numbers.
    enum UniformDefault: Encodable, Equatable {
        case number(Double)
        case bool(Bool)
        case numbers([Double])

        init(_ value: Value, kind: ShaderSource.Kind) {
            switch kind {
            // No translated shader has a texture input (`ShaderTranslator.translate` refuses one).
            case .float, .int, .texture: self = .number(value.numberValue.clampedFinite)
            case .bool: self = .bool(value.boolValue)
            case .float2:
                let point = value.pointValue
                self = .numbers([point.x, point.y].map(\.clampedFinite))
            case .float3:
                let color = value.colorValue
                self = .numbers([color.red, color.green, color.blue].map(\.clampedFinite))
            case .float4:
                let color = value.colorValue
                self = .numbers([color.red, color.green, color.blue, color.alpha].map(\.clampedFinite))
            }
        }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.singleValueContainer()
            switch self {
            case let .number(number): try container.encode(number)
            case let .bool(bool): try container.encode(bool)
            case let .numbers(numbers): try container.encode(numbers)
            }
        }
    }

}

/// What a document holds that the bundle cares about, found in one pass over its tree, its
/// components and their graphs.
nonisolated struct DocumentWalk {
    struct ShaderUseSite { var layer: Layer; var component: ComponentID? }

    /// Distinct shader sources, in the order first met.
    private(set) var shaderSources: [String] = []
    private(set) var shaderUses: [String: [ShaderUseSite]] = [:]
    /// Symbol values, each with the weight it is first shown at.
    private(set) var symbols: [String: Double] = [:]
    /// Names of icons found anywhere in the document's text (`scanned`), which a cable may
    /// bring to a view in ways the walk does not follow. Given an entry when one can be drawn,
    /// not counted in the notes.
    private(set) var mentionedSymbols: Set<String> = []
    private(set) var fontFamilies: Set<String> = []
    private(set) var kinds: Set<String> = []
    private(set) var categories: Set<PatchCategory> = []
    private(set) var capabilities: Set<DeviceCapability> = []
    private(set) var soundNames: Set<String> = []
    private(set) var hasIconPatch = false
    private(set) var hasFontPatch = false
    /// No cable reaches a view's Symbol, so the symbols are only the ones stored or named.
    private(set) var symbolsAreFixed = true
    private(set) var hasScenes = false
    /// The shapes scenes hold that the page does not draw: an Ocean, a Light.
    private(set) var sceneShapesNotDrawn: Set<SceneObject.Shape> = []
    /// A scene stores fog, depth of field, sun shafts, relief or a map of its own, which
    /// the page does not draw. (One a cable alone turns on is not seen here.)
    private(set) var hasSceneEffectsNotDrawn = false
    /// Asset names scenes read (models, environments, textures).
    private(set) var sceneNames: Set<String> = []
    /// Asset names views other than scenes name (Image, Video): stored, or the literals a
    /// cable of literals can bring them.
    private(set) var viewNames: Set<String> = []
    /// No cable can bring an Image or Video view a name the document does not hold as a
    /// literal. When one can, it may name any picture, so none is left out for a scene.
    private(set) var assetNamesAreFixed = true

    /// A Video view and the sources it can play: stored, or what cables bring it (nil when a
    /// cable can bring anything).
    struct VideoSource: Equatable {
        var view: String
        var names: Set<String>?
    }

    private(set) var videoSources: [VideoSource] = []

    init(_ document: PaperModel.Document, registry: PatchRegistry) {
        let parts: [(root: Layer, graph: Graph, component: ComponentID?)] =
            [(document.screen, document.graph, nil)] + document.components.map { ($0.root, $0.graph, $0.id) }
        for part in parts {
            let layers = part.root.flattened
            for layer in layers { visit(layer, component: part.component) }
            visit(part.graph, layers: Dictionary(layers.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }), registry: registry)
            for layer in layers { visitComponentInputs(layer) }
        }
        mentionedSymbols = Self.scanned((try? document.encoded()).map { String(decoding: $0, as: UTF8.self) } ?? "")
            .subtracting(symbols.keys)
        let graphs = parts.map { (graph: $0.graph, component: $0.component) }
        var uses: [ComponentID: [ComponentUse]] = [:]
        for part in parts {
            for layer in part.root.flattened { if let use = layer.component { uses[use.id, default: []].append(use) } }
        }
        symbolsAreFixed = symbolsAreFixed
            && !Self.cabled(into: LayerProperty.symbol.rawValue, graphs, uses: uses, registry: registry).values.contains(.open)
        // What cables bring Image and Video views, for the assets kept and the videos' notes.
        let videos = Self.cabled(into: LayerProperty.video.rawValue, graphs, uses: uses, registry: registry)
        for cabled in Array(Self.cabled(into: LayerProperty.image.rawValue, graphs, uses: uses, registry: registry).values) + Array(videos.values) {
            switch cabled {
            case .open: assetNamesAreFixed = false
            case let .literals(texts): viewNames.formUnion(texts)
            }
        }
        for part in parts {
            for layer in part.root.flattened where layer.kind == .video {
                switch videos[layer.id] {
                case .open?: videoSources.append(VideoSource(view: layer.name, names: nil))
                case let .literals(texts)?: videoSources.append(VideoSource(view: layer.name, names: texts))
                case nil:
                    let stored = layer.value(.video).textValue
                    if !stored.isEmpty { videoSources.append(VideoSource(view: layer.name, names: [stored])) }
                }
            }
        }
        if document.screen.flattened.contains(where: { $0.kind == .camera })
            || document.components.contains(where: { $0.root.flattened.contains { $0.kind == .camera } }) {
            capabilities.insert(.camera)
        }
    }

    private mutating func addShader(_ source: String, layer: Layer?, component: ComponentID?) {
        guard !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if !shaderSources.contains(source) { shaderSources.append(source) }
        if let layer { shaderUses[source, default: []].append(ShaderUseSite(layer: layer, component: component)) }
    }

    private mutating func addSymbol(_ value: String, weight: Double) {
        let value = value.trimmingCharacters(in: .whitespaces)
        guard IconName(value) != nil, symbols[value] == nil else { return }
        symbols[value] = weight.isFinite ? weight : 400
    }

    private mutating func visit(_ layer: Layer, component: ComponentID?) {
        if let shader = layer.shader {
            addShader(shader.source, layer: layer, component: component)
            if let arriving = shader.arriving { addShader(arriving, layer: layer, component: component) }
        }
        if layer.kind == .symbol || layer.properties[.symbol] != nil {
            addSymbol(layer.value(.symbol).textValue, weight: layer.value(.fontWeight).numberValue)
        }
        if layer.kind == .text || layer.kind == .textField {
            let family = layer.value(.fontFamily).textValue
            if !family.isEmpty { fontFamilies.insert(family) }
        }
        if let image = layer.properties[.image]?.textValue, !image.isEmpty { viewNames.insert(image) }
        if let video = layer.properties[.video]?.textValue, !video.isEmpty { viewNames.insert(video) }
        if let scene = layer.scene {
            hasScenes = true
            if let file = scene.environmentFile { sceneNames.insert(file) }
            if ["fogDensity", "aperture", "sunShafts", "vignette", "bounceLight", "contactShade", "rain", "snow", "wetness", "snowCover", "mistDensity"].contains(where: { (scene.values[$0]?.numberValue ?? 0) > 0 })
                || ["saturation", "contrast", "bloomThreshold"].contains(where: { (scene.values[$0]?.numberValue ?? 1) != 1 })
                || (scene.values["toneMap"]?.textValue ?? "ACES") != "ACES" {
                hasSceneEffectsNotDrawn = true
            }
            for object in scene.objects {
                if ["heightMap", "normalMap", "armMap", "emissionMap", "scatterMask"].contains(where: { !(object.values[$0]?.textValue ?? "").isEmpty }) {
                    hasSceneEffectsNotDrawn = true
                }
                if ["clearcoat", "sheen", "anisotropy", "surfaceGrain", "scratches", "fingerprints", "edgeWear", "subsurface"].contains(where: { (object.values[$0]?.numberValue ?? 0) > 0 })
                    || ["animationProgress", "animationSecond", "animationBlend"].contains(where: { (object.values[$0]?.numberValue ?? 0) > 0 }) {
                    hasSceneEffectsNotDrawn = true
                }
                if object.shape == .ocean || object.shape == .light { sceneShapesNotDrawn.insert(object.shape) }
                if let model = object.model { sceneNames.insert(model) }
                if let model = object.modelName { sceneNames.insert(model) }
                if let texture = object.textureName { sceneNames.insert(texture) }
            }
        }
    }

    /// A component instance's input values may name icons too.
    private mutating func visitComponentInputs(_ layer: Layer) {
        for value in layer.component?.inputs.values.map({ $0 }) ?? [] { literal(value) }
        for value in layer.shader?.inputs.values.map({ $0 }) ?? [] { literal(value) }
    }

    /// Literal text that names an icon: `set:name`, or an SF Symbol with a Lucide stand-in
    /// (so an ordinary word is not taken for one).
    private mutating func literal(_ value: Value) {
        switch value {
        case let .array(items): items.forEach { literal($0) }
        case let .object(fields): fields.values.forEach { literal($0) }
        case let .text(raw):
            // A list a Split Text patch may take apart.
            let pieces = raw.split(whereSeparator: { $0 == "," || $0 == "\n" })
            if pieces.count > 1 { pieces.forEach { literal(text: String($0)) } }
            literal(text: raw)
        default: break
        }
    }

    private mutating func literal(text raw: String) {
        let text = raw.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, text.count <= 80, !text.contains(" "), let icon = IconName(text) else { return }
        switch icon.set {
        case .sf: if SymbolSubstitution.substitute(forSF: icon.name) != nil, text.contains(".") || SymbolSubstitution.table[text] != nil { addSymbol(text, weight: 400) }
        case .lucide: if icon.isKnown { addSymbol(text, weight: 400) }
        default: if icon.isKnown { addSymbol(text, weight: 400) }
        }
    }

    private mutating func visit(_ graph: Graph, layers: [LayerID: Layer], registry: PatchRegistry) {
        let viewOf = Dictionary(graph.nodes.compactMap { node in node.layerID.map { (node.id, $0) } }, uniquingKeysWith: { a, _ in a })
        for node in graph.nodes {
            kinds.insert(node.kind)
            if let definition = registry.definition(node.kind) {
                categories.insert(definition.category)
                if let capability = definition.capability { capabilities.insert(capability) }
            }
            for value in node.inputs.values {
                literal(value)
                // Shader code kept as a literal, to be cabled into a shader view's Code.
                if case let .text(text) = value, text.contains("shader("), text.contains("float4") {
                    addShader(text, layer: nil, component: nil)
                }
            }
            switch node.kind {
            case PatchKind.icon:
                hasIconPatch = true
                symbolsAreFixed = false
                let named = IconName.forPatch(
                    set: node.inputs["set"]?.textValue ?? IconSet.lucide.displayName,
                    name: node.inputs["name"]?.textValue ?? "heart",
                    filled: node.inputs["filled"]?.boolValue ?? false
                )
                // At the weight of the first view it feeds.
                let fed = graph.connections.filter { $0.from.node == node.id }.compactMap { viewOf[$0.to.node].flatMap { layers[$0] } }
                if let named { addSymbol(named.value, weight: fed.first?.value(.fontWeight).numberValue ?? 400) }
            case PatchKind.font:
                hasFontPatch = true
                if let family = node.inputs["family"]?.textValue { fontFamilies.insert(family) }
            case "playSound":
                soundNames.insert(node.inputs["sound"]?.textValue ?? "Tink")
            default:
                break
            }
        }
    }

    /// Every token of `text` that names an icon: an SF Symbol with a Lucide stand-in (after its
    /// suffixes come off, `SymbolSubstitution.substitute`), or a known `lucide:`/`material…:`
    /// name. Tokens are split at anything a name cannot hold (quotes, commas, spaces, lines),
    /// since a list of names may be one string. Over-inclusion costs a few hundred bytes an
    /// icon; a missing one shows as a placeholder.
    static func scanned(_ text: String) -> Set<String> {
        var found: Set<String> = []
        func allowed(_ c: Character) -> Bool { c.isLetter || c.isNumber || c == "." || c == ":" || c == "-" || c == "_" }
        for token in text.split(whereSeparator: { !allowed($0) }) where token.count <= 80 {
            // A JSON escape before a token (`\nheart`) leaves an `n` or `t` on it: try without.
            for candidate in [String(token)] + (token.count > 1 && "ntr".contains(token.first!) ? [String(token.dropFirst())] : []) {
                let name = candidate.trimmingCharacters(in: CharacterSet(charactersIn: ".:-_"))
                guard !name.isEmpty, let icon = IconName(name) else { continue }
                switch icon.set {
                case .sf:
                    if !name.contains(":"), SymbolSubstitution.substitute(forSF: name) != nil { found.insert(name) }
                default:
                    if icon.isKnown { found.insert(name) }
                }
            }
        }
        return found
    }

    /// Patches whose text output is one of the texts they are given (a choice, a held value,
    /// a piece of a list or of a text split at commas): fed only literals, they show nothing
    /// the literals do not name.
    static let choosing: Set<String> = ["if", "optionPicker", "value", "sampleHold", "loopOverArray", "loopSelect", "filterArray", "splitText"]

    /// What cables into a view's port can bring it.
    enum Cabled: Equatable {
        /// Anything: a name the document need not hold as a literal.
        case open
        /// Only these texts, literals the document holds.
        case literals(Set<String>)
    }

    /// What cables bring each view's `port` (a Symbol, an Image, a Video), by view. A cable
    /// from a `choosing` patch fed only literals (through others like it) or from a
    /// component's input that no cable reaches on any instance brings only those literals
    /// (the patches' texts, or the instances' values); any other cable is `.open`.
    static func cabled(
        into port: String, _ graphs: [(graph: Graph, component: ComponentID?)],
        uses: [ComponentID: [ComponentUse]] = [:], registry: PatchRegistry
    ) -> [LayerID: Cabled] {
        func key(_ component: ComponentID, _ port: String) -> String { component.uuidString + "/" + port }
        var cabledInputs: Set<String> = []
        for (graph, _) in graphs {
            let nodes = Dictionary(graph.nodes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            for connection in graph.connections {
                if let target = nodes[connection.to.node], target.isInstance, let component = target.componentID {
                    cabledInputs.insert(key(component, connection.to.port))
                }
            }
        }
        let plain: Set<PortType> = [.number, .bool, .pulse, .color, .point, .size]
        func closed(
            _ node: PatchNode, _ graph: Graph, _ component: ComponentID?, _ nodes: [NodeID: PatchNode],
            depth: Int, texts: inout Set<String>
        ) -> Bool {
            if node.kind == PatchKind.componentInput {
                guard let component, !cabledInputs.contains(key(component, node.id.uuidString)) else { return false }
                for use in uses[component] ?? [] { use.inputs[node.id.uuidString].map { texts.formUnion(Self.texts(in: $0)) } }
                for value in node.inputs.values { texts.formUnion(Self.texts(in: value)) }
                return true
            }
            guard depth < 16, choosing.contains(node.kind) else { return false }
            // The pieces `literal` reads are those between commas or lines.
            if node.kind == "splitText", ![",", "\n"].contains(node.inputs["separator"]?.textValue ?? ",") { return false }
            let definition = registry.definition(node.kind)
            for connection in graph.connections where connection.to.node == node.id {
                if case let .fixed(type)? = definition?.inputs.first(where: { $0.id == connection.to.port })?.type, plain.contains(type) { continue }
                guard let source = nodes[connection.from.node],
                      closed(source, graph, component, nodes, depth: depth + 1, texts: &texts) else { return false }
            }
            for value in node.inputs.values { texts.formUnion(Self.texts(in: value)) }
            return true
        }
        var result: [LayerID: Cabled] = [:]
        for (graph, component) in graphs {
            let nodes = Dictionary(graph.nodes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            for connection in graph.connections where connection.to.port == port {
                guard let target = nodes[connection.to.node], target.kind == PatchKind.view, !target.isInstance,
                      let layer = target.layerID, result[layer] != .open else { continue }
                var texts: Set<String> = []
                guard let source = nodes[connection.from.node],
                      closed(source, graph, component, nodes, depth: 0, texts: &texts) else {
                    result[layer] = .open
                    continue
                }
                if case let .literals(known)? = result[layer] { texts.formUnion(known) }
                result[layer] = .literals(texts)
            }
        }
        return result
    }

    /// The texts a value holds: itself, and the pieces of a list a Split Text patch may take apart.
    static func texts(in value: Value) -> Set<String> {
        switch value {
        case let .array(items): return items.reduce(into: []) { $0.formUnion(texts(in: $1)) }
        case let .object(fields): return fields.values.reduce(into: []) { $0.formUnion(texts(in: $1)) }
        case let .text(raw):
            var found: Set<String> = [raw]
            for piece in raw.split(whereSeparator: { $0 == "," || $0 == "\n" }) {
                found.insert(piece.trimmingCharacters(in: .whitespaces))
            }
            return found
        default: return []
        }
    }

    /// Whether a Video view's source is a web address, as the Mac plays one (`VideoFiles.url`).
    static func isWebAddress(_ source: String) -> Bool {
        guard let url = URL(string: source), let scheme = url.scheme?.lowercased() else { return false }
        return (scheme == "https" || scheme == "http") && url.host != nil
    }

    /// The assets only 3D scenes read: Poly Haven's files, models and HDRIs by their type,
    /// and the pictures a scene names that no other view names, nor can be brought by a cable.
    func sceneOnlyAssets(among names: Set<String>) -> Set<String> {
        let sceneTypes: Set<String> = ["usdz", "usd", "usda", "usdc", "obj", "glb", "gltf", "fbx", "ply", "stl", "abc", "hdr", "exr"]
        return names.filter { name in
            // A Poly Haven listing stays: the Poly Haven patches choose from it (Web/SCENES.md).
            if name.hasPrefix(PolyHaven.assetPrefix + "list.") { return false }
            if name.hasPrefix(PolyHaven.assetPrefix) { return true }
            if sceneTypes.contains((name as NSString).pathExtension.lowercased()) { return true }
            return assetNamesAreFixed && sceneNames.contains(name) && !viewNames.contains(name)
        }
    }
}
