// Built with simd, which WebAssembly has not: on a shared page Scene Pick reports nothing
// (`Runtime.evaluatePick`), and Share says so.
#if canImport(simd)
import PaperModel
import simd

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
    }

    private let scene: SceneUse
    private var placements: [String: Placement] = [:]

    public subscript(_ id: String) -> Placement? { placements[id] }

    public init(_ scene: SceneUse) {
        self.scene = scene
        var groups: [String: SceneObject] = [:]
        for object in scene.objects where object.shape == .group { groups[object.id] = object }
        for object in scene.objects where object.shape != .material {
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
        guard size.width > 0, size.height > 0 else { return nil }
        let p = SceneMath.projection(of: scene, aspect: Float(size.width / size.height))
        let x = Float(2 * point.x / size.width - 1) / p[0].x
        let y = Float(1 - 2 * point.y / size.height) / p[1].y
        let ray = SceneMath.view(of: scene).transpose * SIMD4(x, y, -1, 0)
        let direction = simd_normalize(SIMD3(ray.x, ray.y, ray.z))
        return simd_length_squared(direction).isFinite ? direction : nil
    }

    /// Test the visible primitive triangles, with a normalized box for file models
    /// and a flat footprint for displaced planes and water. Effects have no solid hit.
    public func pick(_ point: Point2, size: Size2, editing: Bool = false) -> Hit? {
        guard point.x >= 0, point.y >= 0, point.x <= size.width, point.y <= size.height,
              let direction = direction(at: point, size: size) else { return nil }
        let eye = SceneMath.cameraPosition(of: scene)
        let forward = -SceneMath.direction(yaw: scene.number("cameraYaw"), pitch: scene.number("cameraPitch"))
        let cosine = simd_dot(forward, direction)
        let near = 0.05 / cosine
        var closest = 2000 / cosine
        var result: Hit?
        for object in scene.objects {
            guard let placement = placements[object.id], placement.visible,
                  let mesh = Self.meshes[object.shape] else { continue }
            if !editing && !object.value("pickable").boolValue { continue }
            if object.number("opacity") <= 0 { continue }
            let inverse = placement.world.inverse
            let a = inverse * SIMD4(eye, 1), b = inverse * SIMD4(direction, 0)
            let origin = SIMD3(a.x, a.y, a.z), ray = SIMD3(b.x, b.y, b.z)
            // Slab rejection keeps dense scenes cheap. Do not renormalize the local
            // ray: nonuniform scales must not change the ordering of intersections.
            var low = near, high = closest
            for axis in 0..<3 {
                if ray[axis] == 0 {
                    if abs(origin[axis]) > 0.501 { high = -1 }
                    continue
                }
                let u = (-0.501 - origin[axis]) / ray[axis], v = (0.501 - origin[axis]) / ray[axis]
                low = max(low, min(u, v))
                high = min(high, max(u, v))
            }
            guard high >= low else { continue }
            for i in stride(from: 0, to: mesh.indices.count, by: 3) {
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
                    result = Hit(id: object.id, position: eye + direction * t, distance: t)
                }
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
#endif
