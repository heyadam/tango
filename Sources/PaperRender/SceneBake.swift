import CoreGraphics
import Foundation
import ImageIO
import Metal
import PaperEngine
import PaperModel
import simd

/// What a shared page needs to draw a document's scene views that a browser cannot work
/// out for itself, made here on the Mac through the very code the Mac draws with: the
/// shapes' meshes, every model's parts as `SceneModels` reads them (meshes, where each
/// stands, what it is made of, its picture), the maps materials name, each HDRI as the
/// prefilter blurs it, and the noise clouds are worn by. The format is `Web/SCENES.md`;
/// the page's renderer is `Web/player/src/scene/`.
///
/// The presets' skies are functions of direction in the shader, and the shader's
/// reflectance is Karis's analytic fit, so neither needs a table here.
public enum SceneBake {
    public static let version = 1
    /// The widest HDRI given to the page, sharp (what a mirror shows): a larger one is halved
    /// down to this, a quarter of the bytes of a 1K one.
    public static let mostRadianceWidth = 512
    /// The same for an HDRI some scene shows behind it (`backdrop`), where it fills the view.
    public static let mostBackdropWidth = 1024
    /// The widest material picture given to the page: larger ones are shrunk.
    public static let mostPictureWidth = 2048
    /// How long the document is run to find what its cables bring its scenes (an HDRI a
    /// Poly Haven patch chooses, a model a picker names).
    public static let runSeconds = 1.0

    // MARK: Where files are

    /// Where the files a scene names are: as `LayerRenderer.modelURL`, `environmentURL`,
    /// `textureFiles` and `modelMaps` have them. A host passes its `SceneAssetClient`'s
    /// (`fetches: false`): `Files(model: client.model, environment: client.environment,
    /// texture: client.texture, modelMaps: client.modelMaps)`.
    public struct Files {
        public var model: (String) -> URL?
        public var environment: (String) -> URL?
        public var texture: (String) -> PolyHaven.TextureSet<URL>?
        public var modelMaps: (String) -> PolyHaven.TextureSet<URL>?

        public init(
            model: @escaping (String) -> URL?, environment: @escaping (String) -> URL?,
            texture: @escaping (String) -> PolyHaven.TextureSet<URL>?, modelMaps: @escaping (String) -> PolyHaven.TextureSet<URL>?
        ) {
            self.model = model
            self.environment = environment
            self.texture = texture
            self.modelMaps = modelMaps
        }

        /// The package's own assets, then the Poly Haven files kept on this Mac
        /// (`PolyHavenFiles.defaultFolder`), never the network: what `SceneAssetClient`
        /// finds with `fetches: false`. Assets are written to `folder` to be read.
        public static func package(_ package: DocumentPackage, folder: URL, polyHaven: URL? = SceneBake.polyHavenFolder) -> Files {
            let assets = package.assets
            var written: [String: URL] = [:]
            func file(_ asset: String) -> URL? {
                if let known = written[asset] { return known }
                if let data = assets[asset] {
                    // The asset's own name keeps its extension, which tells Model I/O and the
                    // texture loader what it is; anything else in it is left out.
                    let safe = String(asset.map { $0.isLetter || $0.isNumber || $0 == "." || $0 == "_" || $0 == "-" ? $0 : "_" })
                    let url = folder.appendingPathComponent(safe.isEmpty ? "asset" : safe)
                    do {
                        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                        try data.write(to: url)
                    } catch { return nil }
                    written[asset] = url
                    return url
                }
                guard asset.hasPrefix(PolyHaven.assetPrefix), !asset.contains("/"), let polyHaven else { return nil }
                let url = polyHaven.appendingPathComponent(asset)
                return FileManager.default.fileExists(atPath: url.path) ? url : nil
            }
            func set(_ names: PolyHaven.TextureSet<String>) -> PolyHaven.TextureSet<URL> {
                PolyHaven.TextureSet(baseColor: names.baseColor.flatMap(file), normal: names.normal.flatMap(file), arm: names.arm.flatMap(file))
            }
            return Files(
                model: { name in file(PolyHaven.Name(name)?.modelAsset ?? name) },
                environment: { name in file(PolyHaven.Name(name)?.hdriAsset ?? name) },
                texture: { name in
                    if let poly = PolyHaven.Name(name) { return set(poly.textureAssets) }
                    return file(name).map { PolyHaven.TextureSet(baseColor: $0) }
                },
                modelMaps: { name in PolyHaven.Name(name).map { set($0.modelMaps) } }
            )
        }
    }

    /// Where Poly Haven's files are kept on this Mac (`PolyHavenFiles.defaultFolder`).
    public nonisolated static var polyHavenFolder: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Tango/PolyHaven", isDirectory: true)
    }

    // MARK: The section

    /// Bytes as the page reads them: base64, compressed with raw DEFLATE when `deflated`
    /// (the page inflates with `DecompressionStream("deflate-raw")`). With `planes` n, the
    /// bytes were first dealt into n planes (every n-th byte, from the first, then from the
    /// second…), each written as the difference from the byte before it in the plane, modulo
    /// 256: pixels of four bytes deflate a fifth to a quarter smaller so.
    public struct Blob: Codable, Equatable, Sendable {
        /// How many bytes there are once inflated (and put back together).
        public var bytes: Int
        public var deflated: Bool
        public var planes: Int?
        public var data: String
    }

    /// Triangles: `vertices` points of 20 bytes, then `indices` (u16, or u32 when
    /// `index32`). A point is its position as three u16 across `low`…`high`, two bytes of
    /// nothing, its normal as three i16 (−32767…32767 is −1…1), two bytes of nothing, and
    /// its picture coordinates as two u16 across `uvLow`…`uvHigh`.
    public struct Mesh: Codable, Equatable, Sendable {
        public var vertices: Int
        public var indices: Int
        public var index32: Bool
        public var low: [Float]
        public var high: [Float]
        public var uvLow: [Float]
        public var uvHigh: [Float]
        public var data: Blob
    }

    /// One part of a model, as `ScenePart` holds it.
    public struct Part: Codable, Equatable, Sendable {
        public var mesh: String
        /// From the mesh's space to the object's, sixteen numbers column by column.
        public var transform: [Float]
        /// Linear red, green, blue, as the file gives it; nil when it gives none.
        public var color: [Float]?
        public var metalness: Float?
        public var roughness: Float?
        /// The key in `textures` of the picture of its color (sRGB).
        public var picture: String?
    }

    public struct Model: Codable, Equatable, Sendable {
        public var parts: [Part]
        /// Why nothing of it is drawn, in words for the person.
        public var problem: String?
    }

    /// A material's maps, each a key in `textures`: color (sRGB), a normal map (green up),
    /// ambient occlusion, roughness and metalness in red, green and blue.
    public struct Material: Codable, Equatable, Sendable {
        public var baseColor: String?
        public var normal: String?
        public var arm: String?
    }

    /// A picture file as it is stored (PNG or JPEG).
    public struct Picture: Codable, Equatable, Sendable {
        public var type: String
        public var width: Int
        public var height: Int
        public var data: String
    }

    /// An HDRI as the scene shader reads it: equirectangular (across from −z round through
    /// +x, down from straight up), rows from the top, each pixel a little-endian u32 in GL's
    /// `RGB9_E5` (`UNSIGNED_INT_5_9_9_9_REV`). `radiance` is the sharp picture, `blurred`
    /// its five prefiltered levels one after another (`blurredWidth` × `blurredHeight`,
    /// then halves), level n for roughness (n + 1) / 5.
    public struct Environment: Codable, Equatable, Sendable {
        public var format: String
        public var width: Int
        public var height: Int
        public var radiance: Blob
        public var blurredWidth: Int
        public var blurredHeight: Int
        public var levels: Int
        public var blurred: Blob
    }

    /// The clouds' noise: `size`³ RGBA8 texels, x fastest, then y, then z.
    public struct Volume: Codable, Equatable, Sendable {
        public var size: Int
        public var format: String
        public var data: Blob
    }

    /// The `scenes` part of a shared page's bundle (`Web/BUNDLE.md`, `Web/SCENES.md`).
    public struct Section: Codable, Equatable, Sendable {
        public var version = SceneBake.version
        /// Each shape made in code (`SceneObject.Shape` raw values) to its mesh.
        public var shapes: [String: String] = [:]
        public var meshes: [String: Mesh] = [:]
        /// By the name a scene gives (`polyhaven:<id>@1k` or an asset's name), and by the
        /// asset's own name.
        public var models: [String: Model] = [:]
        /// A Texture's maps by the name a scene gives; a Poly Haven model's own normal and
        /// ARM maps by the model's name.
        public var materials: [String: Material] = [:]
        public var modelMaps: [String: Material] = [:]
        public var textures: [String: Picture] = [:]
        /// By the name a scene's Environment gives, and by the asset's own name.
        public var environments: [String: Environment] = [:]
        /// Only when some scene has a cloud.
        public var cloudNoise: Volume?

        public init() {}

        /// The section as JSON, compact, keys sorted.
        public func jsonData() throws -> Data {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            return try encoder.encode(self)
        }

        /// The section as `JSONSerialization` objects, for a bundle built that way.
        public func jsonObject() throws -> [String: Any] {
            (try JSONSerialization.jsonObject(with: try jsonData()) as? [String: Any]) ?? [:]
        }

        /// The bytes the page decodes, by what they are.
        public var sizes: (meshes: Int, textures: Int, environments: Int, noise: Int) {
            func base64(_ text: String) -> Int { text.utf8.count }
            return (
                meshes.values.reduce(0) { $0 + base64($1.data.data) },
                textures.values.reduce(0) { $0 + base64($1.data) },
                // An environment named twice is one bake: counted once.
                Dictionary(environments.values.map { ($0.radiance.data, $0) }, uniquingKeysWith: { a, _ in a }).values
                    .reduce(0) { $0 + base64($1.radiance.data) + base64($1.blurred.data) },
                cloudNoise.map { base64($0.data.data) } ?? 0
            )
        }
    }

    // MARK: Baking

    /// Everything the document's scenes can show, ready for the page, and the notes for
    /// the bundle's `unsupported` list (an HDRI not on this Mac, a model that cannot be read).
    /// `files` finds what scenes name; by default the package's assets and this Mac's
    /// Poly Haven files.
    public static func bundleSection(for package: DocumentPackage, files: Files? = nil) async -> (section: Section, notes: [String]) {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("TangoSceneBake-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var baker = Baker(files: files ?? .package(package, folder: folder))
        let scenes = Self.scenes(in: package)
        guard !scenes.isEmpty else { return (Section(), []) }
        baker.bake(scenes, assets: package.assets)
        return (baker.section, baker.notes)
    }

    /// The same for `ShareBundle.sceneBaker`'s shape (a document and its assets): the
    /// section as compact JSON, and the notes.
    /// `ShareBundle.sceneBaker = { let baked = try await SceneBake.bundleJSON(document: $0, assets: $1); return .init(json: baked.json, notes: baked.notes) }`
    public static func bundleJSON(document: PaperModel.Document, assets: [String: Data], files: Files? = nil) async throws -> (json: Data, notes: [String]) {
        let (section, notes) = await bundleSection(for: DocumentPackage(document: document, assets: assets), files: files)
        return (try section.jsonData(), notes)
    }

    /// The scenes of every scene view: as the document stores them (every screen and
    /// component), and as the first `runSeconds` of running it make them, with what cables
    /// bring. A Poly Haven listing the document keeps is answered from it, as a host does.
    public static func scenes(in package: DocumentPackage) -> [SceneUse] {
        var found: [SceneUse] = []
        func keep(_ scene: SceneUse) { if !found.contains(scene) { found.append(scene) } }
        for layer in package.document.screen.flattened { if let scene = layer.scene { keep(scene) } }
        for component in package.document.components {
            for layer in component.root.flattened { if let scene = layer.scene { keep(scene) } }
        }
        guard !found.isEmpty else { return [] }
        let runtime = Runtime(document: package.document)
        var asked: [NetworkRequest] = []
        runtime.requestHandler = { asked.append($0) }
        func walk(_ layer: ResolvedLayer) {
            if let scene = layer.scene { keep(scene) }
            layer.children.forEach(walk)
        }
        let ticks = Int(runSeconds * 60)
        for tick in 0...ticks {
            _ = runtime.tick(dt: 1.0 / 60)
            for request in asked {
                let listing = request.origin == nil && request.service == PolyHaven.service ? PolyHaven.listingKind(of: request.url) : nil
                if let listing, let kept = package.assets[PolyHaven.listingAsset(listing)] {
                    runtime.complete(request.id, with: NetworkResponse(status: 200, body: kept, headers: ["content-type": "application/json"]))
                } else {
                    runtime.complete(request.id, with: NetworkResponse(status: 0, error: "Nothing is fetched while a page is made."))
                }
            }
            asked = []
            if tick % 6 == 0 || tick == ticks { walk(runtime.resolved) }
        }
        return found
    }

    // MARK: The baker

    struct Baker {
        let files: Files
        var section = Section()
        var notes: [String] = []
        /// Mesh ids by the geometry they were read from.
        var geometries: [UInt64: String] = [:]
        /// Texture keys by file and use.
        var pictures: [String: String] = [:]
        var environmentsByFile: [URL: Environment] = [:]
        /// Keys of models' pictures by the texture read back.
        var modelPictures: [ObjectIdentifier: String] = [:]

        init(files: Files) { self.files = files }

        mutating func note(_ text: String) { if !notes.contains(text) { notes.append(text) } }

        mutating func bake(_ scenes: [SceneUse], assets: [String: Data]) {
            for shape in SceneObject.Shape.builtIn {
                // A cloud is marched through a box; an emitter's copies are shapes of their own.
                guard let mesh = SceneMesh.shape(shape == .cloud ? .box : shape) else { continue }
                let id = "shape." + (shape == .cloud ? "box" : shape.rawValue)
                if section.meshes[id] == nil { section.meshes[id] = SceneBake.mesh(mesh) }
                section.shapes[shape.rawValue] = id
            }
            var modelNames: [String] = []
            var textureNames: [String] = []
            var environmentNames: [String] = []
            var backdrops: Set<String> = []
            var clouds = false
            func add(_ name: String?, to list: inout [String]) {
                guard let name, !name.isEmpty, !list.contains(name) else { return }
                list.append(name)
            }
            for scene in scenes {
                add(scene.environmentFile, to: &environmentNames)
                if let file = scene.environmentFile, scene.value("backdrop").boolValue { backdrops.insert(file) }
                for object in scene.objects {
                    if object.shape == .cloud { clouds = true }
                    if object.shape == .model || object.shape == .particles { add(object.modelName, to: &modelNames) }
                    if object.shape != .cloud { add(object.textureName, to: &textureNames) }
                }
            }
            // Every model and HDRI the document carries, by its own name: a cable can name
            // any of them while the page runs.
            for name in assets.keys.sorted() {
                let suffix = (name as NSString).pathExtension.lowercased()
                if SceneModels.extensions.contains(suffix) { add(name, to: &modelNames) }
                if suffix == "hdr" { add(name, to: &environmentNames) }
            }
            for name in modelNames { bakeModel(name) }
            for name in textureNames { bakeMaterial(name) }
            for name in environmentNames { bakeEnvironment(name, behind: backdrops.contains(name)) }
            if clouds {
                if let noise = SceneBake.cloudNoise() {
                    section.cloudNoise = noise
                } else {
                    note("Clouds in 3D scenes could not be prepared, so they are not shown.")
                }
            }
        }

        // MARK: Models

        mutating func bakeModel(_ name: String) {
            guard let url = files.model(name) else {
                if PolyHaven.Name(name) != nil {
                    note("The 3D model “\(name)” was not on this Mac when the page was made, so it is not shown.")
                }
                return
            }
            guard let rendering = SceneRendering.shared else {
                note("3D models could not be prepared on this Mac, so they are not shown.")
                return
            }
            let read = rendering.models.model(at: url)
            var model = Model(parts: [], problem: read.problem)
            if let problem = read.problem { note("The 3D model “\(name)” is not shown: \(problem)") }
            var made = 0
            for part in read.parts {
                let key = part.geometry.id
                let mesh: String
                if let known = geometries[key] {
                    mesh = known
                } else {
                    mesh = "model.\(url.lastPathComponent).\(made)"
                    made += 1
                    guard let baked = SceneBake.mesh(part.geometry) else { continue }
                    section.meshes[mesh] = baked
                    geometries[key] = mesh
                }
                var picture: String?
                if let texture = part.picture {
                    if let known = modelPictures[ObjectIdentifier(texture)] {
                        picture = known
                    } else if let baked = SceneBake.picture(from: texture) {
                        let id = "model.\(url.lastPathComponent).picture.\(modelPictures.count)"
                        section.textures[id] = baked
                        modelPictures[ObjectIdentifier(texture)] = id
                        picture = id
                    }
                }
                model.parts.append(Part(
                    mesh: mesh, transform: SceneBake.numbers(part.transform),
                    color: part.color.map { [$0.x, $0.y, $0.z] }, metalness: part.metalness, roughness: part.roughness, picture: picture
                ))
            }
            section.models[name] = model
            if let poly = PolyHaven.Name(name) {
                section.models[poly.modelAsset] = model
                if let maps = files.modelMaps(name), !maps.all.isEmpty {
                    let material = bakeMaps(maps)
                    section.modelMaps[name] = material
                    section.modelMaps[poly.modelAsset] = material
                }
            }
        }

        // MARK: Materials

        mutating func bakeMaterial(_ name: String) {
            guard let maps = files.texture(name), !maps.all.isEmpty else {
                if PolyHaven.Name(name) != nil {
                    note("The texture “\(name)” was not on this Mac when the page was made: its objects show their own color.")
                }
                return
            }
            section.materials[name] = bakeMaps(maps)
        }

        mutating func bakeMaps(_ maps: PolyHaven.TextureSet<URL>) -> Material {
            Material(
                baseColor: maps.baseColor.flatMap { bakeFile($0) },
                normal: maps.normal.flatMap { bakeFile($0) },
                arm: maps.arm.flatMap { bakeFile($0) }
            )
        }

        /// A picture file, by its name: as it is stored when the page can read it and it is
        /// not too large, else drawn again as PNG or JPEG.
        mutating func bakeFile(_ url: URL) -> String? {
            let key = url.lastPathComponent
            if let known = pictures[key] { return known }
            guard let data = try? Data(contentsOf: url), data.count <= SceneTextures.mostBytes,
                  let picture = SceneBake.picture(fromFile: data)
            else {
                note("The picture “\(key)” a 3D scene shows could not be read.")
                return nil
            }
            section.textures[key] = picture
            pictures[key] = key
            return key
        }

        // MARK: Environments

        mutating func bakeEnvironment(_ name: String, behind: Bool) {
            guard let url = files.environment(name) else {
                note("The HDRI “\(name)” was not on this Mac when the page was made: its scene is lit as the Studio is.")
                return
            }
            let baked: Environment?
            let widest = behind ? SceneBake.mostBackdropWidth : SceneBake.mostRadianceWidth
            if let known = environmentsByFile[url], known.width >= min(widest, known.width * 2) {
                baked = known
            } else {
                baked = SceneBake.environment(at: url, widest: widest)
                if let baked { environmentsByFile[url] = baked }
            }
            guard let baked else {
                note("The HDRI “\(name)” could not be read: its scene is lit as the Studio is.")
                return
            }
            section.environments[name] = baked
            if let poly = PolyHaven.Name(name) { section.environments[poly.hdriAsset] = baked }
        }
    }

    // MARK: Meshes

    static func numbers(_ matrix: simd_float4x4) -> [Float] {
        (0..<4).flatMap { column in (0..<4).map { matrix[column][$0] } }
    }

    static func mesh(_ mesh: SceneMesh) -> Mesh {
        packed(positions: mesh.positions, normals: mesh.normals, uvs: mesh.uvs, indices: mesh.indices)
    }

    /// A geometry the GPU holds, read back: what the Mac draws, point for point.
    static func mesh(_ geometry: SceneGeometry) -> Mesh? {
        let count = geometry.vertices.length / SceneGeometry.stride
        guard count > 0, geometry.indices.length >= geometry.indexCount * 4 else { return nil }
        let floats = geometry.vertices.contents().assumingMemoryBound(to: Float.self)
        var positions: [SIMD3<Float>] = [], normals: [SIMD3<Float>] = [], uvs: [SIMD2<Float>] = []
        positions.reserveCapacity(count)
        normals.reserveCapacity(count)
        uvs.reserveCapacity(count)
        for index in 0..<count {
            let at = floats.advanced(by: index * 8)
            positions.append(SIMD3(at[0], at[1], at[2]))
            normals.append(SIMD3(at[3], at[4], at[5]))
            uvs.append(SIMD2(at[6], at[7]))
        }
        let indices = Array(UnsafeBufferPointer(start: geometry.indices.contents().assumingMemoryBound(to: UInt32.self), count: geometry.indexCount))
        return packed(positions: positions, normals: normals, uvs: uvs, indices: indices)
    }

    static func packed(positions: [SIMD3<Float>], normals: [SIMD3<Float>], uvs: [SIMD2<Float>], indices: [UInt32]) -> Mesh {
        var low = SIMD3<Float>(repeating: .infinity), high = SIMD3<Float>(repeating: -.infinity)
        var uvLow = SIMD2<Float>(repeating: .infinity), uvHigh = SIMD2<Float>(repeating: -.infinity)
        for point in positions { low = simd_min(low, point); high = simd_max(high, point) }
        for uv in uvs { uvLow = simd_min(uvLow, uv); uvHigh = simd_max(uvHigh, uv) }
        if positions.isEmpty { low = .zero; high = .zero }
        if uvs.isEmpty { uvLow = .zero; uvHigh = .zero }
        func unit(_ value: Float, _ low: Float, _ high: Float) -> UInt16 {
            guard high > low else { return 0 }
            return UInt16(min(max(((value - low) / (high - low) * 65535).rounded(), 0), 65535))
        }
        func signed(_ value: Float) -> Int16 { Int16(min(max((value * 32767).rounded(), -32767), 32767)) }
        let index32 = positions.count > 65535
        var bytes = Data(capacity: positions.count * 20 + indices.count * (index32 ? 4 : 2))
        func put<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { bytes.append(contentsOf: $0) } }
        for index in positions.indices {
            let p = positions[index], n = normals[index], uv = uvs[index]
            put(unit(p.x, low.x, high.x)); put(unit(p.y, low.y, high.y)); put(unit(p.z, low.z, high.z)); put(UInt16(0))
            put(signed(n.x)); put(signed(n.y)); put(signed(n.z)); put(Int16(0))
            put(unit(uv.x, uvLow.x, uvHigh.x)); put(unit(uv.y, uvLow.y, uvHigh.y))
        }
        for index in indices {
            if index32 { put(index) } else { put(UInt16(truncatingIfNeeded: index)) }
        }
        return Mesh(
            vertices: positions.count, indices: indices.count, index32: index32,
            low: [low.x, low.y, low.z], high: [high.x, high.y, high.z], uvLow: [uvLow.x, uvLow.y], uvHigh: [uvHigh.x, uvHigh.y],
            data: blob(bytes)
        )
    }

    /// Bytes as base64, deflated when that is smaller; dealt into `planes` first (`Blob`).
    static func blob(_ bytes: Data, planes: Int = 1) -> Blob {
        let planes = planes > 1 && bytes.count % planes == 0 ? planes : 1
        let dealt = planes > 1 ? deal(bytes, into: planes) : bytes
        if let deflated = try? (dealt as NSData).compressed(using: .zlib) as Data, deflated.count < bytes.count {
            return Blob(bytes: bytes.count, deflated: true, planes: planes > 1 ? planes : nil, data: deflated.base64EncodedString())
        }
        return Blob(bytes: bytes.count, deflated: false, planes: nil, data: bytes.base64EncodedString())
    }

    /// Every `planes`-th byte together, each the difference from the one before it.
    static func deal(_ bytes: Data, into planes: Int) -> Data {
        let count = bytes.count / planes
        var out = [UInt8](repeating: 0, count: bytes.count)
        bytes.withUnsafeBytes { raw in
            for plane in 0..<planes {
                var last: UInt8 = 0
                for index in 0..<count {
                    let value = raw[index * planes + plane]
                    out[plane * count + index] = value &- last
                    last = value
                }
            }
        }
        return Data(out)
    }

    /// The bytes of a blob again; for tests.
    static func bytes(of blob: Blob) -> Data? {
        guard var data = Data(base64Encoded: blob.data) else { return nil }
        if blob.deflated {
            guard let inflated = try? (data as NSData).decompressed(using: .zlib) as Data else { return nil }
            data = inflated
        }
        guard let planes = blob.planes, planes > 1 else { return data }
        let count = data.count / planes
        var out = [UInt8](repeating: 0, count: data.count)
        for plane in 0..<planes {
            var last: UInt8 = 0
            for index in 0..<count {
                last = last &+ data[plane * count + index]
                out[index * planes + plane] = last
            }
        }
        return Data(out)
    }

    // MARK: Pictures

    /// A file the page can read as it is, or the same picture drawn again as one.
    static func picture(fromFile data: Data) -> Picture? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let isPNG = data.starts(with: [0x89, 0x50, 0x4E, 0x47]), isJPEG = data.starts(with: [0xFF, 0xD8, 0xFF])
        if (isPNG || isJPEG), image.width <= mostPictureWidth, image.height <= mostPictureWidth {
            return Picture(type: isPNG ? "image/png" : "image/jpeg", width: image.width, height: image.height, data: data.base64EncodedString())
        }
        return encode(image, opaque: image.alphaInfo == .none || image.alphaInfo == .noneSkipLast || image.alphaInfo == .noneSkipFirst)
    }

    /// What a model's picture holds on the GPU, read back: the pixels the Mac draws.
    static func picture(from texture: MTLTexture) -> Picture? {
        guard let rendering = SceneRendering.shared, texture.textureType == .type2D else { return nil }
        let formats: [MTLPixelFormat: Bool] = [.rgba8Unorm: false, .rgba8Unorm_srgb: false, .bgra8Unorm: true, .bgra8Unorm_srgb: true]
        guard let swapped = formats[texture.pixelFormat] else { return nil }
        let width = texture.width, height = texture.height
        guard let bytes = read(texture, level: 0, bytesPerPixel: 4, rendering: rendering) else { return nil }
        var pixels = [UInt8](bytes)
        var opaque = true
        for index in stride(from: 0, to: pixels.count, by: 4) {
            if swapped { pixels.swapAt(index, index + 2) }
            if pixels[index + 3] < 255 { opaque = false }
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(
                  width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGBitmapInfo(rawValue: (opaque ? CGImageAlphaInfo.noneSkipLast : CGImageAlphaInfo.last).rawValue),
                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
              ) else { return nil }
        return encode(image, opaque: opaque)
    }

    /// JPEG when nothing shows through, else PNG; no wider than `mostPictureWidth`.
    static func encode(_ image: CGImage, opaque: Bool) -> Picture? {
        var image = image
        let largest = max(image.width, image.height)
        if largest > mostPictureWidth {
            let scale = Double(mostPictureWidth) / Double(largest)
            let width = max(Int((Double(image.width) * scale).rounded()), 1), height = max(Int((Double(image.height) * scale).rounded()), 1)
            guard let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return nil }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            guard let shrunk = context.makeImage() else { return nil }
            image = shrunk
        }
        let data = NSMutableData()
        let type = opaque ? "public.jpeg" : "public.png"
        guard let destination = CGImageDestinationCreateWithData(data, type as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, opaque ? [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary : nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return Picture(type: opaque ? "image/jpeg" : "image/png", width: image.width, height: image.height, data: (data as Data).base64EncodedString())
    }

    // MARK: Reading the GPU back

    /// One level of a texture (2D or 3D, any storage) as bytes, rows (and slices) packed.
    static func read(_ texture: MTLTexture, level: Int, bytesPerPixel: Int, rendering: SceneRendering) -> Data? {
        let width = max(texture.width >> level, 1), height = max(texture.height >> level, 1)
        let depth = texture.textureType == .type3D ? max(texture.depth >> level, 1) : 1
        let row = width * bytesPerPixel, image = row * height
        let device = rendering.compiler.device
        guard let buffer = device.makeBuffer(length: image * depth, options: .storageModeShared),
              let commands = rendering.compiler.queue.makeCommandBuffer(), let blit = commands.makeBlitCommandEncoder()
        else { return nil }
        blit.copy(
            from: texture, sourceSlice: 0, sourceLevel: level, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
            sourceSize: MTLSize(width: width, height: height, depth: depth),
            to: buffer, destinationOffset: 0, destinationBytesPerRow: row, destinationBytesPerImage: image
        )
        blit.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        guard commands.status == .completed else { return nil }
        return Data(bytes: buffer.contents(), count: image * depth)
    }

    // MARK: The clouds' noise

    /// The noise the Mac's compute kernel made (`cloud_noise`), read back.
    static func cloudNoise() -> Volume? {
        guard let rendering = SceneRendering.shared,
              let bytes = read(rendering.cloudNoise, level: 0, bytesPerPixel: 4, rendering: rendering) else { return nil }
        return Volume(size: SceneRendering.cloudNoiseSize, format: "rgba8", data: blob(bytes, planes: 4))
    }

    // MARK: Environments

    /// An HDRI read and prefiltered as the Mac draws it (`SceneEnvironments`), read back.
    static func environment(at url: URL, widest: Int = mostRadianceWidth) -> Environment? {
        guard let rendering = SceneRendering.shared,
              let made = rendering.environments.environment(at: url, waits: true) else { return nil }
        // The sharp picture at most `mostRadianceWidth` across: one of its mips.
        var level = 0
        while made.radiance.width >> level > widest, level + 1 < made.radiance.mipmapLevelCount { level += 1 }
        guard made.radiance.pixelFormat == .rgba16Float, made.blurred.pixelFormat == .rgba16Float,
              let sharp = read(made.radiance, level: level, bytesPerPixel: 8, rendering: rendering) else { return nil }
        var blurred = Data()
        for index in 0..<SceneEnvironment.levels {
            guard let bytes = read(made.blurred, level: index, bytesPerPixel: 8, rendering: rendering) else { return nil }
            blurred.append(sharedExponent(halves: bytes))
        }
        return Environment(
            format: "rgb9e5", width: max(made.radiance.width >> level, 1), height: max(made.radiance.height >> level, 1),
            radiance: blob(sharedExponent(halves: sharp), planes: 4),
            blurredWidth: made.blurred.width, blurredHeight: made.blurred.height, levels: SceneEnvironment.levels,
            blurred: blob(blurred, planes: 4)
        )
    }

    /// RGBA16F pixels as RGB9_E5 ones.
    static func sharedExponent(halves: Data) -> Data {
        let count = halves.count / 8
        var out = Data(count: count * 4)
        halves.withUnsafeBytes { raw in
            let values = raw.bindMemory(to: Float16.self)
            out.withUnsafeMutableBytes { target in
                let words = target.bindMemory(to: UInt32.self)
                for index in 0..<count {
                    words[index] = rgb9e5(Float(values[index * 4]), Float(values[index * 4 + 1]), Float(values[index * 4 + 2])).littleEndian
                }
            }
        }
        return out
    }

    /// Three numbers of light in GL's shared-exponent format (OpenGL ES 3.0, 3.8.3.2).
    static func rgb9e5(_ red: Float, _ green: Float, _ blue: Float) -> UInt32 {
        let mantissaBits: Float = 9, bias: Float = 15
        let most: Float = 65408
        func clamp(_ value: Float) -> Float { value.isFinite ? min(max(value, 0), most) : 0 }
        let r = clamp(red), g = clamp(green), b = clamp(blue)
        let largest = max(r, g, b)
        guard largest > 0 else { return 0 }
        var exponent = max(-bias - 1, floor(log2(largest))) + 1 + bias
        var scale = pow(2, exponent - bias - mantissaBits)
        if (largest / scale + 0.5).rounded(.down) == 512 {
            exponent += 1
            scale *= 2
        }
        func part(_ value: Float) -> UInt32 { UInt32(min((value / scale + 0.5).rounded(.down), 511)) }
        return part(r) | part(g) << 9 | part(b) << 18 | UInt32(exponent) << 27
    }

    /// RGB9_E5 back to light; for tests.
    static func light(rgb9e5 word: UInt32) -> SIMD3<Float> {
        let scale = pow(Float(2), Float(Int(word >> 27) - 15 - 9))
        return SIMD3(Float(word & 511), Float(word >> 9 & 511), Float(word >> 18 & 511)) * scale
    }
}
