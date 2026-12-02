import Foundation
import PaperModel
import PaperEngine

extension SampleDocuments {
    public struct NowPlaying {
        public let document: Document
        public let background: LayerID
        public let cover: LayerID
        public let play: LayerID
        public let glyph: LayerID
        public let played: LayerID
        public let playing: NodeID
        public let energy: NodeID

        public static let coverSide: Double = 330
        public static let trackWidth: Double = 330
        /// The song's length and where it starts, in seconds.
        public static let duration: Double = 223
        public static let start: Double = 72
    }

    static let meshSource = """
    // A living mesh of color: four soft lights drift and swirl over a dark ground.
    // Energy makes them brighter, bigger and quicker; at 0 they barely move.
    struct Inputs {
        float energy = 1;
        float4 ground = float4(0.05, 0.03, 0.10, 1);
        float4 first = float4(0.98, 0.33, 0.42, 1);
        float4 second = float4(0.52, 0.24, 0.95, 1);
        float4 third = float4(0.10, 0.50, 0.95, 1);
        float4 fourth = float4(1.0, 0.60, 0.26, 1);
    };

    float mesh_hash(float2 p) {
        return fract(sin(dot(p, float2(12.9898, 78.233))) * 43758.5453);
    }

    float3 mesh_light(float2 p, float2 center, float reach, float3 color) {
        float2 d = p - center;
        return color * exp(-dot(d, d) / (reach * reach));
    }

    float4 shader(Frame frame, Inputs in) {
        float tall = frame.size.y / max(frame.size.x, 1.0);
        float2 p = float2(frame.uv.x, frame.uv.y * tall);
        float t = frame.time * (0.08 + 0.32 * in.energy);
        // The space itself swirls a little, so the lights bend as they pass.
        p += 0.05 * float2(sin(p.y * 5.0 + t * 1.3), cos(p.x * 4.0 - t));
        float reach = 0.34 + 0.14 * in.energy;
        float3 c = in.ground.rgb;
        c += mesh_light(p, float2(0.20 + 0.25 * sin(t * 0.9), tall * (0.22 + 0.10 * cos(t * 0.7))), reach, in.first.rgb);
        c += mesh_light(p, float2(0.85 + 0.15 * cos(t * 0.6), tall * (0.40 + 0.12 * sin(t * 0.8))), reach, in.second.rgb);
        c += mesh_light(p, float2(0.30 + 0.20 * cos(t * 0.5 + 2.0), tall * (0.72 + 0.10 * sin(t * 0.6))), reach * 1.2, in.third.rgb);
        c += mesh_light(p, float2(0.75 + 0.20 * sin(t * 0.7 + 1.0), tall * (0.92 + 0.06 * cos(t))), reach, in.fourth.rgb);
        // Softly brought down where the lights add up, and dimmer at rest.
        c = c / (1.0 + c * 0.55);
        c *= 0.5 + 0.5 * in.energy;
        // A fine grain, as in print.
        c += (mesh_hash(frame.position + fract(frame.time) * 91.0) - 0.5) * 0.035;
        return float4(c, 1);
    }
    """

    static let coverSource = """
    // The album's cover: a moon over the sea at dusk, its path on the water shimmering.
    // Energy is how fast the water moves.
    struct Inputs {
        float energy = 1;
    };

    float4 shader(Frame frame, Inputs in) {
        float2 uv = frame.uv;
        float t = frame.time * (0.3 + 0.9 * in.energy);
        float horizon = 0.6;
        float2 moon = float2(0.5, 0.36);
        float3 color;
        if (uv.y < horizon) {
            color = mix(float3(0.12, 0.06, 0.28), float3(0.98, 0.45, 0.48), pow(uv.y / horizon, 1.7));
            float d = length(uv - moon);
            color += float3(1.0, 0.62, 0.55) * 0.45 * exp(-d * d * 28.0);
            color = mix(color, float3(1.0, 0.95, 0.85), smoothstep(0.125, 0.118, d));
        } else {
            float depth = (uv.y - horizon) / (1.0 - horizon);
            color = mix(float3(0.42, 0.14, 0.38), float3(0.04, 0.03, 0.13), sqrt(depth));
            // The moon's path: broken stripes that ripple and narrow toward the horizon.
            float ripple = 0.5 + 0.5 * sin(uv.y * 150.0 - t * 2.5 + sin(uv.x * 30.0 + t) * 2.0);
            float width = 0.03 + depth * 0.2;
            float path = smoothstep(width, 0.0, abs(uv.x - 0.5 + 0.015 * sin(uv.y * 40.0 + t)));
            color += float3(1.0, 0.78, 0.62) * path * smoothstep(0.35, 0.75, ripple) * (1.0 - depth * 0.5);
        }
        return float4(color, 1);
    }
    """

    /// A music player whose whole screen is alive while it plays: a mesh of light behind,
    /// a cover that shimmers, glass controls over both. Pause and everything settles: the
    /// cover sinks back, the light dims and slows, the clock stops.
    public static func nowPlaying() -> NowPlaying {
        typealias S = ExampleStyle
        typealias Library = ComponentLibrary
        let w = S.device.width
        let white = ColorValue(white: 1)
        func faint(_ alpha: Double) -> ColorValue { ColorValue(white: 1, alpha: alpha) }

        var background = Layer.new(.shader, name: "Light")
        background.shader = ShaderUse(source: meshSource)
        background.properties[.size] = .size(S.device)

        func glassButton(_ name: String, symbol: String, at point: Point2, side: Double, glyph: Double) -> Layer {
            Library.glass(name, [
                .position: .point(point), .size: .size(Size2(width: side, height: side)),
                .layout: .text("Stack"), .axis: .text("Horizontal"), .alignment: .text("Center"), .distribution: .text("Center"),
            ], radius: side / 2, inputs: ["tint": .color(ColorValue(white: 1, alpha: 0.12))],
            [S.symbol("Glyph", symbol, side: glyph, color: white, weight: 700)])
        }
        let collapse = glassButton("Collapse", symbol: "chevron.down", at: Point2(x: S.margin, y: 70), side: 44, glyph: 16)
        let more = glassButton("More", symbol: "ellipsis", at: .zero, side: 44, glyph: 18)
            .pinned(S.Pin.topRight, at: Point2(x: -S.margin, y: 70))
        let source = S.text("Source", "PLAYING FROM PLAYLIST", size: 11, weight: 700,
                            color: faint(0.6), width: w - 160, align: "Center").pinned(S.Pin.top, at: Point2(x: 0, y: 72))
        let playlist = S.text("Playlist", "Late Drive", size: 15, weight: 600,
                              color: white, width: w - 160, align: "Center").pinned(S.Pin.top, at: Point2(x: 0, y: 89))

        let side = NowPlaying.coverSide
        var cover = Layer.new(.shader, name: "Cover")
        cover.shader = ShaderUse(source: coverSource)
        cover.properties[.anchor] = .point(S.Pin.top)
        cover.properties[.position] = .point(Point2(x: 0, y: 142))
        cover.properties[.size] = .size(Size2(width: side, height: side))
        cover.properties[.cornerRadius] = .number(24)
        cover.properties[.shadowColor] = .color(ColorValue(white: 0, alpha: 0.45))
        cover.properties[.shadowRadius] = .number(36)
        cover.properties[.shadowOffset] = .point(Point2(x: 0, y: 18))

        let left = (w - NowPlaying.trackWidth) / 2
        let title = S.text("Song", "Night Swim", at: Point2(x: left, y: 500), size: 26, weight: 700, color: white)
        let artist = S.text("Artist", "Moon Static", at: Point2(x: left, y: 534), size: 19, color: faint(0.62))
        let heart = S.symbol("Heart", "heart.fill", at: Point2(x: w - left - 26, y: 512), side: 24, color: faint(0.9))
        let track = Layer(name: "Track", kind: .view, properties: [
            .position: .point(Point2(x: left, y: 588)), .size: .size(Size2(width: NowPlaying.trackWidth, height: 6)),
            .fill: .color(faint(0.22)), .cornerRadius: .number(3),
        ])
        let played = Layer(name: "Played", kind: .view, properties: [
            .position: .point(Point2(x: left, y: 588)), .size: .size(Size2(width: 106, height: 6)),
            .fill: .color(white), .cornerRadius: .number(3),
        ])
        let elapsed = S.text("Elapsed", "1:12", at: Point2(x: left, y: 604), size: 13, weight: 600, color: faint(0.55))
        let remaining = S.text("Remaining", "-2:31", at: Point2(x: w - left - 60, y: 604), size: 13, weight: 600,
                               color: faint(0.55), width: 60, align: "Right")

        let glyph = S.symbol("Glyph", "pause.fill", side: 30, color: white)
        let play = Library.glass("Play", [
            .size: .size(Size2(width: 84, height: 84)),
            .layout: .text("Stack"), .axis: .text("Horizontal"), .alignment: .text("Center"), .distribution: .text("Center"),
        ], radius: 42, inputs: ["tint": .color(ColorValue(white: 1, alpha: 0.18))], [glyph])
        let controls = Layer(name: "Controls", kind: .view, properties: [
            .position: .point(Point2(x: 0, y: 642)), .size: .size(Size2(width: w, height: 84)),
            .layout: .text("Stack"), .axis: .text("Horizontal"), .alignment: .text("Center"), .distribution: .text("Center"),
            .spacing: .number(44),
        ], children: [
            S.symbol("Back", "backward.fill", side: 34, color: white),
            play,
            S.symbol("Forward", "forward.fill", side: 34, color: white),
        ])
        let dock = Library.glass("Dock", [
            .anchor: .point(S.Pin.bottom), .position: .point(Point2(x: 0, y: -36)), .size: .size(Size2(width: 210, height: 52)),
            .layout: .text("Stack"), .axis: .text("Horizontal"), .alignment: .text("Center"), .distribution: .text("Center"),
            .spacing: .number(44),
        ], radius: 26, inputs: ["tint": .color(ColorValue(white: 1, alpha: 0.12))], [
            S.symbol("Lyrics", "quote.bubble", side: 20, color: faint(0.85)),
            S.symbol("Output", "airplayaudio", side: 20, color: faint(0.85)),
            S.symbol("Queue", "list.bullet", side: 20, color: faint(0.85)),
        ])
        let screen = Layer(name: "Screen", kind: .screen, properties: [.fill: .color(.black)], children: [
            background, collapse, source, playlist, more, cover, title, artist, heart, track, played, elapsed, remaining,
            controls, S.hint(S.pointing(mac: "Click pause, then play", touch: "Tap pause, then play"), y: 740, dark: true), dock,
        ])

        var b = Builder(screen: screen)
        // Playing or not.
        let tap = b.interaction(on: play.id, at: Point2(x: 48, y: 96))
        let playing = b.add("switch", at: Point2(x: 48, y: 96), name: "Playing", inputs: ["start": .bool(true)])
        let symbol = b.add("if", at: Point2(x: 336, y: 96), name: "Play or Pause", type: .text, inputs: [
            "then": .text("pause.fill"), "else": .text("play.fill"),
        ])
        let glyphSymbol = b.property(.symbol, of: glyph.id, at: Point2(x: 624, y: 96))
        b.connect(tap, "tap", to: playing, "flip")
        b.connect(playing, "on", to: symbol, "condition")
        b.connect(symbol, "value", to: glyphSymbol, "value")

        // How alive everything is: one spring, read by both shaders and the cover.
        let energy = b.add("spring", at: Point2(x: 48, y: 384), name: "Energy", inputs: [
            "target": .number(1), "response": .number(0.7), "damping": .number(0.9),
        ])
        let grow = b.add("transition", at: Point2(x: 336, y: 384), name: "Cover Size", type: .number, inputs: [
            "start": .number(0.82), "end": .number(1),
        ])
        let lift = b.add("transition", at: Point2(x: 336, y: 552), name: "Cover Shadow", type: .number, inputs: [
            "start": .number(12), "end": .number(36),
        ])
        let light = b.view(background.id, at: Point2(x: 912, y: 384))
        let coverView = b.view(cover.id, at: Point2(x: 1200, y: 384))
        b.connect(playing, "on", to: energy, "target")
        b.connect(energy, "value", to: light, ShaderUse.portID("energy"))
        b.connect(energy, "value", to: coverView, ShaderUse.portID("energy"))
        b.connect(energy, "value", to: grow, "progress")
        b.connect(energy, "value", to: lift, "progress")
        b.connect(grow, "value", to: coverView, LayerProperty.scale.rawValue)
        b.connect(lift, "value", to: coverView, LayerProperty.shadowRadius.rawValue)

        // The clock runs only while playing; a script writes it as the player shows it.
        let time = b.add("time", at: Point2(x: 48, y: 816))
        let clock = b.document.graph.add(PatchNode(
            kind: PatchKind.javascript, position: PatchGrid.snap(Point2(x: 336, y: 816)), name: "Clock",
            script: """
            // Seconds played, as the times beside the bar and how far along it is.
            inputs = { seconds: 0 };
            outputs = { elapsed: "", remaining: "", progress: 0 };

            const length = \(Int(NowPlaying.duration)), start = \(Int(NowPlaying.start));
            function clock(s) {
              s = Math.max(0, Math.floor(s));
              return Math.floor(s / 60) + ":" + String(s % 60).padStart(2, "0");
            }
            function evaluate(inputs, outputs) {
              const at = (start + inputs.seconds) % length;
              outputs.elapsed = clock(at);
              outputs.remaining = "-" + clock(length - at);
              outputs.progress = at / length;
            }
            """
        ))
        let width = b.add("transition", at: Point2(x: 624, y: 816), name: "Played Width", type: .number, inputs: [
            "start": .number(0), "end": .number(NowPlaying.trackWidth),
        ])
        let elapsedText = b.property(.text, of: elapsed.id, at: Point2(x: 912, y: 768))
        let remainingText = b.property(.text, of: remaining.id, at: Point2(x: 912, y: 936))
        let playedView = b.view(played.id, at: Point2(x: 912, y: 1104))
        b.connect(playing, "on", to: time, "running")
        b.connect(time, "time", to: clock, "seconds")
        b.connect(clock, "elapsed", to: elapsedText, "value")
        b.connect(clock, "remaining", to: remainingText, "value")
        b.connect(clock, "progress", to: width, "progress")
        b.connect(width, "value", to: playedView, "width")

        b.note("Play · A tap flips Playing", around: [playing, symbol])
        b.note("Energy · One spring drives shaders and cover", around: [energy, grow, lift])
        b.note("Clock · Runs while playing", around: [time, clock, width])

        return NowPlaying(
            document: b.document, background: background.id, cover: cover.id, play: play.id, glyph: glyph.id,
            played: played.id, playing: playing, energy: energy
        )
    }
}
