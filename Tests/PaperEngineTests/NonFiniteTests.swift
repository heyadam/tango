import CoreGraphics
import Foundation
import Testing
import PaperModel
@testable import PaperEngine

/// Numbers that are not numbers, endless ones and the largest there are, fed straight to
/// the patches, the interpolation, the layout, the video playhead, SVG paths and touch
/// speeds: what comes out is always finite. A stored value is never one of these
/// (`normalize` drops them), but arithmetic upstream and scripts can make them.
@Suite struct NonFiniteTests {
    static let edges: [Double] = [.nan, .infinity, -.infinity, .greatestFiniteMagnitude, -.greatestFiniteMagnitude]

    /// Evaluates the standard patch `kind` once with `inputs`, starting from `state`.
    func evaluate(
        _ kind: String, _ inputs: [Value], state: (any Sendable)? = nil, dt: Double = 1.0 / 60
    ) throws -> EvalContext {
        let definition = try #require(PatchRegistry.standard.definition(kind))
        var context = EvalContext(
            inputs: inputs, outputs: definition.outputs.map { $0.defaultValue ?? .number(0) }, state: state, dt: dt, time: 0, valueType: .number
        )
        definition.evaluate(&context)
        return context
    }

    func finite(_ value: Value) -> Bool { value.isFinite }

    @Test func mathPatchesGiveFiniteNumbers() throws {
        for edge in Self.edges {
            for kind in ["abs", "round"] {
                let out = try evaluate(kind, [.number(edge)])
                #expect(finite(out.outputs[0]), "\(kind)(\(edge)) gave \(out.outputs[0])")
            }
            // Clamp: the value, or either end, at an edge. Not a number is the low end.
            for inputs in [[edge, 0, 1], [0.5, edge, 1], [0.5, 0, edge], [edge, edge, edge]] {
                let out = try evaluate("clamp", inputs.map(Value.number))
                #expect(finite(out.outputs[0]), "clamp\(inputs) gave \(out.outputs[0])")
            }
            for inputs in [[edge, 0, 1], [0.5, edge, 1], [0.5, 0, edge], [1, -.greatestFiniteMagnitude, .greatestFiniteMagnitude]] {
                let out = try evaluate("progress", inputs.map(Value.number))
                #expect(finite(out.outputs[0]), "progress\(inputs) gave \(out.outputs[0])")
            }
        }
        #expect(try evaluate("clamp", [.number(.nan), .number(2), .number(5)]).outputs[0] == .number(2))
        #expect(try evaluate("clamp", [.number(.infinity), .number(2), .number(5)]).outputs[0] == .number(5))
        #expect(try evaluate("abs", [.number(-.infinity)]).outputs[0] == .number(.greatestFiniteMagnitude))
        // Ordinary numbers are as they were.
        #expect(try evaluate("clamp", [.number(3), .number(5), .number(2)]).outputs[0] == .number(3))
        #expect(try evaluate("progress", [.number(5), .number(0), .number(10)]).outputs[0] == .number(0.5))
        #expect(try evaluate("round", [.number(2.6)]).outputs[0] == .number(3))
    }

    /// A control passes its value on untouched, but never one that is not a number.
    @Test func controlsGiveFiniteValues() throws {
        for edge in Self.edges {
            for kind in [PatchKind.slider, PatchKind.stepper, PatchKind.graph] {
                let out = try evaluate(kind, [.number(edge), .number(edge), .number(edge), .number(edge)])
                #expect(finite(out.outputs[0]), "\(kind)(\(edge)) gave \(out.outputs[0])")
            }
            let pad = try evaluate(PatchKind.pad, [.point(Point2(x: edge, y: edge)), .point(.zero), .point(Point2(x: edge, y: 1))])
            #expect(pad.outputs.allSatisfy(finite), "pad(\(edge)) gave \(pad.outputs)")
            let spring = try evaluate(PatchKind.springControl, [.number(edge), .number(edge)])
            #expect(spring.outputs.allSatisfy(finite))
            let curve = try evaluate(PatchKind.curve, [.number(edge), .number(edge), .number(edge), .number(edge)])
            #expect(CubicBezier(curve.outputs[0].textValue) != nil, "curve(\(edge)) gave \(curve.outputs[0])")
            let color = try evaluate(PatchKind.colorControl, [.color(ColorValue(red: edge, green: 0, blue: 0))])
            #expect(finite(color.outputs[0]))
        }
    }

    @Test func controlRangesKeepLargeValuesWhenRoundingWouldOverflow() {
        let limit = Double.greatestFiniteMagnitude
        for value in [limit, -limit] {
            let range = ControlRange.suggest(port: "width", value: value)
            #expect(range.min == min(value, 0) && range.max == max(value, 0))
            #expect(range.step.isFinite && range.step > 1)
        }
        #expect(ControlRange(min: .nan, max: 10, step: 1).fit(3.2) == 3)
        #expect(ControlRange(min: -.infinity, max: .infinity, step: 1).fit(limit / 2) == limit / 2)
        #expect(ControlRange(min: 0, max: limit, step: 1).fit(1e305) == 1e305)
    }

    @Test func transitionAndLerpStayFinite() throws {
        for edge in Self.edges {
            let cases: [(Value, Value, Double)] = [
                (.number(0), .number(1), edge),
                (.number(-.greatestFiniteMagnitude), .number(.greatestFiniteMagnitude), edge),
                (.point(Point2(x: 0, y: 5)), .point(Point2(x: 5, y: 5)), edge),
                (.size(Size2(width: 1, height: 1)), .size(Size2(width: -.greatestFiniteMagnitude, height: 2)), edge),
                (.color(.black), .color(.white), edge),
                (.number(-.greatestFiniteMagnitude), .number(.greatestFiniteMagnitude), 0.75),
            ]
            for (a, b, t) in cases {
                let mixed = Value.lerp(a, b, t)
                #expect(mixed.isFinite, "lerp(\(a), \(b), \(t)) gave \(mixed)")
                let out = try evaluate("transition", [.number(t), a, b])
                #expect(finite(out.outputs[0]), "transition(\(t), \(a), \(b)) gave \(out.outputs[0])")
            }
        }
        // Equal ends stay put whatever the progress; a progress that is no number stays at the start.
        #expect(Value.lerp(.point(Point2(x: 0, y: 5)), .point(Point2(x: 5, y: 5)), .infinity) == .point(Point2(x: .greatestFiniteMagnitude, y: 5)))
        #expect(Value.lerp(.number(3), .number(7), .nan) == .number(3))
        #expect(Value.lerp(.number(0), .number(10), 0.25) == .number(2.5))
    }

    @Test func anImpulseOfEndlessDurationStillEnds() throws {
        for duration in [Double.infinity, .nan, -.infinity, .greatestFiniteMagnitude] {
            var context = try evaluate("impulse", [.pulse(true), .number(duration)])
            #expect(finite(context.outputs[0]), "duration \(duration)")
            // An hour at most: run it in big steps, and it stops asking for frames.
            var steps = 0
            while context.wantsNextFrame, steps < 100 {
                context = try evaluate("impulse", [.pulse(false), .number(duration)], state: context.state, dt: 120)
                #expect(finite(context.outputs[0]), "duration \(duration)")
                steps += 1
            }
            #expect(!context.wantsNextFrame, "an impulse of \(duration) seconds never ended")
        }
        // A duration shortened while it runs keeps the value at most 1.
        let long = try evaluate("impulse", [.pulse(true), .number(10)])
        let short = try evaluate("impulse", [.pulse(false), .number(0.1)], state: long.state)
        #expect(short.outputs[0].numberValue <= 1)
    }

    @Test func dragValueAndSoundVolumeStayInRange() throws {
        for edge in Self.edges {
            let start = try evaluate("dragValue", [.bool(false), .number(0), .number(100), .number(edge)])
            let value = start.outputs[0].numberValue
            #expect(value.isFinite && (0...1).contains(value), "start \(edge) gave \(value)")
            // Pressed, then dragged by an edge or over a distance at one.
            let down = try evaluate("dragValue", [.bool(true), .number(0), .number(100), .number(0.5)])
            for inputs in [[1, edge, 100, 0.5], [1, 50, edge, 0.5]] {
                let dragged = try evaluate("dragValue", inputs.enumerated().map { $0 == 0 ? .bool(true) : .number($1) }, state: down.state)
                let value = dragged.outputs[0].numberValue
                #expect(value.isFinite && (0...1).contains(value), "drag \(inputs) gave \(value)")
            }
            let sound = try evaluate("playSound", [.pulse(true), .text("Tink"), .number(edge)])
            for case let .sound(_, volume) in sound.effects {
                #expect(volume.isFinite && (0...1).contains(volume), "volume \(edge) gave \(volume)")
            }
            #expect(sound.effects.count == 1)
        }
        // A drag that is no number leaves the value where it was.
        let down = try evaluate("dragValue", [.bool(true), .number(0), .number(100), .number(0.25)])
        let lost = try evaluate("dragValue", [.bool(true), .number(.nan), .number(100), .number(0.25)], state: down.state)
        #expect(lost.outputs[0] == .number(0.25))
    }

    @Test func layoutThatOverflowsPlacesEverythingSomewhereFinite() {
        let far = Double.greatestFiniteMagnitude
        for layout in ["Stack", "Grid"] {
            for (spacing, padding) in [(far, -far), (-far, far), (far, far)] {
                var stack = Layer(name: "Stack", kind: .view, properties: [
                    .layout: .text(layout), .spacing: .number(spacing),
                    .paddingHorizontal: .number(padding), .paddingVertical: .number(-padding),
                    .widthMode: .text("Auto"), .heightMode: .text("Auto"),
                ])
                stack.children = ["A", "B", "C"].map { name in
                    Layer(name: name, kind: .view, properties: [
                        .size: .size(Size2(width: far, height: far)), .widthMode: .text("Grow"), .heightMode: .text("Grow"),
                    ])
                }
                var screen = Layer(name: "Screen", kind: .screen)
                screen.children = [stack]
                let runtime = Runtime(document: Document(screen: screen, graph: Graph()))
                runtime.tick(dt: 1.0 / 60)
                func check(_ layer: ResolvedLayer) {
                    #expect(layer.value(.position).isFinite, "\(layout) \(spacing) \(padding): \(layer.name) at \(layer.value(.position))")
                    #expect(layer.value(.size).isFinite, "\(layout) \(spacing) \(padding): \(layer.name) is \(layer.value(.size))")
                    #expect(layer.contentLength.isFinite)
                    layer.children.forEach(check)
                }
                check(runtime.resolved)
            }
        }
    }

    @Test func aVideoAtAFarRateKeepsAFinitePlayhead() {
        for rate in [Double.greatestFiniteMagnitude, -.greatestFiniteMagnitude, 1e300] {
            let video = Layer(name: "Video", kind: .video, properties: [
                .video: .text("clip.mov"), .playing: .bool(true), .loops: .bool(true), .playbackRate: .number(rate),
                .size: .size(Size2(width: 100, height: 100)),
            ])
            var screen = Layer(name: "Screen", kind: .screen)
            screen.children = [video]
            let runtime = Runtime(document: Document(screen: screen, graph: Graph()))
            runtime.setVideoDuration(4, for: "clip.mov")
            // A long frame (a sleep, a stall) at a far rate overflows the time.
            for dt in [1.0 / 60, 2, 1.0 / 60] { runtime.tick(dt: dt) }
            let playhead = runtime.resolved.children.first?.playhead
            #expect(playhead.map { $0.time.isFinite && (0...4).contains($0.time) } ?? false, "rate \(rate): \(String(describing: playhead))")
        }
    }

    @Test func svgPathsWithFarNumbersDrawFinitely() throws {
        let far = "1.7e308"
        let paths = [
            "M\(far) \(far) l\(far) \(far)",
            "M0 0 h\(far) h\(far) v\(far) v\(far)",
            "M\(far) 0 C0 0 -\(far) 0 0 0 s\(far) \(far) 1 1",
            "M\(far) 0 Q-\(far) 0 0 0 t\(far) \(far)",
            "M0 0 A\(far) \(far) 0 1 1 \(far) \(far)",
            "M0 0 a\(far) 1 45 0 1 10 10 a1 \(far) \(far) 1 0 -10 -10",
            "M-\(far) -\(far) A1 1 0 0 1 \(far) \(far)",
        ]
        for d in paths {
            let path = try #require(SVGPath.parse(d), "\(d) drew nothing")
            path.applyWithBlock { element in
                let count: Int
                switch element.pointee.type {
                case .moveToPoint, .addLineToPoint: count = 1
                case .addQuadCurveToPoint: count = 2
                case .addCurveToPoint: count = 3
                default: count = 0
                }
                for index in 0..<count {
                    let point = element.pointee.points[index]
                    #expect(point.x.isFinite && point.y.isFinite, "\(d): \(point)")
                }
            }
        }
    }

    @Test func aTouchMovedFarInATinyStepHasAFiniteSpeed() {
        var arena = GestureArena()
        arena.begin(id: 0, at: Point2(x: -Double.greatestFiniteMagnitude, y: 0), time: 0, candidates: [])
        arena.move(id: 0, to: Point2(x: Double.greatestFiniteMagnitude, y: 0))
        arena.advance(time: 1e-300, dt: 1e-300)
        let touch = arena.touch(0)
        #expect(touch.map { $0.velocity.x.isFinite && $0.velocity.y.isFinite } ?? false, "\(String(describing: touch?.velocity))")
        arena.move(id: 0, to: Point2(x: 0, y: 0))
        arena.advance(time: 1, dt: .infinity)
        arena.advance(time: 2, dt: .nan)
        let later = arena.touch(0)
        #expect(later.map { $0.velocity.x.isFinite && $0.velocity.y.isFinite } ?? false, "\(String(describing: later?.velocity))")
    }

    @Test func farTouchesKeepTheirPositionTranslationAndVelocity() throws {
        let hit = GestureArena.Hit(layer: LayerID(), instance: 0)
        let limit = Double.greatestFiniteMagnitude
        let start = Point2(x: -limit, y: 0), finish = Point2(x: limit, y: 0)
        let pan = GestureArena.Kind.pan(direction: .horizontal, minFingers: 2, maxFingers: 2)
        for kind in [pan, .touch, .scroll(horizontal: true, moving: false)] {
            var arena = GestureArena()
            let fingers = kind == pan ? 2 : 1
            for id in 0..<fingers {
                arena.begin(id: id, at: start, time: 0, candidates: [.init(owner: 1, hit: hit, kind: kind)])
            }
            for id in 0..<fingers { arena.move(id: id, to: finish) }
            arena.advance(time: 0.01, dt: 0.01)
            let reading = try #require(arena.reading(owner: 1, hit: hit))
            #expect(reading.isActive && reading.position == finish && reading.translation == finish)
            if kind == pan { #expect(reading.velocity == finish) }
            _ = arena.end(id: 0, at: finish, time: 0.02)
            #expect(arena.reading(owner: 1, hit: hit)?.translation == finish)
        }
    }
}
