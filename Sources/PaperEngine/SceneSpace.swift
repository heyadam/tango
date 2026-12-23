#if os(WASI)
import FoundationEssentials
import WASILibc
#else
import Foundation
#endif
import PaperModel
#if canImport(simd)
import simd
#endif

/// The same transform chain drives rendering, editing and runtime hit testing.
/// Only groups have descendants. Their scale is uniform, so no inherited shear.
public struct SceneSpace: Sendable {
    public struct Placement: Sendable {
        public let parent: simd_float4x4
        public let world: simd_float4x4
        public let visible: Bool
    }

    public struct Hit: Sendable {
        public let id: String
        public let position: SIMD3<Float>
        public let distance: Float
        public let local: SIMD3<Float>
        public let normal: SIMD3<Float>
    }

    /// File geometry fitted to object space by the host. Small contiguous
    /// triangle ranges share bounds so a hover can skip whole patches of mesh.
    public final class Model: Sendable {
        /// A known missing or pending model has no pickable triangles.
        public static let empty = Model(parts: [])

        fileprivate struct Block: Sendable {
            let range: Range<Int>
            let low, high: SIMD3<Float>
        }
        fileprivate struct Part: Sendable {
            let mesh: SceneMesh
            let rest: simd_float4x4
            let track: SceneTrack?
            let blocks: [Block]
        }
        fileprivate let parts: [Part]

        public init(parts: [(SceneMesh, simd_float4x4)], tracks: [SceneTrack?] = []) {
            self.parts = parts.enumerated().compactMap { index, pair in
                let (mesh, transform) = pair
                guard mesh.isSound else { return nil }
                var blocks: [Block] = []
                for start in stride(from: 0, to: mesh.indices.count, by: 96) {
                    let range = start..<min(start + 96, mesh.indices.count)
                    var low = SIMD3<Float>(repeating: .infinity), high = -low
                    for j in range {
                        let p = mesh.positions[Int(mesh.indices[j])]
                        low = simd_min(low, p)
                        high = simd_max(high, p)
                    }
                    blocks.append(Block(range: range, low: low - 1e-6, high: high + 1e-6))
                }
                return Part(mesh: mesh, rest: transform, track: tracks.indices.contains(index) ? tracks[index] : nil, blocks: blocks)
            }
        }
    }

    private let scene: SceneUse
    private var placements: [String: Placement] = [:]

    public subscript(_ id: String) -> Placement? { placements[id] }

    public init(_ scene: SceneUse) {
        self.init(scene, reusing: nil)
    }

    package var objects: [SceneObject] { scene.objects }

    /// A root depends only on its own inputs. Reuse its fitted placement when
    /// another object animates. Descendants still resolve their complete chain.
    package init(_ scene: SceneUse, reusing previous: SceneSpace?) {
        self.scene = scene
        placements.reserveCapacity(scene.objects.count)
        var groups: [String: SceneObject] = [:]
        for object in scene.objects where object.shape == .group { groups[object.id] = object }
        for (index, object) in scene.objects.enumerated() where object.shape != .material {
            if object.parentID == nil, let previous, previous.scene.objects.indices.contains(index),
               previous.scene.objects[index] == object, let placement = previous[object.id] {
                placements[object.id] = placement
                continue
            }
            var chain = [object], seen: Set<String> = [object.id]
            while let id = chain.last?.parentID, let next = groups[id], placements[id] == nil, seen.insert(id).inserted {
                chain.append(next)
            }
            for item in chain.reversed() {
                let ancestor = item.parentID.flatMap { placements[$0] }
                let parent = ancestor?.world ?? matrix_identity_float4x4
                let local = SceneMath.placement(of: item)
                let world = ancestor == nil ? local : parent * local
                let visible = (ancestor?.visible ?? true) && item.value("visible").boolValue
                // Reject singular or overflowing chains before sending them to Metal.
                let det = world.determinant
                let valid = det.isFinite && det > 0 && simd_reduce_max(abs(world.columns.3)) < 1e15
                placements[item.id] = Placement(parent: parent, world: world, visible: visible && valid)
            }
        }
    }

    /// A camera ray with its parameter measured in world units. Use the projection's
    /// diagonal directly to avoid losing precision when the orbit target is far away.
    public func direction(at point: Point2, size: Size2) -> SIMD3<Float>? {
        cameraRay(at: point, size: size)?.direction
    }

    func cameraRay(at point: Point2, size: Size2) -> (origin: SIMD3<Float>, direction: SIMD3<Float>)? {
        guard size.width > 0, size.height > 0 else { return nil }
        let p = SceneMath.projection(of: scene, aspect: Float(size.width / size.height))
        let x = Float(2 * point.x / size.width - 1) / p[0].x
        let y = Float(1 - 2 * point.y / size.height) / p[1].y
        guard x.isFinite, y.isFinite else { return nil }
        let rotation = SceneMath.view(of: scene).transpose
        let eye = SceneMath.cameraPosition(of: scene)
        if scene.value("cameraOrthographic").boolValue {
            let offset = rotation * SIMD4(x, y, 0, 0)
            let forward = rotation * SIMD4(0, 0, -1, 0)
            return (eye + SIMD3(offset.x, offset.y, offset.z), SIMD3(forward.x, forward.y, forward.z))
        }
        let ray = rotation * SIMD4(x, y, -1, 0)
        let direction = simd_normalize(SIMD3(ray.x, ray.y, ray.z))
        return simd_length_squared(direction).isFinite ? (eye, direction) : nil
    }

    /// Test visible triangles, with a box only when the host has no file geometry
    /// and a flat footprint for displaced planes and water. Effects have no solid hit.
    public func pick(_ point: Point2, size: Size2, editing: Bool = false, models: [String: Model] = [:]) -> Hit? {
        guard point.x >= 0, point.y >= 0, point.x <= size.width, point.y <= size.height,
              let (eye, direction) = cameraRay(at: point, size: size) else { return nil }
        let forward = -SceneMath.cameraDirection(of: scene)
        let cosine = simd_dot(forward, direction)
        let near = 0.05 / cosine
        var closest = 2000 / cosine
        var result: Hit?
        for object in scene.objects {
            guard let placement = placements[object.id], placement.visible,
                  let fallback = Self.meshes[object.shape] else { continue }
            let model: Model?
            if object.shape == .model {
                guard let name = object.modelName else { continue }
                model = models[name]
            } else {
                model = nil
            }
            if !editing && !object.value("pickable").boolValue { continue }
            if object.number("opacity") <= 0 { continue }
            let objectInverse = placement.world.inverse
            func intersect(_ part: Model.Part?) {
                let mesh = part?.mesh ?? fallback
                let rest = part?.rest ?? matrix_identity_float4x4
                let transform = part?.track?.pose(object, rest: rest) ?? rest
                let inverse = part == nil ? objectInverse : (placement.world * transform).inverse
                let a = inverse * SIMD4(eye, 1), b = inverse * SIMD4(direction, 0)
                let origin = SIMD3(a.x, a.y, a.z), ray = SIMD3(b.x, b.y, b.z)
                // Slab rejection keeps dense scenes cheap. Do not renormalize the local
                // ray: nonuniform scales must not change the ordering of intersections.
                func intersects(_ lower: SIMD3<Float>, _ upper: SIMD3<Float>) -> Bool {
                    var low = near, high = closest
                    for axis in 0..<3 {
                        if ray[axis] == 0 {
                            if origin[axis] < lower[axis] || origin[axis] > upper[axis] { return false }
                            continue
                        }
                        let u = (lower[axis] - origin[axis]) / ray[axis], v = (upper[axis] - origin[axis]) / ray[axis]
                        low = max(low, min(u, v))
                        high = min(high, max(u, v))
                        if high < low { return false }
                    }
                    return true
                }
                guard part != nil || intersects(.init(repeating: -0.501), .init(repeating: 0.501)) else { return }
                func test(_ range: Range<Int>) {
                    for i in stride(from: range.lowerBound, to: range.upperBound, by: 3) {
                        let p = mesh.positions[Int(mesh.indices[i])]
                        let e = mesh.positions[Int(mesh.indices[i+1])] - p
                        let f = mesh.positions[Int(mesh.indices[i+2])] - p
                        let h = simd_cross(ray, f), det = simd_dot(e, h)
                        guard det != 0 else { continue }
                        let s = origin - p, u = simd_dot(s, h) / det
                        guard u >= -1e-6, u <= 1.000001 else { continue }
                        let q = simd_cross(s, e), v = simd_dot(ray, q) / det
                        guard v >= -1e-6, u + v <= 1.000001 else { continue }
                        let t = simd_dot(f, q) / det
                        if t >= near, t < closest {
                            closest = t
                            let a = mesh.normals[Int(mesh.indices[i])]
                            let b = mesh.normals[Int(mesh.indices[i+1])]
                            let c = mesh.normals[Int(mesh.indices[i+2])]
                            let n = inverse.transpose * SIMD4(a * (1-u-v) + b * u + c * v, 0)
                            let normal = simd_normalize(SIMD3(n.x,n.y,n.z))
                            let hit = transform * SIMD4(origin + ray * t, 1)
                            let localHit = SIMD3(hit.x, hit.y, hit.z)
                            result = Hit(id: object.id, position: eye + direction * t, distance: t,
                                         local: localHit, normal: simd_length_squared(normal).isFinite ? normal : -direction)
                        }
                    }
                }
                if let part {
                    for block in part.blocks where intersects(block.low, block.high) { test(block.range) }
                } else {
                    test(mesh.indices.indices)
                }
            }
            if let model {
                for part in model.parts { intersect(part) }
            } else {
                intersect(nil)
            }
        }
        return result
    }

    private static let meshes: [SceneObject.Shape: SceneMesh] = {
        var meshes: [SceneObject.Shape: SceneMesh] = [:]
        for shape in SceneObject.Shape.particleShapes { meshes[shape] = SceneMesh.shape(shape) }
        meshes[.model] = meshes[.box]
        meshes[.ocean] = meshes[.plane]
        return meshes
    }()
}
