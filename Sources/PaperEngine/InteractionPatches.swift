import Foundation
import PaperModel

extension StandardPatches {
    static let interactionDesign = transformations + [momentum, imageInfo, convertPosition, cloneView]

    private static let transformations: [PatchDefinition] = {
        let loop = PortSpec.generic("loop", "Loop")
        let index = PortSpec("index", "Index", .number)
        let item = PortSpec.generic("item", "Item")
        func transform(_ id: String, _ name: String, _ summary: String, _ extra: [PortSpec] = [],
                       _ operation: @escaping @Sendable (inout [Value], LoopContext) -> Void) -> PatchDefinition {
            PatchDefinition(kind: "loop" + id, name: "Loop " + name, category: .loop, summary: summary,
                            inputs: [loop] + extra, outputs: [loop], genericTypes: loopValue)
                .wholeLoop { ctx in
                    var items = Array(ctx.inputs[0].prefix(loopLimit))
                    operation(&items, ctx)
                    ctx.outputs = items.prefix(loopLimit).map { [$0] }
                }
        }
        return [
            transform("Reorder", "Reorder", "Pick items in the order of an index loop. Indices wrap in either direction.",
                      [PortSpec("indices", "Indices", .number)]) { items, ctx in
                guard !items.isEmpty else { return }
                let n = items.count
                items = ctx.inputs[1].prefix(loopLimit).map { items[(($0.numberValue.whole % n) + n) % n] }
            },
            transform("Insert", "Insert", "Insert one item before Index. Past the end appends.", [index, item]) { items, ctx in
                guard let i = ctx.first(1), let value = ctx.first(2) else { return }
                items.insert(value, at: min(items.count, max(0, i.numberValue.whole)))
            },
            transform("Remove", "Remove", "Remove the item at Index if present.", [index]) { items, ctx in
                if let i = ctx.first(1)?.numberValue.whole, items.indices.contains(i) { items.remove(at: i) }
            },
            transform("Replace", "Replace", "Replace the item at Index if present.", [index, item]) { items, ctx in
                if let i = ctx.first(1)?.numberValue.whole, items.indices.contains(i), let value = ctx.first(2) { items[i] = value }
            },
            transform("Reverse", "Reverse", "Read the loop from last to first.") { items, _ in items.reverse() },
            transform("Unique", "Unique", "Keep the first occurrence of each value.") { items, _ in
                var seen = Set<Value>()
                var sawNaN = false
                items = items.filter { value in
                    if case let .number(n) = value, n.isNaN {
                        defer { sawNaN = true }
                        return !sawNaN
                    }
                    return seen.insert(value).inserted
                }
            },
            transform("Shuffle", "Shuffle", "Mix the loop deterministically. Change Seed for a different order.",
                      [PortSpec("seed", "Seed", .number)]) { items, ctx in
                var seed = UInt64(truncatingIfNeeded: ctx.first(1)?.numberValue.whole ?? 0)
                for i in items.indices.reversed() where i > 0 {
                    seed = seed &* 6364136223846793005 &+ 1442695040888963407
                    items.swapAt(i, Int((seed >> 32) % UInt64(i + 1)))
                }
            },
            PatchDefinition(kind: "loopSum", name: "Loop Sum", category: .loop, summary: "Add a loop of numbers. An empty loop gives zero.",
                            inputs: [PortSpec("loop", "Loop", .number)], outputs: [PortSpec("sum", "Sum", .number)])
                .wholeLoop { ctx in ctx.outputs = [[.number(ctx.inputs[0].reduce(0.0) { $0 + $1.numberValue }.clampedFinite)]] },
        ]
    }()

    private struct Glide: Sendable {
        var position: Double
        var velocity = 0.0
        var last = 0.0
        var stationary = 0.0
        var tracking = false
        var target: Double?
        var moving = false
    }

    static let momentum = PatchDefinition(
        kind: "momentum", name: "Momentum", category: .animation,
        summary: "Follow a drag, coast on release, then spring to a boundary or snap point.",
        inputs: [
            PortSpec("value", "Value", .number), PortSpec("tracking", "Tracking", .bool),
            PortSpec("velocity", "Velocity", .number), PortSpec("launch", "Launch", .pulse),
            PortSpec("min", "Min", .number, .number(-1000)), PortSpec("max", "Max", .number, .number(1000)),
            PortSpec("friction", "Friction", .number, .number(5)), PortSpec("rubber", "Rubber Band", .number, .number(90)),
            PortSpec("stiffness", "Stiffness", .number, .number(240)), PortSpec("damping", "Damping", .number, .number(28)),
            PortSpec("snap", "Snap Points", .array), PortSpec("stop", "Stop", .pulse),
        ],
        outputs: [PortSpec("position", "Position", .number), PortSpec("velocity", "Velocity", .number),
                  PortSpec("moving", "Moving", .bool), PortSpec("settled", "Settled", .pulse)]
    ) { ctx in
        let value = ctx.number(0).clampedFinite(-1e9...1e9)
        let low = ctx.number(4).clampedFinite(-1e9...1e9), high = ctx.number(5).clampedFinite(-1e9...1e9)
        let bounds = min(low, high)...max(low, high)
        let friction = ctx.number(6).clampedFinite(0.1...100)
        let rubber = ctx.number(7).clampedFinite(0...1e6)
        let stiffness = ctx.number(8).clampedFinite(1...2000), damping = ctx.number(9).clampedFinite(1...100)
        var s = ctx.state as? Glide ?? Glide(position: value.clampedFinite(bounds))
        let moving = s.moving
        let dt = ctx.dt.clampedFinite(0...0.25)
        if ctx.pulse(11) {
            s = Glide(position: s.position.clampedFinite(bounds))
        } else if ctx.bool(1) {
            let edge = value.clampedFinite(bounds), extra = value - edge
            s.position = edge + (rubber > 0 ? extra / (1 + abs(extra) / rubber) : 0)
            // Let a release between input samples retain speed, but expire it after a hold.
            if !s.tracking {
                s.velocity = 0
                s.stationary = 0
            } else if value != s.last {
                let elapsed = dt + s.stationary
                s.velocity = elapsed > 0 ? ((value - s.last) / elapsed).clampedFinite(-1e6...1e6) : 0
                s.stationary = 0
            } else {
                s.stationary += dt
                if s.stationary >= 0.06 { s.velocity = 0; s.stationary = 0 }
            }
            ctx.wantsNextFrame = s.velocity != 0
            s.last = value
            s.tracking = true
            s.target = nil
            s.moving = true
        } else {
            if ctx.pulse(3) || s.tracking {
                if ctx.pulse(3) { s.position = value.clampedFinite(bounds) }
                if ctx.pulse(3) || ctx.number(2) != 0 { s.velocity = ctx.number(2).clampedFinite(-1e6...1e6) }
                let end = (s.position + s.velocity / friction).clampedFinite(bounds)
                let points = ctx.inputs[10].arrayValue.compactMap { v -> Double? in
                    guard case let .number(x) = v, bounds.contains(x) else { return nil }
                    return x
                }
                s.target = points.min { abs($0 - end) < abs($1 - end) }
                s.tracking = false
                s.moving = true
            }
            if let target = s.target { s.target = target.clampedFinite(bounds) }
            var remaining = dt
            repeat {
                if !bounds.contains(s.position), s.target == nil { s.target = s.position.clampedFinite(bounds) }
                let step = min(remaining, 1 / 120.0)
                if let target = s.target {
                    s.velocity += (stiffness * (target - s.position) - damping * s.velocity) * step
                    s.position += s.velocity * step
                } else {
                    let decay = exp(-friction * step)
                    s.position += s.velocity * (1 - decay) / friction
                    s.velocity *= decay
                }
                remaining -= step
            } while remaining > 0
            if !bounds.contains(s.position), s.target == nil { s.target = s.position.clampedFinite(bounds) }
            if abs(s.velocity) < 0.05 && abs((s.target ?? s.position) - s.position) < 0.01 {
                s = Glide(position: s.target ?? s.position)
            } else { s.moving = true }
            ctx.wantsNextFrame = s.moving
        }
        ctx.state = s
        ctx.outputs = [.number(s.position), .number(s.velocity), .bool(s.moving), .pulse(moving && !s.moving)]
    }

    static let convertPosition = PatchDefinition(
        kind: "convertPosition", name: "Convert Position", category: .input,
        summary: "Convert a point from the attached view to another view or the screen, including rotation and scale.",
        inputs: [PortSpec("position", "Position", .point), PortSpec("to", "To View", .text),
                 PortSpec("fromAnchor", "From Anchor", .point), PortSpec("toAnchor", "To Anchor", .point),
                 PortSpec("reverse", "Reverse", .bool)],
        outputs: [PortSpec("position", "Position", .point), PortSpec("valid", "Valid", .bool),
                  PortSpec("space", "View ID", .text)]
    )

    static let cloneView = PatchDefinition(
        kind: "cloneView", name: "Clone View", category: .media,
        summary: "Mirror the attached view and its contents live. Connect Image to an Image view.",
        outputs: [PortSpec("image", "Image", .text), PortSpec("width", "Width", .number), PortSpec("height", "Height", .number)]
    )

    static let imageInfo = PatchDefinition(
        kind: "imageInfo", name: "Image Info", category: .media,
        summary: "Read image dimensions, aspect ratio and a dominant color from a picture available in the Viewer.",
        inputs: [PortSpec("image", "Image", .text)],
        outputs: [PortSpec("width", "Width", .number), PortSpec("height", "Height", .number),
                  PortSpec("aspect", "Aspect Ratio", .number), PortSpec("scale", "Scale", .number, .number(1)),
                  PortSpec("color", "Dominant Color", .color), PortSpec("ready", "Ready", .bool),
                  PortSpec("name", "Name", .text)]
    )
}
