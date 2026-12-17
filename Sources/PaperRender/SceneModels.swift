import Foundation
import Metal
import MetalKit
import ModelIO
import PaperEngine
import PaperModel
import simd

/// Reads model files (USDZ and the other USD kinds, OBJ) for scene views, through Model
/// I/O, and keeps what it read. A model of any size is fitted into one unit, centered, so
/// it shows without tuning. Each mesh in the file is a part with the color, metalness and
/// roughness its material gives, and the picture of its color when the file carries one.
///
/// A file comes from a document, which may come from anywhere: it is refused when it is
/// larger than `mostBytes` or has more than `mostTriangles` triangles, and a file that
/// cannot be read draws nothing. Reading itself is Model I/O's.
final class SceneModels {
    nonisolated static let mostBytes = 256 * 1024 * 1024
    nonisolated static let mostTriangles = 4_000_000
    /// The most points all the parts of a model hold together.
    nonisolated static let mostPoints = 8_000_000
    /// The extensions of the files a scene can show.
    nonisolated static let extensions: Set<String> = ["usdz", "usd", "usda", "usdc", "obj"]

    nonisolated struct Model {
        var surface: SceneSpace.Model?
        var parts: [ScenePart] = []
        var bufferBytes: Int {
            parts.reduce(0) { sum, part in
                let g = part.geometry
                let geometry = g.vertices.length + g.indices.length + g.corners.length
                let maps = [part.picture, part.normalMap, part.armMap, part.emissionMap, part.heightMap, part.scatterMask]
                return sum + geometry + maps.reduce(0) { $0 + ($1?.allocatedSize ?? 0) }
            }
        }
        /// Why nothing of it is drawn, in words for the person, or nil.
        var problem: String?
    }

    private let device: MTLDevice
    private var models: [URL: Model] = [:]
    private var order: [URL] = []
    private var loading: Set<URL> = []
    private static let worker = DispatchQueue(label: "tango.scene.models", qos: .userInitiated)

    init(device: MTLDevice) {
        self.device = device
    }

    /// Recordings and snapshots always wait. Live hosts can present the rest
    /// of the scene while Model I/O and buffer preparation run on a serial queue.
    func model(at url: URL) -> Model { model(at: url, waits: true) ?? Model() }

    func model(at url: URL, waits: Bool) -> Model? {
        if let known = models[url] {
            if order.last != url { order.removeAll { $0 == url }; order.append(url) }
            return known
        }
        if waits {
            let result = Self.load(url, device: device)
            keep(result, at: url)
            return result
        }
        guard loading.insert(url).inserted else { return nil }
        Self.worker.async { [weak self, device] in
            let result = autoreleasepool { Self.load(url, device: device) }
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.loading.remove(url)
                if self.models[url] == nil { self.keep(result, at: url) }
                NotificationCenter.default.post(name: SceneEnvironments.didLoad, object: url)
            }
        }
        return nil
    }

    private func keep(_ model: Model, at url: URL) {
        models[url] = model
        order.append(url)
        // A single procedural edit can contain 32 small parts. A fixed 12-file
        // cache evicted the next part needed on every fresh camera snapshot.
        // Keep the old limit for large assets and bound the extra geometry.
        var bytes = models.values.reduce(0) { $0 + $1.bufferBytes }
        while order.count > 32 || (order.count > 12 && bytes > 64 * 1024 * 1024) {
            bytes -= models.removeValue(forKey: order.removeFirst())?.bufferBytes ?? 0
        }
    }

    nonisolated private static func load(_ url: URL, device: MTLDevice) -> Model {
        guard SceneModels.extensions.contains(url.pathExtension.lowercased()) else {
            return Model(problem: "A scene shows USDZ, USD and OBJ files.")
        }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size > 0 else { return Model(problem: "The file is empty or missing.") }
        guard size <= SceneModels.mostBytes else { return Model(problem: "The file is too large for a scene.") }
        guard MDLAsset.canImportFileExtension(url.pathExtension.lowercased()) else {
            return Model(problem: "This kind of file cannot be read here.")
        }
        let asset = MDLAsset(url: url, vertexDescriptor: nil, bufferAllocator: nil)
        asset.loadTextures()
        let meshes = (asset.childObjects(of: MDLMesh.self) as? [MDLMesh]) ?? []
        guard !meshes.isEmpty else { return Model(problem: "There is nothing in the file a scene can draw.") }

        let layout = MDLVertexDescriptor()
        layout.attributes[0] = MDLVertexAttribute(name: MDLVertexAttributePosition, format: .float3, offset: 0, bufferIndex: 0)
        layout.attributes[1] = MDLVertexAttribute(name: MDLVertexAttributeNormal, format: .float3, offset: 12, bufferIndex: 0)
        layout.attributes[2] = MDLVertexAttribute(name: MDLVertexAttributeTextureCoordinate, format: .float2, offset: 24, bufferIndex: 0)
        layout.layouts[0] = MDLVertexBufferLayout(stride: SceneGeometry.stride)

        var read: [(mesh: SceneMesh, transform: simd_float4x4, material: MDLMaterial?, frames: [simd_float4x4], key: ObjectIdentifier)] = []
        var triangles = 0
        var points = 0
        // Limit the whole file to 60k poses and each track to 30 samples per
        // second for 60 seconds. Longer clips use a coarser uniform spacing.
        let duration = asset.endTime - asset.startTime
        let intervals = duration > 0 && duration.isFinite
            ? min(1800, max(0, 60000 / meshes.count - 1), max(1, (duration * 30).rounded(.up).whole)) : 0
        for mesh in meshes {
            let named = (mesh.vertexDescriptor.attributes as? [MDLVertexAttribute])?.map(\.name) ?? []
            if !named.contains(MDLVertexAttributeNormal) {
                mesh.addNormals(withAttributeNamed: MDLVertexAttributeNormal, creaseThreshold: 0.5)
            }
            mesh.vertexDescriptor = layout
            guard let buffer = mesh.vertexBuffers.first, mesh.vertexCount > 0 else { continue }
            let count = mesh.vertexCount
            guard buffer.length >= count * SceneGeometry.stride else { continue }
            var base = SceneMesh()
            let vertexMap = buffer.map()
            withExtendedLifetime(vertexMap) {
                let bytes = vertexMap.bytes
                base.positions.reserveCapacity(count)
                for index in 0..<count {
                    let numbers = bytes.advanced(by: index * SceneGeometry.stride).assumingMemoryBound(to: Float.self)
                    var normal = SIMD3(numbers[3], numbers[4], numbers[5])
                    let length = simd_length(normal)
                    normal = length.isFinite && length > 1e-6 ? normal / length : SIMD3(0, 1, 0)
                    // A picture's rows run downwards and a model's coordinates upwards.
                    base.add(SIMD3(numbers[0], numbers[1], numbers[2]), normal, SIMD2(numbers[6], 1 - numbers[7]))
                }
            }
            let transform = MDLTransform.globalTransform(with: mesh, atTime: asset.startTime)
            var frames: [simd_float4x4] = []
            if intervals > 0 {
                frames = (0...intervals).map { i in
                    let time = asset.startTime + duration * (Double(i) / Double(intervals))
                    return MDLTransform.globalTransform(with: mesh, atTime: time)
                }
            }
            for case let submesh as MDLSubmesh in mesh.submeshes ?? [] where submesh.geometryType == .triangles {
                let indices = submesh.indexBuffer(asIndexType: .uint32)
                let indexCount = submesh.indexCount - submesh.indexCount % 3
                guard indexCount > 0, indices.length >= indexCount * 4 else { continue }
                triangles += indexCount / 3
                guard triangles <= SceneModels.mostTriangles else { return Model(problem: "The model has too many triangles for a scene.") }
                // A part holds only the points its own triangles use: a mesh cut into many
                // parts is not copied whole into each.
                let indexMap = indices.map()
                let part: SceneMesh? = withExtendedLifetime(indexMap) {
                    let numbers = UnsafeBufferPointer(start: indexMap.bytes.assumingMemoryBound(to: UInt32.self), count: indexCount)
                    guard numbers.allSatisfy({ Int($0) < count }) else { return nil }
                    var part = SceneMesh()
                    var moved: [UInt32: UInt32] = [:]
                    part.indices.reserveCapacity(indexCount)
                    for index in numbers {
                        if let known = moved[index] {
                            part.indices.append(known)
                        } else {
                            let place = Int(index)
                            let new = part.add(base.positions[place], base.normals[place], base.uvs[place])
                            moved[index] = new
                            part.indices.append(new)
                        }
                    }
                    return part
                }
                guard let part else { continue }
                points += part.positions.count
                guard points <= SceneModels.mostPoints else { return Model(problem: "The model has too many points for a scene.") }
                guard part.isSound else { continue }
                read.append((part, transform, submesh.material, frames, ObjectIdentifier(mesh)))
            }
        }
        guard !read.isEmpty else { return Model(problem: "There is nothing in the file a scene can draw.") }

        // Fit the whole of it into one unit, wherever and however large the file has it.
        var low = SIMD3<Float>(repeating: .infinity), high = SIMD3<Float>(repeating: -.infinity)
        for item in read {
            guard let bounds = item.mesh.bounds else { continue }
            for corner in 0..<8 {
                let point = SIMD4(
                    corner & 1 == 0 ? bounds.low.x : bounds.high.x, corner & 2 == 0 ? bounds.low.y : bounds.high.y,
                    corner & 4 == 0 ? bounds.low.z : bounds.high.z, 1
                )
                let placed = item.transform * point
                low = simd_min(low, SIMD3(placed.x, placed.y, placed.z))
                high = simd_max(high, SIMD3(placed.x, placed.y, placed.z))
            }
        }
        guard low.x.isFinite, high.x.isFinite, low.y.isFinite, high.y.isFinite, low.z.isFinite, high.z.isFinite else {
            return Model(problem: "The model's size cannot be read.")
        }
        let fit = SceneMesh.fitting(low: low, high: high)

        let loader = MTKTextureLoader(device: device)
        var pictures: [ObjectIdentifier: MTLTexture] = [:]
        var normals: [ObjectIdentifier: MTLTexture] = [:]
        var parts: [ScenePart] = []
        var geometryForPicking: [(SceneMesh, simd_float4x4)] = []
        var tracks: [ObjectIdentifier: SceneTrack] = [:]
        for item in read {
            guard let geometry = SceneGeometry(item.mesh, device: device) else { continue }
            var part = ScenePart(geometry: geometry, transform: fit * item.transform)
            if !item.frames.isEmpty {
                let key = item.key
                if let track = tracks[key] { part.track = track }
                else {
                    let track = SceneTrack(item.frames.map { fit * $0 })
                    tracks[key] = track
                    part.track = track
                }
            }
            if let material = item.material {
                if let color = material.property(with: .baseColor) {
                    if let texture = color.textureSamplerValue?.texture {
                        let key = ObjectIdentifier(texture)
                        if pictures[key] == nil {
                            pictures[key] = try? loader.newTexture(texture: texture, options: [
                                .SRGB: true, .generateMipmaps: true, .textureUsage: MTLTextureUsage.shaderRead.rawValue,
                            ])
                        }
                        part.picture = pictures[key]
                        part.color = part.picture == nil ? nil : SIMD3(1, 1, 1)
                    } else if color.type == .float3 || color.type == .float4 || color.type == .color {
                        // A file's colors are light, not the sRGB a person picks.
                        let value = color.type == .float3 ? SIMD4(color.float3Value, 1) : color.float4Value
                        if value.x.isFinite, value.y.isFinite, value.z.isFinite {
                            part.color = simd_clamp(SIMD3(value.x, value.y, value.z), SIMD3(repeating: 0), SIMD3(repeating: 1))
                        }
                    }
                }
                if let normal = material.property(with: .tangentSpaceNormal)?.textureSamplerValue?.texture {
                    let key = ObjectIdentifier(normal)
                    if normals[key] == nil {
                        normals[key] = try? loader.newTexture(texture: normal, options: [.SRGB: false, .generateMipmaps: true])
                    }
                    part.normalMap = normals[key]
                }
                if let emission = material.property(with: .emission)?.textureSamplerValue?.texture {
                    let key = ObjectIdentifier(emission)
                    if pictures[key] == nil {
                        pictures[key] = try? loader.newTexture(texture: emission, options: [.SRGB: true, .generateMipmaps: true])
                    }
                    part.emissionMap = pictures[key]
                }
                if let metallic = material.property(with: .metallic), metallic.type == .float, metallic.floatValue.isFinite {
                    part.metalness = min(max(metallic.floatValue, 0), 1)
                }
                if let roughness = material.property(with: .roughness), roughness.type == .float, roughness.floatValue.isFinite {
                    part.roughness = min(max(roughness.floatValue, 0), 1)
                }
            }
            geometryForPicking.append((item.mesh, part.transform))
            parts.append(part)
        }
        return parts.isEmpty ? Model(problem: "There is nothing in the file a scene can draw.") : Model(surface: SceneSpace.Model(parts: geometryForPicking, tracks: parts.map(\.track)), parts: parts)
    }
}
