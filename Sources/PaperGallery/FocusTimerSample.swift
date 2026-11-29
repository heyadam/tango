import Foundation
import PaperModel
import PaperEngine

extension SampleDocuments {
    public struct FocusTimer {
        public let document: Document
        public let ring: LayerID
        public let clockText: LayerID
        public let startButton: LayerID
        public let startLabel: LayerID
        public let modeControl: LayerID
        public let running: NodeID
    }

    /// A radial progress arc shader with a glowing leading dot. Uses no `time` uniform:
    /// driven strictly by progress (0..1) and mood color, so idle CPU is zero when paused.
    static let focusRingShader = """
    struct Inputs {
        float progress = 1.0;
        float4 accent = float4(0.29, 0.36, 0.94, 1.0);
        float4 track = float4(0.90, 0.89, 0.86, 1.0);
    };

    float4 shader(Frame frame, Inputs in) {
        float2 mid = frame.size * 0.5;
        float2 p = frame.position - mid;
        float r = min(mid.x, mid.y) - 18.0;
        float thickness = 11.0;
        float distRing = abs(length(p) - r) - thickness * 0.5;
        float ringAlpha = smoothstep(1.2, -1.2, distRing);

        // Angle clockwise from 12 o'clock, normalized 0..1.
        float angle = atan2(p.x, -p.y);
        if (angle < 0.0) { angle += 6.2831853; }
        float frac = angle / 6.2831853;

        float prog = saturate(in.progress);
        float filled = smoothstep(prog + 0.004, prog - 0.004, frac);
        if (prog <= 0.001) { filled = 0.0; }

        // Soft rounded end-cap at the leading edge of the progress arc.
        float tipAngle = prog * 6.2831853;
        float2 tip = float2(sin(tipAngle), -cos(tipAngle)) * r;
        float tipDist = length(p - tip);
        float cap = smoothstep(thickness * 0.5 + 1.2, thickness * 0.5 - 1.2, tipDist);
        float glow = exp(-tipDist / 16.0) * 0.32 * step(0.01, prog);

        // Start cap at 12 o'clock so the arc begins smoothly.
        float2 startPt = float2(0.0, -r);
        float startCap = smoothstep(thickness * 0.5 + 1.2, thickness * 0.5 - 1.2, length(p - startPt)) * step(0.01, prog);

        float arc = max(ringAlpha * filled, max(cap, startCap));
        float3 baseCol = in.track.rgb;
        float3 col = mix(baseCol, in.accent.rgb, arc);
        float a = max(ringAlpha, arc);

        // Subtle luminous halo around the leading dot.
        col = mix(in.accent.rgb, col, a) + in.accent.rgb * glow * (1.0 - arc * 0.5);
        a = max(a, glow);

        float4 inside = content(frame, frame.position);
        float3 finalCol = mix(saturate(col), inside.rgb, inside.a);
        return float4(finalCol, max(a, inside.a));
    }
    """

    /// Calm Pomodoro focus timer demonstrating ambient state signifiers and low-clutter
    /// hierarchy: switch between Focus (25 min) and Break (5 min), and start or pause a
    /// live countdown whose radial ring shader rests completely when paused.
    public static func focusTimer() -> FocusTimer {
        typealias S = ExampleStyle
        let w = S.device.width
        let focusColor = S.accent
        let breakColor = S.sage

        let clockText = S.text("Clock", "25:00", at: Point2(x: 0, y: 102), size: 54, weight: 700,
                               color: S.ink, width: 292, align: "Center")
        var monoClock = clockText
        monoClock.properties[.fontFamily] = .text("SF Pro Rounded")

        let sessionLabel = S.text("Session", "DEEP WORK", at: Point2(x: 0, y: 170), size: 12, weight: 700,
                                  color: S.secondary, width: 292, align: "Center")

        var ring = Layer.new(.shader, name: "Progress Ring")
        ring.shader = ShaderUse(source: focusRingShader, inputs: [
            "progress": .number(1.0), "accent": .color(focusColor),
        ])
        ring.properties = [
            .position: .point(Point2(x: (w - 292) / 2, y: 230)),
            .size: .size(Size2(width: 292, height: 292)),
            .fill: .color(.clear),
        ]
        ring.children = [monoClock, sessionLabel]

        let statusPill = Layer(name: "Status Pill", kind: .view, properties: [
            .position: .point(Point2(x: (w - 148) / 2, y: 544)), .size: .size(Size2(width: 148, height: 32)),
            .fill: .color(S.surface), .cornerRadius: .number(16),
            .shadowColor: .color(S.shadow), .shadowRadius: .number(8), .shadowOffset: .point(Point2(x: 0, y: 2)),
            .layout: .text("Stack"), .axis: .text("Horizontal"), .alignment: .text("Center"), .distribution: .text("Center"),
            .spacing: .number(6),
        ], children: [
            S.symbol("Dot", "circle.fill", side: 8, color: focusColor),
            S.text("Status", "Ready to focus", size: 13, weight: 600, color: S.secondary),
        ])

        let startGlyph = S.symbol("Glyph", "play.fill", side: 18, color: .white)
        let startLabel = S.text("Label", "Start Focus", size: 17, weight: 600, color: .white)
        let startButton = Layer(name: "Start Button", kind: .view, properties: [
            .position: .point(Point2(x: S.margin, y: 616)), .size: .size(Size2(width: S.column, height: 56)),
            .fill: .color(focusColor), .cornerRadius: .number(28),
            .shadowColor: .color(S.shadow), .shadowRadius: .number(14), .shadowOffset: .point(Point2(x: 0, y: 6)),
            .layout: .text("Stack"), .axis: .text("Horizontal"), .alignment: .text("Center"), .distribution: .text("Center"),
            .spacing: .number(10),
        ], children: [startGlyph, startLabel])

        let screen = Layer(name: "Screen", kind: .screen, properties: [.fill: .color(S.paper)],
                           children: S.header("Studio", "Focus Timer") + [
                               ring, statusPill, startButton,
                               S.hint("Tap Start or switch session", y: 742),
                           ])

        var b = Builder(screen: screen)

        // Row 1: Mode switcher (Focus 25m vs Break 5m) shifts accent mood and duration.
        let modeControl = b.place(
            ComponentLibrary.iOS("Segmented Control"), name: "Session Mode",
            at: Point2(x: 56, y: 162), width: w - 112,
            inputs: ["Segments": .text("Focus · 25m, Break · 5m"), "Selected": .number(0)],
            patchAt: Point2(x: 48, y: 96)
        )
        let modeSpring = b.add("spring", at: Point2(x: 336, y: 96), name: "Mood", inputs: [
            "response": .number(0.45), "damping": .number(0.85),
        ])
        let moodColor = b.add("transition", at: Point2(x: 624, y: 96), name: "Accent Color", type: .color, inputs: [
            "start": .color(focusColor), "end": .color(breakColor),
        ])

        // Row 2: Start / Pause toggles the clock; it runs only while active and stops at zero.
        let tapStart = b.attach(PatchKind.tap, to: startButton.id, at: Point2(x: 48, y: 408))
        let stopPulse = b.add("eitherPulse", at: Point2(x: 48, y: 600), name: "Stop")
        let running = b.add("switch", at: Point2(x: 336, y: 408), name: "Running")
        let clock = b.add("time", at: Point2(x: 624, y: 408), name: "Clock", inputs: ["running": .bool(false)])
        let timer = b.document.graph.add(PatchNode(
            kind: PatchKind.javascript, position: PatchGrid.snap(Point2(x: 912, y: 408)), name: "Countdown",
            script: """
            // Formats remaining time and progress for either a 25-minute focus block or 5-minute break.
            // Emits `finished` when a session hits zero so Running turns off and resets cleanly on restart.
            inputs = { elapsed: 0, mode: 0, running: false };
            outputs = { clock: "25:00", progress: 1, session: "DEEP WORK", button: "Start Focus", glyph: "play.fill", status: "Ready to focus", finished: pulse() };

            let lastMode = 0, offset = 0, completed = false;
            function evaluate(inputs, outputs) {
              const isBreak = inputs.mode >= 0.5;
              const modeInt = isBreak ? 1 : 0;
              if (modeInt !== lastMode) {
                lastMode = modeInt;
                offset = inputs.elapsed;
                completed = false;
              }
              if (inputs.running && completed) {
                offset = inputs.elapsed;
                completed = false;
              }
              const total = isBreak ? 300 : 1500;
              const spent = Math.max(0, inputs.elapsed - offset);
              const left = Math.max(0, total - spent);
              const justFinished = inputs.running && !completed && left <= 0;
              if (justFinished) {
                completed = true;
              }
              const active = inputs.running && !completed;
              const mins = Math.floor(left / 60);
              const secs = Math.floor(left % 60);
              outputs.clock = String(mins).padStart(2, "0") + ":" + String(secs).padStart(2, "0");
              outputs.progress = left / total;
              outputs.session = isBreak ? "SHORT BREAK" : "DEEP WORK";
              outputs.button = active ? "Pause" : (completed ? (isBreak ? "Restart Break" : "Restart Focus") : (isBreak ? "Start Break" : "Start Focus"));
              outputs.glyph = active ? "pause.fill" : (completed ? "arrow.counterclockwise" : "play.fill");
              outputs.status = active ? (isBreak ? "Resting" : "Focusing") : (completed ? "Session complete" : (isBreak ? "Take a breath" : "Ready to focus"));
              outputs.finished = justFinished;
            }
            """
        ))

        let ringView = b.view(ring.id, at: Point2(x: 1200, y: 96))
        let btnFill = b.property(.fill, of: startButton.id, at: Point2(x: 1200, y: 288))
        let clockOut = b.property(.text, of: monoClock.id, at: Point2(x: 1200, y: 456))
        let sessionOut = b.property(.text, of: sessionLabel.id, at: Point2(x: 1200, y: 600))
        let btnLabel = b.property(.text, of: startLabel.id, at: Point2(x: 1200, y: 744))
        let btnGlyph = b.property(.symbol, of: startGlyph.id, at: Point2(x: 1200, y: 888))
        let statusText = b.property(.text, of: statusPill.children[1].id, at: Point2(x: 1200, y: 1032))
        let dotFill = b.property(.fill, of: statusPill.children[0].id, at: Point2(x: 1200, y: 1176))

        b.wire(modeControl.node!, "Selected", to: modeSpring, "target")
        b.connect(modeSpring, "value", to: moodColor, "progress")
        b.connect(moodColor, "value", to: ringView, ShaderUse.portID("accent"))
        b.connect(moodColor, "value", to: btnFill, "value")
        b.connect(moodColor, "value", to: dotFill, "value")

        b.connect(tapStart, "tapped", to: running, "flip")
        b.wire(modeControl.node!, "Changed", to: stopPulse, "a")
        b.connect(timer, "finished", to: stopPulse, "b")
        b.connect(stopPulse, "pulse", to: running, "turnOff")
        b.connect(running, "on", to: clock, "running")
        b.connect(clock, "time", to: timer, "elapsed")
        b.wire(modeControl.node!, "Selected", to: timer, "mode")
        b.connect(running, "on", to: timer, "running")
        b.connect(timer, "progress", to: ringView, ShaderUse.portID("progress"))
        b.connect(timer, "clock", to: clockOut, "value")
        b.connect(timer, "session", to: sessionOut, "value")
        b.connect(timer, "button", to: btnLabel, "value")
        b.connect(timer, "glyph", to: btnGlyph, "value")
        b.connect(timer, "status", to: statusText, "value")

        b.note("Mood · Session type shifts the accent color", around: [modeSpring, moodColor])
        b.note("Timer · Stops at zero and resets on restart", around: [tapStart, stopPulse, running, clock, timer])

        return FocusTimer(
            document: b.document, ring: ring.id, clockText: monoClock.id,
            startButton: startButton.id, startLabel: startLabel.id,
            modeControl: modeControl.layer, running: running
        )
    }
}
