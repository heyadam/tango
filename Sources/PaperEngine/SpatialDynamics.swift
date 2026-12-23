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

/// Small deterministic 3D systems (spec 6.2, 6.4, 8). Each body has its own
/// state and consumes an explicit list of kinematic colliders. No global world.
extension SpatialPatches {
    private struct Contact {
        var normal: V
        var depth: Double
    }

    private struct Collider {
        let shape: String
        let center: V
        let size: V
        let radius: Double
        let normal: V

        init?(_ value: Value) {
            guard case let .object(fields) = value,
                  let kind = fields["shape"]?.textValue, ["Plane", "Sphere", "Box", "Capsule"].contains(kind)
            else { return nil }
            shape = kind
            center = read(fields["center"] ?? .array([]))
            size = abs(read(fields["size"] ?? .array([])))
            radius = (fields["radius"]?.numberValue ?? 0).clampedFinite(0...1e6)
            let n = read(fields["normal"] ?? .array([]))
            normal = simd_length_squared(n) > 1e-12 ? simd_normalize(n) : V(0,1,0)
        }

        func contact(at point: V, radius r: Double) -> Contact? {
            var d = point - center
            var reach = r + radius
            switch shape {
            case "Plane":
                let depth = r - simd_dot(d, normal)
                return depth >= 0 ? Contact(normal: normal, depth: depth) : nil
            case "Box":
                let half = size * 0.5
                let gaps = half - abs(d)
                if simd_reduce_min(gaps) >= 0 {
                    let i = gaps.x <= min(gaps.y, gaps.z) ? 0 : (gaps.y <= gaps.z ? 1 : 2)
                    var axis = V.zero
                    axis[i] = d[i] < 0 ? -1 : 1
                    return Contact(normal: axis, depth: r + gaps[i])
                }
                d -= simd_clamp(d, -half, half)
                reach = r
            case "Capsule":
                let half = max(0, size.y * 0.5 - radius)
                d.y -= min(max(d.y, -half), half)
            default: break
            }
            let distance = simd_length(d)
            guard distance <= reach else { return nil }
            return Contact(normal: distance > 1e-9 ? d / distance : V(0,1,0), depth: reach - distance)
        }
    }

    private struct Body: Sendable {
        var p: V
        var v: V
        var angles = V.zero
        var remainder = 0.0
        var touching = false
        var restingInputs: [Value]?
        var lastNormal = V.zero
        var contactPoint = V.zero
    }

    private static let surfaces = PortSpec("colliders", "Colliders", .array)
    private static let sphereRadius = number("radius", "Radius", 0.5)
    private static let contactPorts = [PortSpec("hit", "Hit", .pulse), PortSpec("touching", "Touching", .bool),
                                      vector("normal", "Normal"), vector("contact", "Contact"), number("impact", "Impact")]
    private static let collider = PatchDefinition(kind: "collider3D", name: "Collider", category: .math,
        summary: "Add a plane, sphere, upright capsule or axis-aligned box to a list of collision surfaces.",
        inputs: [PortSpec("shape", "Shape", .text, .text("Plane"), options: ["Plane", "Sphere", "Box", "Capsule"]),
                 vector("center", "Center"), vector("size", "Size", V(repeating: 1)), sphereRadius,
                 vector("normal", "Normal", V(0,1,0)), surfaces], outputs: [surfaces]) { ctx in
        var list = Array(ctx.inputs[5].arrayValue.prefix(63))
        list.append(.object(["shape": ctx.inputs[0], "center": pack(read(ctx.inputs[1])),
                             "size": pack(read(ctx.inputs[2])), "radius": .number(ctx.number(3).clampedFinite(0...1e6)),
                             "normal": pack(read(ctx.inputs[4]))]))
        ctx.outputs = [.array(list)]
    }

    private static let collision = PatchDefinition(kind: "collision3D", name: "Collision", category: .logic,
        summary: "Detect a moving sphere entering a collider. Report its deepest contact without moving it.",
        inputs: [vector("position", "Position"), sphereRadius, surfaces, vector("velocity", "Velocity")],
        outputs: contactPorts) { ctx in
        let p = read(ctx.inputs[0]), r = ctx.number(1).clampedFinite(0...1e6)
        let hit = ctx.inputs[2].arrayValue.prefix(64).compactMap { Collider($0)?.contact(at: p, radius: r) }
            .max { $0.depth < $1.depth }
        let entering = hit != nil && ctx.state(as: Bool.self) != true
        let n = hit?.normal ?? .zero
        ctx.outputs = [.pulse(entering), .bool(hit != nil), pack(n), pack(hit == nil ? .zero : p - n*r),
                       .number(max(0, -simd_dot(n, read(ctx.inputs[3]))))]
        ctx.state = hit != nil
    }

    private static let rigidBody = PatchDefinition(kind: "rigidBody3D", name: "Rigid Body", category: .animation,
        summary: "Simulate a spherical body with gravity, forces, bounce, contact friction and angular motion.",
        inputs: [vector("start", "Start"), vector("velocity", "Initial Velocity"), sphereRadius, number("mass", "Mass", 1),
                 vector("gravity", "Gravity", V(0,-9.81,0)), vector("force", "Force"), vector("impulse", "Impulse"),
                 surfaces, number("bounce", "Bounce", 0.45), number("friction", "Friction", 0.3),
                 vector("spin", "Spin"), PortSpec("running", "Running", .bool, .bool(true)), PortSpec("reset", "Reset", .pulse)],
        outputs: position + [vector("velocity", "Velocity"), vector("rotation", "Rotation")] + contactPorts) { ctx in
        let start = Body(p: read(ctx.inputs[0]), v: read(ctx.inputs[1]))
        var body = ctx.state(as: Body.self) ?? start
        let radius = ctx.number(2).clampedFinite(0...1e6), mass = ctx.number(3).clampedFinite(0.001...1e6)
        let acceleration = read(ctx.inputs[4]) + read(ctx.inputs[5]) / mass
        let bounce = ctx.number(8).clampedFinite(0...1), friction = ctx.number(9).clampedFinite(0...1)
        let spin = read(ctx.inputs[10])
        var hit = false, impact = 0.0
        if ctx.pulse(12) {
            body = start
        } else if ctx.bool(11) {
            let obstacles = ctx.inputs[7].arrayValue.prefix(64).compactMap(Collider.init)
            let step = 1.0 / 120.0
            body.v += read(ctx.inputs[6]) / mass
            body.remainder += ctx.dt.clampedFinite(0...0.25)
            var stepped = false
            while body.remainder + 1e-12 >= step {
                stepped = true
                body.remainder -= step
                let wasTouching = body.touching
                body.touching = false
                body.v += acceleration * step
                body.p += body.v * step
                body.angles += spin * step
                for collider in obstacles {
                    guard let contact = collider.contact(at: body.p, radius: radius) else { continue }
                    let n = contact.normal
                    body.p += n * contact.depth
                    let speed = simd_dot(body.v, n)
                    if speed <= 0 {
                        let tangent = body.v - speed * n
                        let retained = max(0, 1 + friction * speed / max(simd_length(tangent), 1e-9))
                        body.v = tangent * retained - n * (speed < -0.15 ? speed * bounce : 0)
                        if !wasTouching { hit = true }
                        if -speed >= impact {
                            impact = -speed
                            body.lastNormal = n
                            body.contactPoint = body.p - n * radius
                        }
                        body.touching = true
                    }
                }
            }
            let moving = simd_length_squared(body.v) > 1e-12 || spin != .zero
            ctx.wantsNextFrame = moving || (!body.touching && acceleration != .zero)
            // All loop rows run when one wakes. Wait for a step with changed
            // contacts, without waking a resting sibling between its own steps.
            if stepped {
                body.restingInputs = ctx.wantsNextFrame ? nil : ctx.inputs
            } else if !ctx.wantsNextFrame, body.touching || !obstacles.isEmpty {
                ctx.wantsNextFrame = body.restingInputs != ctx.inputs
            }
        }
        ctx.state = body
        ctx.outputs = values(body.p) + [pack(body.v), pack(body.angles), .pulse(hit), .bool(body.touching),
                                        pack(body.lastNormal), pack(body.contactPoint), .number(impact)]
    }

    private static let force = PatchDefinition(kind: "force3D", name: "Force / Impulse", category: .math,
        summary: "Scale a direction into a continuous force or a single kick.",
        inputs: [vector("direction", "Direction", V(0,1,0)), number("strength", "Strength", 1),
                 PortSpec("apply", "Apply", .pulse), vector("add", "Add")],
        outputs: [vector("force", "Force"), vector("impulse", "Impulse")]) { ctx in
        let force = read(ctx.inputs[0]) * ctx.number(1).clampedFinite(-1e6...1e6) + read(ctx.inputs[3])
        ctx.outputs = [pack(force), pack(ctx.pulse(2) ? force : .zero)]
    }

    private static let attractor = PatchDefinition(kind: "attractor3D", name: "Attractor", category: .math,
        summary: "Pull toward a point with softened inverse-square falloff. Negative strength repels.",
        inputs: [vector("position", "Position"), vector("target", "Target"), number("strength", "Strength", 1),
                 number("softening", "Softening", 0.5)], outputs: [vector("force", "Force")]) { ctx in
        let d = read(ctx.inputs[1]) - read(ctx.inputs[0])
        let r = ctx.number(3).clampedFinite(0.001...1e6)
        let power = ctx.number(2).clampedFinite(-1e6...1e6)
        ctx.outputs = [pack(d * (power / pow(simd_length_squared(d) + r*r, 1.5)))]
    }

    private static let constraint = PatchDefinition(kind: "constraint3D", name: "Constraint", category: .math,
        summary: "Limit a point to a fixed anchor, a hinge circle or a tether. Spring mode returns a restoring force.",
        inputs: [PortSpec("mode", "Mode", .text, .text("Tether"), options: ["Fixed", "Hinge", "Tether", "Spring"]),
                 vector("position", "Position"), vector("anchor", "Anchor"), number("length", "Length", 1),
                 vector("axis", "Hinge Axis", V(0,0,1)), number("stiffness", "Stiffness", 10)],
        outputs: position + [vector("force", "Force")]) { ctx in
        let p = read(ctx.inputs[1]), anchor = read(ctx.inputs[2])
        var delta = p - anchor
        let length = ctx.number(3).clampedFinite(0...1e6)
        if ctx.text(0) == "Hinge" {
            let axis = read(ctx.inputs[4])
            let n = simd_length_squared(axis) > 1e-10 ? simd_normalize(axis) : V(0,0,1)
            delta -= n * simd_dot(delta,n)
            if simd_length_squared(delta) < 1e-10 { delta = simd_cross(n, abs(n.x) < 0.9 ? V(1,0,0) : V(0,1,0)) }
        }
        let d = simd_length(delta)
        let end = anchor + (d > 0 ? delta / d : V(1,0,0)) * length
        let result: V = switch ctx.text(0) {
        case "Fixed": anchor
        case "Hinge": end
        case "Spring": p
        default: d > length ? end : p
        }
        let goal = ctx.text(0) == "Spring" ? end : result
        ctx.outputs = values(result) + [pack((goal - p) * ctx.number(5).clampedFinite(0...1e6))]
    }

    private static let noise = PatchDefinition(kind: "noise3D", name: "Noise 3D", category: .math,
        summary: "Sample smooth, repeatable value noise anywhere in space.",
        inputs: [vector("point", "Point"), number("frequency", "Frequency", 1), number("seed", "Seed")],
        outputs: [number("value", "Value")]) { ctx in
        let p = read(ctx.inputs[0]) * ctx.number(1).clampedFinite(0...100)
        let cell = floor(p), f = p - cell
        let t = f * f * (V(repeating: 3) - f * 2)
        let seed = UInt64(truncatingIfNeeded: ctx.number(2).whole)
        var total = 0.0
        for i in 0..<8 {
            var hash = seed, weight = 1.0
            for axis in 0..<3 {
                let high = i & (1 << axis) != 0
                weight *= high ? t[axis] : 1 - t[axis]
                let coordinate = cell[axis].whole + (high ? 1 : 0)
                hash = (hash ^ UInt64(truncatingIfNeeded: coordinate)) &* 0x9e3779b97f4a7c15
                hash ^= hash >> 31
            }
            total += weight * (Double(hash >> 11) / 4503599627370496.0 - 1)
        }
        ctx.outputs = [.number(total)]
    }

    static let dynamics = [collider, collision, rigidBody, force, attractor, constraint, noise]
}
