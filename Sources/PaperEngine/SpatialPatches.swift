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

/// A spatial cable carries one Array, never three loop rows. The scalar outlets
/// plug directly into ordinary scene properties. All angles are degrees.
enum SpatialPatches {
    typealias V = SIMD3<Double>

    static func read(_ value: Value) -> V {
        let a = value.arrayValue
        func component(_ i: Int) -> Double {
            a.indices.contains(i) ? a[i].numberValue.clampedFinite(-1e12...1e12) : 0
        }
        return V(component(0), component(1), component(2))
    }

    static func pack(_ v: V) -> Value {
        .array([.number(v.x.clampedFinite), .number(v.y.clampedFinite), .number(v.z.clampedFinite)])
    }

    static func values(_ v: V) -> [Value] {
        let array = pack(v)
        return [array] + array.arrayValue
    }

    static func number(_ id: String, _ label: String, _ value: Double = 0) -> PortSpec {
        PortSpec(id, label, .number, .number(value))
    }

    static func vector(_ id: String, _ label: String, _ value: V = .zero) -> PortSpec {
        PortSpec(id, label, .array, pack(value))
    }

    static let axes = [number("x", "X"), number("y", "Y"), number("z", "Z")]
    static let position = [vector("position", "Position")] + axes
    static let springInputs = [number("response", "Response", 0.4), number("damping", "Damping", 0.85)]
    static let camera = [number("yaw", "Yaw"), number("pitch", "Pitch"), number("distance", "Distance", 3)]

    struct Motion: Sendable {
        var point: V
        var velocity = V.zero

        mutating func follow(_ target: V, response: Double, damping: Double, dt: Double) -> Bool {
            var active = false
            for axis in 0..<3 {
                let next = Spring.step(position: point[axis], velocity: velocity[axis], target: target[axis],
                                       response: response, dampingRatio: damping, dt: dt)
                if Spring.isAtRest(position: next.position, velocity: next.velocity, target: target[axis]) {
                    point[axis] = target[axis]
                    velocity[axis] = 0
                } else {
                    point[axis] = next.position
                    velocity[axis] = next.velocity
                    active = true
                }
            }
            return active
        }
    }

    private struct Playback: Sendable {
        var progress: Double
        var lastSeek: Double
    }

    static let math: [PatchDefinition] = [
        PatchDefinition(kind: "modelAnimation", name: "Model Animation", category: .animation,
            summary: "Play or scrub a model's rigid motion and blend toward a second pose.",
            inputs: [PortSpec("play", "Play", .bool, .bool(true)), number("duration", "Duration", 1),
                     number("speed", "Speed", 1), PortSpec("loop", "Loop", .bool), number("seek", "Seek"),
                     PortSpec("reset", "Reset", .pulse), number("second", "Second Pose"), number("blend", "Pose Blend")],
            outputs: [number("progress", "Progress"), number("second", "Second Pose"), number("blend", "Pose Blend"),
                      PortSpec("finished", "Finished", .pulse)]) { ctx in
            let seek = ctx.number(4).clampedFinite(0...1), speed = ctx.number(2).clampedFinite(-1000...1000)
            var state = ctx.state(as: Playback.self) ?? Playback(progress: seek, lastSeek: seek)
            let playing = ctx.bool(0) && speed != 0
            let loop = ctx.bool(3)
            var finished = false
            if ctx.pulse(5) || state.lastSeek != seek {
                state = Playback(progress: seek, lastSeek: seek)
            } else if playing {
                let previous = state.progress
                state.progress += ctx.dt.clampedFinite(0...60) * speed / ctx.number(1).clampedFinite(0.001...86400)
                if speed > 0 ? state.progress >= 1 : state.progress <= 0 {
                    finished = speed > 0 ? previous < 1 : previous > 0
                    if loop {
                        state.progress -= state.progress.rounded(.down)
                        if speed < 0 && state.progress == 0 { state.progress = 1 }
                    } else { state.progress = speed > 0 ? 1 : 0 }
                }
            }
            ctx.state = state
            ctx.wantsNextFrame = playing && (loop || (speed > 0 ? state.progress < 1 : state.progress > 0))
            ctx.outputs = [.number(state.progress), .number(ctx.number(6).clampedFinite(0...1)),
                           .number(ctx.number(7).clampedFinite(0...1)), .pulse(finished)]
        },
        PatchDefinition(kind: "vector3D", name: "3D Vector", category: .math,
            summary: "Pack three coordinates into one array in X, Y, Z order.",
            inputs: axes, outputs: [vector("vector", "Vector")]) { ctx in
            ctx.outputs = [pack(V(ctx.number(0), ctx.number(1), ctx.number(2)))]
        },
        PatchDefinition(kind: "split3D", name: "Split 3D Vector", category: .math,
            summary: "Separate a spatial array into numbers for scene inputs.",
            inputs: [vector("vector", "Vector")], outputs: axes) { ctx in
            ctx.outputs = pack(read(ctx.inputs[0])).arrayValue
        },
        PatchDefinition(kind: "distance3D", name: "Distance 3D", category: .math,
            summary: "Measure the distance and unit direction from A to B.",
            inputs: [vector("a", "A"), vector("b", "B")],
            outputs: [number("distance", "Distance"), vector("direction", "Direction")]) { ctx in
            let d = read(ctx.inputs[1]) - read(ctx.inputs[0])
            let length = simd_length(d)
            ctx.outputs = [.number(length), pack(length > 0 ? d / length : .zero)]
        },
        PatchDefinition(kind: "transform3D", name: "3D Transform", category: .math,
            summary: "Scale a point, rotate it around Z, X and Y, then translate it like a scene object.",
            inputs: [vector("point", "Point"), vector("translation", "Translation"), vector("rotation", "Rotation"),
                     vector("scale", "Scale", V(repeating: 1))], outputs: position) { ctx in
            let degrees = read(ctx.inputs[2]) * (.pi / 180)
            let q = simd_quatd(angle: degrees.y, axis: V(0,1,0))
                * simd_quatd(angle: degrees.x, axis: V(1,0,0))
                * simd_quatd(angle: degrees.z, axis: V(0,0,1))
            ctx.outputs = values(q.act(read(ctx.inputs[0]) * read(ctx.inputs[3])) + read(ctx.inputs[1]))
        },
        PatchDefinition(kind: "lookAt", name: "Look At", category: .math,
            summary: "Aim a local +Z face at a target, or place the camera at From looking at Target.",
            inputs: [vector("from", "From"), vector("target", "Target")],
            outputs: [number("rotationX", "Rotation X"), number("rotationY", "Rotation Y")] + camera) { ctx in
            let d = read(ctx.inputs[1]) - read(ctx.inputs[0])
            let horizontal = hypot(d.x, d.z)
            let pitch = atan2(d.y, horizontal) * 180 / .pi
            let yaw = horizontal > 0 ? atan2(d.x, d.z) * 180 / .pi : 0
            let orbit = horizontal > 0 ? atan2(-d.x, -d.z) * 180 / .pi : 0
            ctx.outputs = [.number(-pitch), .number(yaw), .number(orbit), .number(-pitch), .number(simd_length(d))]
        },
        PatchDefinition(kind: "path3D", name: "Path 3D", category: .animation,
            summary: "Travel along a cubic Bézier curve. Use its tangent to aim a moving object.",
            inputs: [number("progress", "Progress"), vector("start", "Start"), vector("first", "First Handle", V(0,1,0)),
                     vector("second", "Second Handle", V(1,1,0)), vector("end", "End", V(1,0,0))],
            outputs: position + [vector("tangent", "Tangent")]) { ctx in
            let t = ctx.number(0).clampedFinite(0...1)
            func mix(_ a: V, _ b: V) -> V { a + (b - a) * t }
            let p = ctx.inputs.dropFirst().map(read)
            let middle = mix(p[1], p[2])
            let a = mix(mix(p[0], p[1]), middle), b = mix(middle, mix(p[2], p[3]))
            ctx.outputs = values(mix(a,b)) + [pack((b-a) * 3)]
        },
        PatchDefinition(kind: "spring3D", name: "3D Spring", category: .animation,
            summary: "Chase a moving point with a damped spring, keeping velocity when the target changes.",
            inputs: [vector("target", "Target")] + springInputs,
            outputs: position + [vector("velocity", "Velocity"), PortSpec("animating", "Animating", .bool)]) { ctx in
            let target = read(ctx.inputs[0])
            var motion = ctx.state(as: Motion.self) ?? Motion(point: target)
            ctx.wantsNextFrame = motion.follow(target, response: ctx.number(1), damping: ctx.number(2), dt: ctx.dt)
            ctx.outputs = values(motion.point) + [pack(motion.velocity), .bool(ctx.wantsNextFrame)]
            ctx.state = motion
        },
        PatchDefinition(kind: "cameraFollow", name: "Camera Follow", category: .animation,
            summary: "Ease the orbit target toward a moving world position plus an offset.",
            inputs: [vector("target", "Target"), vector("offset", "Offset")] + springInputs,
            outputs: position) { ctx in
            let target = read(ctx.inputs[0]) + read(ctx.inputs[1])
            var motion = ctx.state(as: Motion.self) ?? Motion(point: target)
            ctx.wantsNextFrame = motion.follow(target, response: ctx.number(2), damping: ctx.number(3), dt: ctx.dt)
            ctx.outputs = values(motion.point)
            ctx.state = motion
        },
    ]
}

extension SpatialPatches {
    static let target = PortSpec("target", "Target", .text)
    static let valid = PortSpec("valid", "Valid", .bool)
    static let readers: [PatchDefinition] = [
        PatchDefinition(kind: "sceneObject", name: "Scene Object", category: .input,
            summary: "Read the world pivot, local angles and local scale of an object or group in a Scene.",
            inputs: [target], outputs: position + [vector("rotation", "Local Rotation"), vector("scale", "Local Scale"),
                PortSpec("visible", "Visible", .bool), valid]),
        PatchDefinition(kind: "project3D", name: "Project to Screen", category: .input,
            summary: "Pin a view to a world point or a point relative to an object. Coordinates are in the Scene view.",
            inputs: [target, vector("point", "Point")],
            outputs: [PortSpec("point", "Point", .point), number("x", "X"), number("y", "Y"), number("depth", "Depth"),
                      PortSpec("inside", "In Frame", .bool), valid]),
        PatchDefinition(kind: "unproject3D", name: "Screen to World", category: .input,
            summary: "Intersect the camera ray through a Scene view point with a world plane.",
            inputs: [PortSpec("point", "Point", .point), vector("origin", "Plane Origin"), vector("normal", "Plane Normal", V(0,0,1))],
            outputs: position + [valid]),
        PatchDefinition(kind: "surfaceSample", name: "Surface Sample", category: .input,
            summary: "Read the world position and normal at local X and Z on a plane or animated ocean.",
            inputs: [target, number("x", "X"), number("z", "Z")],
            outputs: position + [vector("normal", "Normal"), valid]),
    ]

    static let drag = PatchDefinition(kind: "drag3D", name: "3D Drag", category: .input,
        summary: "Grab an object or group and move it in the camera plane or along a parent axis.",
        inputs: [target, PortSpec("axis", "Axis", .text, .text("Free"), options: ["Free", "X", "Y", "Z"])],
        outputs: position + [PortSpec("down", "Down", .bool), PortSpec("released", "Released", .pulse)])

    struct Frame {
        let scene: SceneUse
        let space: SceneSpace
        let size: Size2

        init?(_ view: ResolvedLayer) {
            guard let scene = view.scene, view.size.width > 0, view.size.height > 0 else { return nil }
            self.scene = scene
            space = SceneSpace(scene)
            size = view.size
        }

        func object(_ id: String) -> SceneObject? { scene.object(id) ?? scene.object(named: id) }

        func query(_ kind: String, _ inputs: [Value], heightField: ((String) -> SceneHeightField?)?) -> [Value]? {
            if kind == "unproject3D" {
                guard let (origin, direction) = space.cameraRay(at: inputs[0].pointValue, size: size) else { return nil }
                let ray = V(direction), eye = V(origin)
                let normal = read(inputs[2]), denominator = simd_dot(ray, normal)
                guard abs(denominator) > 1e-8 * simd_length(normal) else { return nil }
                let t = simd_dot(read(inputs[1]) - eye, normal) / denominator
                guard t >= 0 else { return nil }
                return values(eye + t * ray) + [.bool(true)]
            }
            let name = inputs[0].textValue
            let item = object(name)
            let placement = item.flatMap { space[$0.id] }
            if kind == "project3D" {
                guard name.isEmpty || placement?.visible == true else { return nil }
                let local = SIMD4(SIMD3<Float>(read(inputs[1])), 1)
                let world = name.isEmpty ? local : (placement?.world ?? matrix_identity_float4x4) * local
                let depth = -(SceneMath.view(of: scene) * world).z
                guard let p = SceneMath.screenPoint(world.xyz, in: scene, size: size),
                      p.x.isFinite, p.y.isFinite, depth.isFinite else { return nil }
                let inside = (0...size.width).contains(p.x) && (0...size.height).contains(p.y) && (0.05...2000).contains(depth)
                return [.point(p), .number(p.x), .number(p.y), .number(Double(depth)), .bool(inside), .bool(true)]
            }
            guard let item, let placement else { return nil }
            if kind == "surfaceSample" {
                guard placement.visible, item.shape == .ocean || item.shape == .plane else { return nil }
                let x = inputs[1].numberValue.clampedFinite(-1e6...1e6)
                let z = inputs[2].numberValue.clampedFinite(-1e6...1e6)
                let scale = SceneMath.size(of: item)
                let waves = OceanWaves(time: item.number("time"), height: item.number("waveHeight"),
                    scaleY: scale.y, wavelength: item.number("wavelength"), direction: item.number("windDirection"),
                    choppiness: item.number("choppiness"), seed: item.number("seed"))
                let map = item.value("heightMap").textValue.trimmingCharacters(in: .whitespaces)
                let field = map.isEmpty ? nil : heightField?(map)
                guard item.shape == .ocean || map.isEmpty || field != nil else { return nil }
                let relief = Float(item.number("relief").clampedFinite(-1e4...1e4))
                func sample(_ x: Double, _ z: Double) -> SIMD3<Float> {
                    var local = SIMD3(Float(x), 0, Float(z)) / scale
                    if item.shape == .ocean { local = waves.position(x: x, z: z) / scale }
                    else if let field {
                        local.y = field.sample(Double(local.x) + 0.5, Double(local.z) + 0.5) * relief
                    }
                    return local
                }
                let p = (placement.world * SIMD4(sample(x, z), 1)).xyz
                // Take differences before translation, keeping the samples distinct at large coordinates.
                let dx = max(0.001, 2 * Double(Float(x).ulp))
                let dz = max(0.001, 2 * Double(Float(z).ulp))
                let alongX = placement.world * SIMD4(sample(x + dx, z) - sample(x - dx, z), 0)
                let alongZ = placement.world * SIMD4(sample(x, z + dz) - sample(x, z - dz), 0)
                let normal = simd_normalize(simd_cross(alongZ.xyz, alongX.xyz))
                guard simd_length_squared(normal).isFinite else { return nil }
                return values(V(p)) + [pack(V(normal)), .bool(true)]
            }
            let angles = V(item.number("rotationX"), item.number("rotationY"), item.number("rotationZ"))
            return values(V(placement.world[3].xyz)) + [pack(angles), pack(V(SceneMath.size(of: item))), .bool(placement.visible), .bool(true)]
        }
    }
}

private extension SIMD4 where Scalar == Float {
    var xyz: SIMD3<Float> { SIMD3(x,y,z) }
}

extension SpatialPatches {
    private struct Orbit: Sendable {
        var offset = Point2.zero
        var start = Point2.zero
        var speed = Point2.zero
        var dragging = false
        var zoom = 1.0
        var initialZoom = 1.0
        var pinching = false
    }

    static let orbit = PatchDefinition(kind: "orbitCamera", name: "Orbit Camera", category: .animation,
        summary: "Orbit with Pan, coast on release and zoom with Pinch. Reset returns to the starting shot.",
        inputs: [PortSpec("drag", "Translation", .point), PortSpec("down", "Panning", .bool),
                 PortSpec("velocity", "Velocity", .point), number("scale", "Pinch Scale", 1),
                 PortSpec("pinching", "Pinching", .bool), number("sensitivity", "Degrees per Point", 0.35),
                 number("inertia", "Coast Seconds", 0.2), PortSpec("reset", "Reset", .pulse)] + camera,
        outputs: camera) { ctx in
        var state = ctx.state(as: Orbit.self) ?? Orbit()
        let sensitivity = ctx.number(5).clampedFinite(-10...10)
        let pitch = ctx.number(9).clampedFinite(-89...89)
        func angles(_ p: Point2) -> Point2 {
            Point2(x: -p.x.clampedFinite(-1e6...1e6), y: p.y.clampedFinite(-1e6...1e6)) * sensitivity
        }
        if ctx.pulse(7) {
            state = Orbit()
        } else {
            let down = ctx.bool(1), pinching = ctx.bool(4)
            if down || state.dragging {
                if !state.dragging { state.start = state.offset }
                state.offset = state.start + angles(ctx.point(0))
                if down { state.speed = angles(ctx.point(2)) }
            }
            if !down {
                let tau = ctx.number(6).clampedFinite(0...5)
                let decay = tau > 0 ? exp(-ctx.dt.clampedFinite(0...60) / tau) : 0
                state.offset = state.offset + state.speed * (tau * (1 - decay))
                state.speed = state.speed * decay
                if state.speed.length < 0.01 { state.speed = .zero }
            }
            if pinching || state.pinching {
                if !state.pinching { state.initialZoom = state.zoom }
                state.zoom = (state.initialZoom / ctx.number(3).clampedFinite(0.001...1000)).clampedFinite(0.00005...20000)
            }
            state.offset.y = (pitch + state.offset.y).clampedFinite(-89...89) - pitch
            state.dragging = down
            state.pinching = pinching
        }
        ctx.state = state
        ctx.wantsNextFrame = !state.dragging && state.speed != .zero
        ctx.outputs = [.number((ctx.number(8) + state.offset.x).clampedFinite),
                       .number(pitch + state.offset.y), .number((ctx.number(10) * state.zoom).clampedFinite(0.05...1000))]
    }
}
