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

/// Freeze the camera and parent frame for one drag. In particular, doubling
/// the parent's scale must halve the local distance covered by the pointer.
public struct SceneDrag: Sendable {
    public enum Mode: String, CaseIterable, Sendable { case move = "Move", rotate = "Rotate", scale = "Scale", orbit = "Orbit" }
    public let scene: SceneUse
    public let object: SceneObject?
    public let mode: Mode
    public let size: Size2
    public let axis: Int?
    public enum Frame: String, CaseIterable, Sendable { case parent = "Parent", world = "World", local = "Local" }
    public let frame: Frame
    public let snap: Bool

    public init(scene: SceneUse, object: SceneObject?, mode: Mode, size: Size2, axis: Int?, frame: Frame = .parent, snap: Bool = false) {
        self.scene = scene
        self.object = object
        self.mode = mode
        self.size = size
        self.axis = axis.flatMap { (0..<3).contains($0) ? $0 : nil }
        self.frame = frame
        self.snap = snap
    }

    /// An axis shorter than this on screen, per unit of its length, points nearly at the
    /// camera: it has no handle and cannot be dragged along.
    public static let shortestAxis: Float = 0.08

    /// The axis whose handle is under `point`: `handles` is the origin, then X, Y and Z. A
    /// collapsed handle sits on the origin, which drags freely, so it is never grabbed.
    public static func axis(at point: CGPoint, handles: [CGPoint]) -> Int? {
        guard let origin = handles.first else { return nil }
        return handles.dropFirst().enumerated().first { _, handle in
            handle != origin && hypot(handle.x - point.x, handle.y - point.y) < 13
        }?.offset
    }

    /// Project an axis at the selected pivot. The depth term matters off center,
    /// especially when dragging along Z with a nearly head-on camera.
    public static func axisDirection(_ axis: SIMD4<Float>, at pivot: SIMD4<Float>, orthographic: Bool = false) -> SIMD2<Float> {
        if orthographic { return SIMD2(axis.x, -axis.y) }
        let depth = max(-pivot.z, 0.00001)
        return SIMD2(axis.x + pivot.x * axis.z / depth, -axis.y - pivot.y * axis.z / depth)
    }

    private var snapAlongHandle: Bool { snap && mode == .move && axis != nil && frame != .parent }

    public func changes(_ delta: CGSize) -> [String: Double] {
        let raw = projectedChanges(delta)
        guard snap, mode != .orbit, !snapAlongHandle else { return raw }
        let step = mode == .rotate ? 15.0 : 0.1
        return raw.mapValues { value in
            let nearest = (value / step).rounded() * step
            return mode == .scale ? max(step, nearest) : nearest
        }
    }

    public static func basis(_ frame: Frame, _ placement: SceneSpace.Placement) -> simd_float4x4 {
        switch frame {
        case .world: matrix_identity_float4x4
        case .local: placement.world
        case .parent: placement.parent
        }
    }

    private func projectedChanges(_ delta: CGSize) -> [String: Double] {
        let x = delta.width, y = delta.height
        if mode == .orbit {
            return ["cameraYaw": scene.number("cameraYaw") - x * 0.35,
                    "cameraPitch": min(89, max(-89, scene.number("cameraPitch") + y * 0.35))]
        }
        guard let object else { return [:] }
        switch mode {
        case .move:
            let space = SceneSpace(scene)
            guard let placement = space[object.id], placement.visible else { return [:] }
            let c = placement.world[3]
            let view = SceneMath.view(of: scene)
            let depth = -(view * c).z
            guard depth > 0, size.height > 0 else { return [:] }
            let p = SceneMath.projection(of: scene, aspect: Float(size.width / size.height))
            let ortho = scene.value("cameraOrthographic").boolValue
            let units = (ortho ? 1 : depth) * 2 / (Float(size.height) * p[1].y)
            let pointer = SIMD2(Float(x), Float(y)) * units
            var translation = SIMD3<Float>.zero
            var localAxis = SIMD3<Float>.zero
            if let axis {
                let basis = Self.basis(frame, placement)
                let direction = simd_normalize(basis[axis])
                let a = view * direction
                let tangent = Self.axisDirection(a, at: view * c, orthographic: ortho)
                guard simd_length(tangent) > Self.shortestAxis else { return [:] }
                let projection = simd_dot(pointer, tangent) / simd_length_squared(tangent)
                var distance = ortho ? projection : projection / max(0.05, 1 + projection * a.z / depth)
                // A world or local axis can span several stored coordinates.
                // Snap along the handle before converting back to parent space.
                if snapAlongHandle { distance = (distance * 10).rounded() / 10 }
                let local = placement.parent.inverse * direction
                localAxis = SIMD3(local.x, local.y, local.z)
                translation = localAxis * distance
            } else {
                let v = view.transpose * SIMD4(pointer.x, -pointer.y, 0, 0)
                let local = placement.parent.inverse * SIMD4(v.x, v.y, v.z, 0)
                translation = SIMD3(local.x, local.y, local.z)
            }
            var values: [String: Double] = [:]
            for (i, key) in ["x", "y", "z"].enumerated() where axis == nil || axis == i || (frame != .parent && abs(localAxis[i]) > 1e-7) {
                values[key] = object.number(key) + Double(translation[i])
            }
            return values
        case .rotate:
            if let axis {
                let key = ["rotationX", "rotationY", "rotationZ"][axis]
                return [key: object.number(key) + (x - y) * 0.5]
            }
            return ["rotationY": object.number("rotationY") + x * 0.5, "rotationX": object.number("rotationX") + y * 0.5]
        case .scale:
            let factor = exp(min(8, max(-8, (x - y) / 160)))
            if let axis, object.shape != .group {
                let key = ["scaleX", "scaleY", "scaleZ"][axis]
                return [key: min(10000, max(0.0001, object.number(key) * factor))]
            }
            var values: [String: Double] = [:]
            for key in ["scale", "scaleX", "scaleY", "scaleZ"] where key == "scale" || object.isSet(key) {
                values[key] = min(10000, max(0.0001, object.number(key) * factor))
            }
            return values
        case .orbit: return [:]
        }
    }
}
