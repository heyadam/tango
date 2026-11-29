import Foundation
import PaperModel
import PaperEngine

extension SampleDocuments {
    public struct SkiTrack {
        public let document: Document
        public let overview: LayerID
        public let explorer: LayerID
        public let overviewStage: LayerID
        public let explorerStage: LayerID
        public let runRows: [LayerID]
        public let runTabs: [LayerID]
        public let runPill: LayerID
        public let back: LayerID
        public let cameraButton: LayerID
        public let cameraLabel: LayerID
        public let playButton: LayerID
        public let playLabel: LayerID
        public let scrubArea: LayerID
        public let liveSpeed: LayerID
        public let liveElevation: LayerID
        public let liveGrade: LayerID
        public let liveTime: LayerID
        public let engine: NodeID

        /// Scene object ids shared by Overview and Explorer scenes.
        public static let mountain = "mountain"
        public static let runIDs = ["run0", "run1", "run2"]
        public static let beacon = "beacon"
        public static let beaconRing = "beaconring"
        public static let snow = "snow"

        /// Mountain placement in the Overview card vs the full-bleed Explorer.
        public static let overviewMountainY = -0.02
        public static let overviewMountainScale = 2.08
        public static let explorerMountainY = 0.66
        public static let explorerMountainScale = 2.16
    }

    /// Crisp high-altitude alpine sky gradient behind the 3D mountain, with a subtle sunlit
    /// horizon halo and elevation atmospheric depth. No clock: zero idle CPU.
    static let skiSkyShader = """
    struct Inputs {
        float4 top = float4(0.043, 0.086, 0.176, 1.0);
        float4 mid = float4(0.098, 0.196, 0.353, 1.0);
        float4 bottom = float4(0.184, 0.322, 0.494, 1.0);
        float4 accent = float4(1.0, 0.353, 0.173, 1.0);
        float yaw = 24.0;
    };

    float4 shader(Frame frame, Inputs in) {
        float2 uv = frame.uv;
        float2 size = max(frame.size, float2(1.0, 1.0));
        float3 col = mix(in.top.rgb, in.mid.rgb, smoothstep(0.0, 0.52, uv.y));
        col = mix(col, in.bottom.rgb, smoothstep(0.45, 1.0, uv.y));

        // Subtle alpine sun glow drifting softly with the camera orbit.
        float sunX = clamp(0.76 - sin(in.yaw * 0.0174533) * 0.22, 0.12, 0.88);
        float2 sunPos = float2(sunX, 0.22);
        float2 aspect = float2(size.x / size.y, 1.0);
        float d = length((uv - sunPos) * aspect);
        col += float3(0.55, 0.76, 1.0) * exp(-d * d * 4.2) * 0.26;
        col += float3(1.0, 0.94, 0.84) * exp(-d * d * 24.0) * 0.20;

        // Soft accent aura echoing the selected ski run near the lower slope.
        float ad = length((uv - float2(0.50, 0.58)) * aspect);
        col += in.accent.rgb * exp(-ad * ad * 4.5) * 0.10;

        // Clean alpine vignette to frame floating white typography.
        float2 v = (uv - 0.5) * float2(0.95, 1.05);
        col *= 1.0 - 0.26 * dot(v, v);
        return float4(col, 1.0);
    }
    """

    /// Interactive elevation and speed profile curve for the 3 ski runs, colored by speed
    /// heat with a luminous scrub reticle and progress emphasis. No clock: zero idle CPU.
    static let skiProfileShader = """
    struct Inputs {
        float run = 0.0;
        float progress = 0.0;
        float active = 0.0;
        float4 accent = float4(1.0, 0.353, 0.173, 1.0);
    };

    // Normalized descent elevation curve (1 near summit -> 0.12 at base) for each run.
    float ski_elev_one(float x, int r) {
        if (r == 0) {
            // Glacier Bowl: steep upper chute, fast mid-bowl drop, short runout.
            float base = mix(0.88, 0.14, pow(x, 0.82));
            return clamp(base + 0.055 * sin(x * 8.2 + 0.5) * (1.0 - x * 0.5), 0.12, 0.90);
        } else if (r == 1) {
            // Timberline: rolling ridge traverse, steady blue pitch, rhythmic turns.
            float base = mix(0.84, 0.14, pow(x, 1.06));
            return clamp(base + 0.060 * sin(x * 7.0 - 0.4) * sin(x * 3.14159), 0.12, 0.88);
        } else {
            // Valley Cruiser: gentle panoramic descent with wide smooth benches.
            float base = mix(0.76, 0.16, x);
            return clamp(base + 0.045 * sin(x * 9.5 + 0.9) * sin(x * 3.14159), 0.12, 0.84);
        }
    }

    float ski_elev(float x, float run) {
        float r0 = clamp(run, 0.0, 1.0);
        float r1 = clamp(run - 1.0, 0.0, 1.0);
        return mix(mix(ski_elev_one(x, 0), ski_elev_one(x, 1), r0), ski_elev_one(x, 2), r1);
    }

    float4 shader(Frame frame, Inputs in) {
        float2 size = max(frame.size, float2(1.0, 1.0));
        float2 uv = frame.uv;
        float prog = clamp(in.progress, 0.0, 1.0);
        float active = clamp(in.active, 0.0, 1.0);
        float3 accent = in.accent.rgb;

        // Subtle recessed dark-glass well with fine elevation gridlines.
        float3 col = float3(0.055, 0.095, 0.175);
        float padX = 0.035;
        float cx = (uv.x - padX) / max(1.0 - 2.0 * padX, 0.001);
        float cy = 1.0 - uv.y;
        float inX = step(0.0, cx) * step(cx, 1.0);

        float g1 = smoothstep(0.9, 0.0, abs(cy - 0.30) * size.y);
        float g2 = smoothstep(0.9, 0.0, abs(cy - 0.60) * size.y);
        col += float3(1.0) * (g1 + g2) * 0.055;

        float x = clamp(cx, 0.0, 1.0);
        float yVal = ski_elev(x, in.run);
        float eps = 0.012;
        float yPrev = ski_elev(max(x - eps, 0.0), in.run);
        float yNext = ski_elev(min(x + eps, 1.0), in.run);
        float dydx = (yNext - yPrev) / max(min(x + eps, 1.0) - max(x - eps, 0.0), 0.001);
        float plotW = max(size.x * (1.0 - 2.0 * padX), 1.0);
        float slopePx = dydx * (size.y / plotW);
        float perpPx = abs((cy - yVal) * size.y) / sqrt(1.0 + slopePx * slopePx);

        // Local steepness drives speed-heat tint (cool ice-cyan on flats -> run accent on steep pitches).
        float steep = clamp(-dydx * 0.95, 0.0, 1.0);
        float3 heat = mix(float3(0.32, 0.80, 1.0), accent, smoothstep(0.18, 0.85, steep));

        // Emphasize completed portion of the run up to the skier's position.
        float ahead = smoothstep(prog - 0.008, prog + 0.008, x);
        float emphasis = mix(1.0, 0.34, ahead);

        if (inX > 0.5 && cy < yVal) {
            float below = clamp((yVal - cy) / max(yVal, 0.001), 0.0, 1.0);
            float fillA = pow(1.0 - below, 1.6) * 0.42 * emphasis;
            col = mix(col, heat, fillA);
        }

        if (inX > 0.5) {
            float glow = exp(-perpPx * 0.24) * 0.42 * emphasis;
            col += heat * glow;
            float stroke = smoothstep(2.6, 1.1, perpPx);
            float3 strokeCol = mix(heat, float3(1.0), 0.35 * (1.0 - ahead));
            col = mix(col, strokeCol, stroke * mix(1.0, 0.48, ahead));
        }

        // Glowing skier marker and vertical hairline at current progress.
        float sx = mix(padX, 1.0 - padX, prog) * size.x;
        float sy = (1.0 - ski_elev(prog, in.run)) * size.y;
        float hair = smoothstep(1.2, 0.2, abs(frame.position.x - sx));
        col = mix(col, float3(1.0), hair * (0.24 + 0.26 * active));

        float dist = length(frame.position - float2(sx, sy));
        float haloR = mix(0.14, 0.09, active);
        col += accent * exp(-dist * haloR) * (0.65 + 0.35 * active);
        col = mix(col, accent, smoothstep(6.2 + active * 1.4, 4.8 + active * 1.2, dist));
        col = mix(col, float3(1.0), smoothstep(3.8 + active * 0.8, 2.6 + active * 0.6, dist));

        return float4(col, 0.92);
    }
    """

    /// A two-screen 3D ski tracking prototype: Screen 1 frames a sculpted 3D alpine mountain
    /// with all three recorded ski runs; dragging orbits the peak, and tapping a run morphs
    /// the mountain full-bleed into Screen 2 where you orbit 360°, scrub the elevation curve
    /// to move the 3D skier beacon along the trail, play a live 3D descent with drifting snow,
    /// switch runs and cycle camera viewpoints.
    public static func skiTrack() -> SkiTrack {
        typealias S = ExampleStyle
        typealias K = SkiTrack
        typealias M = SkiModels
        typealias Library = ComponentLibrary

        let w = S.device.width
        let white = ColorValue.white
        let cobalt = ColorValue(hex: "#2563EB")!
        let darkBg = ColorValue(hex: "#0A1426")!
        let runColors = M.runs.map { ColorValue(hex: $0.accentHex)! }
        func faint(_ alpha: Double) -> ColorValue { ColorValue(white: 1, alpha: alpha) }

        func page(_ name: String, fill: ColorValue, _ children: [Layer]) -> Layer {
            var layer = Layer.newPage(name: name)
            layer.properties[.fill] = .color(fill)
            layer.children = children
            return layer
        }

        // Distinct hint names per screen so Morph crossfades them cleanly.
        func screenHint(_ prefix: String, _ words: String, symbol: String, y: Double, dark: Bool = false) -> Layer {
            let ink = dark ? white : S.ink
            let pill = Layer(name: "\(prefix) Pill", kind: .view, properties: [
                .size: .size(Size2(width: 100, height: 36)), .widthMode: .text("Auto"),
                .fill: .color(dark ? faint(0.14) : ColorValue(white: 1, alpha: 0.92)),
                .cornerRadius: .number(18),
                .strokeColor: .color(dark ? faint(0.22) : S.hairline), .strokeWidth: .number(1),
                .shadowColor: .color(dark ? .clear : S.shadow), .shadowRadius: .number(12),
                .shadowOffset: .point(Point2(x: 0, y: 4)),
                .layout: .text("Stack"), .axis: .text("Horizontal"), .alignment: .text("Center"),
                .spacing: .number(8), .paddingHorizontal: .number(16), .paddingVertical: .number(0),
            ], children: [
                S.symbol("\(prefix) Glyph", symbol, side: 15, color: dark ? ink : cobalt),
                S.text("\(prefix) Words", words, size: 14, weight: 600, color: ink),
            ])
            return Layer(name: "\(prefix) Hint", kind: .view, properties: [
                .position: .point(Point2(x: 0, y: y)), .size: .size(Size2(width: w, height: 36)),
                .layout: .text("Stack"), .axis: .text("Horizontal"), .alignment: .text("Center"),
                .distribution: .text("Center"),
            ], children: [pill])
        }

        // Helper to build the 3D alpine scene with identical topology for Overview & Explorer.
        func makeMountainScene(mountainY: Double, mountainScale: Double, cameraDistance: Double, withSnow: Bool) -> SceneUse {
            let startPos = M.scenePoint(M.runs[0].samples[0].pos, mountainY: mountainY, mountainScale: mountainScale)
            var objects: [SceneObject] = [
                // The multi-material sculpted alpine massif (Snow, Granite, Pines, Lodge in USDA).
                SceneObject(id: K.mountain, name: "Mountain", shape: .model, model: M.mountainName, values: [
                    "y": .number(mountainY), "scale": .number(mountainScale),
                ]),
            ]
            for i in 0..<M.runs.count {
                let p = M.runPlacement(i, mountainY: mountainY, mountainScale: mountainScale)
                let active = i == 0
                objects.append(SceneObject(id: K.runIDs[i], name: M.runs[i].name, shape: .model, model: M.runNames[i], values: [
                    "x": .number(p.x), "y": .number(p.y), "z": .number(p.z), "scale": .number(p.scale),
                    "color": .color(runColors[i]), "roughness": .number(0.22),
                    "emission": .number(active ? 1.15 : 0.0), "opacity": .number(active ? 1.0 : 0.42),
                ]))
            }
            // Glowing 3D skier beacon & halo ring seated directly on the active run.
            objects.append(SceneObject(id: K.beacon, name: "Skier", shape: .sphere, values: [
                "x": .number(startPos.x), "y": .number(startPos.y + 0.042), "z": .number(startPos.z),
                "scale": .number(0.072), "color": .color(white), "roughness": .number(0.18),
                "emission": .number(3.4), "emissionColor": .color(runColors[0]),
            ]))
            objects.append(SceneObject(id: K.beaconRing, name: "Skier Halo", shape: .torus, values: [
                "x": .number(startPos.x), "y": .number(startPos.y + 0.016), "z": .number(startPos.z),
                "scale": .number(0.15), "scaleY": .number(0.05), "color": .color(runColors[0]),
                "roughness": .number(0.22), "opacity": .number(0.9), "emission": .number(1.8),
            ]))
            if withSnow {
                objects.append(SceneObject(id: K.snow, name: "Alpine Snow", shape: .particles, values: [
                    "y": .number(mountainY + 0.35), "particle": .text("Sphere"), "count": .number(0),
                    "spreadX": .number(2.6), "spreadY": .number(1.6), "spreadZ": .number(2.4),
                    "velocityX": .number(0.14), "velocityY": .number(-0.34), "velocityZ": .number(0.06),
                    "size": .number(0.022), "sizeRange": .number(0.55), "sway": .number(0.08),
                    "color": .color(white), "roughness": .number(0.9), "softness": .number(0.65),
                    "emission": .number(0.18), "seed": .number(11),
                ]))
            }
            return SceneUse(objects: objects, values: [
                "cameraYaw": .number(22), "cameraPitch": .number(30), "cameraDistance": .number(cameraDistance),
                "fieldOfView": .number(35), "environment": .text("Daylight"),
                "lightYaw": .number(-64), "lightPitch": .number(32), "lightIntensity": .number(2.35),
                "lightColor": .color(ColorValue(hex: "#FFF4E4")!), "exposure": .number(0.94), "bloom": .number(0.52),
            ])
        }

        // MARK: Screen 1 — Overview

        let runsPill = Layer(name: "Session Pill", kind: .view, properties: [
            .position: .point(Point2(x: w - S.margin - 94, y: S.top + 36)),
            .size: .size(Size2(width: 94, height: 34)), .cornerRadius: .number(17),
            .fill: .color(S.surface), .strokeColor: .color(S.hairline), .strokeWidth: .number(1),
            .shadowColor: .color(S.shadow), .shadowRadius: .number(10), .shadowOffset: .point(Point2(x: 0, y: 3)),
            .layout: .text("Stack"), .axis: .text("Horizontal"), .alignment: .text("Center"),
            .distribution: .text("Center"), .spacing: .number(6),
        ], children: [
            S.symbol("Ski Icon", "figure.skiing.downhill", side: 14, color: cobalt, weight: 600),
            S.text("Runs Count", "3 Runs", size: 14, weight: 600, color: S.ink),
        ])

        // Matched with Screen 2: alpine sky backdrop behind the 3D mountain.
        var overviewSky = Layer.new(.shader, name: "Mountain Sky")
        overviewSky.shader = ShaderUse(source: skiSkyShader, inputs: ["accent": .color(runColors[0]), "yaw": .number(22)])
        overviewSky.properties = [
            .position: .point(Point2(x: S.margin, y: 146)), .size: .size(Size2(width: S.column, height: 312)),
            .cornerRadius: .number(28), .clips: .bool(true),
            .shadowColor: .color(ColorValue(red: 0.05, green: 0.12, blue: 0.25, alpha: 0.24)),
            .shadowRadius: .number(22), .shadowOffset: .point(Point2(x: 0, y: 10)),
        ]

        // Matched with Screen 2: live interactive 3D mountain stage.
        var overviewStage = Layer.new(.scene, name: "Mountain")
        overviewStage.scene = makeMountainScene(
            mountainY: K.overviewMountainY, mountainScale: K.overviewMountainScale,
            cameraDistance: 3.35, withSnow: false
        )
        overviewStage.properties = [
            .position: .point(Point2(x: S.margin, y: 146)), .size: .size(Size2(width: S.column, height: 312)),
            .fill: .color(.clear), .cornerRadius: .number(28), .clips: .bool(true),
        ]

        // Matched with Screen 2: active run badge floating on top of the 3D mountain.
        let overviewBadgeDot = Layer(name: "Overview Badge Dot", kind: .ellipse, properties: [
            .size: .size(Size2(width: 9, height: 9)), .fill: .color(runColors[0]),
        ])
        let overviewBadgeText = S.text("Overview Badge Name", M.runs[0].name, size: 13, weight: 700, color: white)
        let overviewBadge = Layer(name: "Run Badge", kind: .view, properties: [
            .position: .point(Point2(x: 36, y: 162)), .size: .size(Size2(width: 156, height: 32)),
            .cornerRadius: .number(16), .fill: .color(ColorValue(red: 0.05, green: 0.10, blue: 0.19, alpha: 0.56)),
            .strokeColor: .color(faint(0.28)), .strokeWidth: .number(1),
            .layout: .text("Stack"), .axis: .text("Horizontal"), .alignment: .text("Center"),
            .distribution: .text("Center"), .spacing: .number(7),
        ], children: [overviewBadgeDot, overviewBadgeText])

        // High-contrast dark alpine glass pill at bottom-left of card so stats pop over snow.
        var heroVert = S.text("Hero Vert", "2,480 ft", at: Point2(x: 14, y: 8),
                              size: 20, weight: 700, color: white, width: 176, height: 24)
        heroVert.properties[.singleLine] = .bool(true)
        var heroSub = S.text("Hero Sub", "Black Diamond · 48 mph", at: Point2(x: 14, y: 31),
                             size: 11, weight: 600, color: faint(0.82), width: 176, height: 15)
        heroSub.properties[.singleLine] = .bool(true)
        let heroStatPill = Layer(name: "Hero Stat Pill", kind: .view, properties: [
            .position: .point(Point2(x: 34, y: 392)), .size: .size(Size2(width: 200, height: 52)),
            .cornerRadius: .number(18), .fill: .color(ColorValue(red: 0.04, green: 0.08, blue: 0.16, alpha: 0.72)),
            .strokeColor: .color(faint(0.24)), .strokeWidth: .number(1),
        ], children: [heroVert, heroSub])

        let replayChip = Layer(name: "Replay Chip", kind: .view, properties: [
            .position: .point(Point2(x: S.margin + S.column - 118, y: 400)),
            .size: .size(Size2(width: 104, height: 40)), .cornerRadius: .number(20),
            .fill: .color(ColorValue(white: 1, alpha: 0.95)),
            .shadowColor: .color(ColorValue(white: 0, alpha: 0.22)), .shadowRadius: .number(10),
            .shadowOffset: .point(Point2(x: 0, y: 3)),
            .layout: .text("Stack"), .axis: .text("Horizontal"), .alignment: .text("Center"),
            .distribution: .text("Center"), .spacing: .number(5),
        ], children: [
            S.text("Replay Chip Label", "3D Replay", size: 13, weight: 700, color: S.ink),
            S.symbol("Replay Chip Arrow", "chevron.right", side: 11, color: cobalt, weight: 700),
        ])

        // Day totals strip (3 crisp stat tiles).
        func statTile(_ name: String, icon: String, tint: ColorValue, value: String, label: String, x: Double) -> Layer {
            Layer(name: name, kind: .view, properties: [
                .position: .point(Point2(x: x, y: 472)), .size: .size(Size2(width: 114, height: 78)),
                .fill: .color(S.surface), .cornerRadius: .number(20),
                .shadowColor: .color(S.shadow), .shadowRadius: .number(10), .shadowOffset: .point(Point2(x: 0, y: 4)),
            ], children: [
                S.symbol("\(name) Icon", icon, at: Point2(x: 14, y: 12), side: 16, color: tint, weight: 600),
                S.text("\(name) Value", value, at: Point2(x: 14, y: 34), size: 18, weight: 700, color: S.ink),
                S.text("\(name) Label", label, at: Point2(x: 14, y: 56), size: 11, weight: 500, color: S.secondary),
            ])
        }
        let vertTile = statTile("Vertical Stat", icon: "arrow.down.right", tint: runColors[0], value: "5,440 ft", label: "Total Vert", x: S.margin)
        let speedTile = statTile("Speed Stat", icon: "speedometer", tint: runColors[1], value: "48 mph", label: "Top Speed", x: S.margin + 124)
        let distTile = statTile("Distance Stat", icon: "point.topleft.down.to.point.bottomright.curvepath.fill", tint: runColors[2], value: "7.4 mi", label: "Distance", x: S.margin + 248)

        // Today's Runs Card: 3 interactive run rows.
        let runsCardY = 564.0
        let runsCardBg = Layer(name: "Runs Card", kind: .view, properties: [
            .position: .point(Point2(x: S.margin, y: runsCardY)), .size: .size(Size2(width: S.column, height: 222)),
            .fill: .color(S.surface), .cornerRadius: .number(24),
            .shadowColor: .color(S.shadow), .shadowRadius: .number(12), .shadowOffset: .point(Point2(x: 0, y: 4)),
        ], children: [
            S.text("Runs Heading", "TODAY'S RUNS", at: Point2(x: 18, y: 15), size: 11, weight: 700, color: S.secondary),
            S.text("Runs Prompt", "Tap to replay in 3D", at: Point2(x: S.column - 146, y: 14), size: 12, weight: 500,
                   color: S.secondary, width: 128, align: "Right"),
        ])

        let runRows: [Layer] = M.runs.enumerated().map { i, run in
            let rowY = runsCardY + 38 + Double(i) * 58
            let accent = runColors[i]
            let badge = Layer(name: "\(run.shortName) Badge", kind: .view, properties: [
                .position: .point(Point2(x: 14, y: 12)), .size: .size(Size2(width: 30, height: 30)),
                .cornerRadius: .number(10), .fill: .color(accent.withAlpha(0.14)),
                .layout: .text("Stack"), .axis: .text("Horizontal"), .alignment: .text("Center"),
                .distribution: .text("Center"),
            ], children: [
                S.text("\(run.shortName) Glyph", run.difficultyGlyph, size: 13, weight: 700, color: accent),
            ])
            let vertStr = NumberFormatter.localizedString(from: NSNumber(value: run.verticalFt), number: .decimal)
            return Layer(name: "\(run.shortName) Row", kind: .view, properties: [
                .position: .point(Point2(x: S.margin + 8, y: rowY)), .size: .size(Size2(width: S.column - 16, height: 54)),
                .cornerRadius: .number(16), .fill: .color(i == 0 ? accent.withAlpha(0.08) : .clear),
                .strokeColor: .color(i == 0 ? accent.withAlpha(0.32) : .clear), .strokeWidth: .number(1),
            ], children: [
                badge,
                S.text("\(run.shortName) Title", run.name, at: Point2(x: 54, y: 8), size: 15, weight: 600, color: S.ink),
                S.text("\(run.shortName) Meta", "\(vertStr) ft vert · \(String(format: "%.1f", run.distanceMi)) mi",
                       at: Point2(x: 54, y: 28), size: 12, color: S.secondary),
                S.text("\(run.shortName) Top", "\(run.topSpeedMph) mph", at: Point2(x: S.column - 108, y: 18),
                       size: 14, weight: 700, color: accent, width: 64, align: "Right"),
                S.symbol("\(run.shortName) Chevron", "chevron.right", at: Point2(x: S.column - 36, y: 21),
                         side: 12, color: S.tertiary, weight: 700),
            ])
        }

        let overview = page("Overview", fill: S.paper, S.header("Zermatt · Today", "Alpine Track") + [
            runsPill, overviewSky, overviewStage, overviewBadge, heroStatPill, replayChip,
            vertTile, speedTile, distTile, runsCardBg,
        ] + runRows + [
            screenHint("Overview", "Drag mountain to orbit · Tap a run", symbol: "hand.draw.fill", y: 800),
        ])

        // MARK: Screen 2 — Explorer (Full-Bleed 3D Replay & Telemetry)

        var explorerSky = Layer.new(.shader, name: "Mountain Sky")
        explorerSky.shader = ShaderUse(source: skiSkyShader, inputs: ["accent": .color(runColors[0]), "yaw": .number(22)])
        explorerSky.properties = [
            .position: .point(.zero), .size: .size(S.device), .cornerRadius: .number(0), .clips: .bool(true),
        ]

        var explorerStage = Layer.new(.scene, name: "Mountain")
        explorerStage.scene = makeMountainScene(
            mountainY: K.explorerMountainY, mountainScale: K.explorerMountainScale,
            cameraDistance: 4.15, withSnow: true
        )
        explorerStage.properties = [
            .position: .point(.zero), .size: .size(S.device),
            .fill: .color(.clear), .cornerRadius: .number(0), .clips: .bool(true),
        ]

        // Top floating Liquid Glass bar.
        let back = Library.glass("Back", [
            .position: .point(Point2(x: S.margin, y: 66)), .size: .size(Size2(width: 44, height: 44)),
            .layout: .text("Stack"), .axis: .text("Horizontal"), .alignment: .text("Center"), .distribution: .text("Center"),
        ], radius: 22, inputs: ["tint": .color(ColorValue(red: 0.06, green: 0.12, blue: 0.24, alpha: 0.42))], [
            S.symbol("Back Icon", "chevron.left", side: 16, color: white, weight: 700),
        ])

        // Matched with Screen 1: flies up into the top header center during Morph.
        let explorerBadgeDot = Layer(name: "Explorer Badge Dot", kind: .ellipse, properties: [
            .size: .size(Size2(width: 9, height: 9)), .fill: .color(runColors[0]),
        ])
        let explorerBadgeText = S.text("Explorer Badge Name", M.runs[0].name, size: 13, weight: 700, color: white)
        let explorerBadge = Layer(name: "Run Badge", kind: .view, properties: [
            .position: .point(Point2(x: (w - 156) / 2, y: 72)), .size: .size(Size2(width: 156, height: 32)),
            .cornerRadius: .number(16), .fill: .color(ColorValue(red: 0.05, green: 0.10, blue: 0.19, alpha: 0.56)),
            .strokeColor: .color(faint(0.28)), .strokeWidth: .number(1),
            .layout: .text("Stack"), .axis: .text("Horizontal"), .alignment: .text("Center"),
            .distribution: .text("Center"), .spacing: .number(7),
        ], children: [explorerBadgeDot, explorerBadgeText])

        let cameraLabel = S.text("Camera Label", "Orbit", size: 13, weight: 600, color: white)
        let cameraButton = Library.glass("Camera Button", [
            .position: .point(Point2(x: w - S.margin - 82, y: 68)), .size: .size(Size2(width: 82, height: 40)),
            .layout: .text("Stack"), .axis: .text("Horizontal"), .alignment: .text("Center"),
            .distribution: .text("Center"), .spacing: .number(5),
        ], radius: 20, inputs: ["tint": .color(ColorValue(red: 0.06, green: 0.12, blue: 0.24, alpha: 0.42))], [
            S.symbol("Camera Icon", "cube.fill", side: 14, color: white, weight: 600),
            cameraLabel,
        ])

        // Bottom floating Liquid Glass Telemetry Deck.
        let deckX = 16.0, deckY = 554.0, deckW = w - 32, deckH = 234.0
        let telemetryDeck = Library.glass("Telemetry Deck", [
            .position: .point(Point2(x: deckX, y: deckY)), .size: .size(Size2(width: deckW, height: deckH)),
            .shadowColor: .color(ColorValue(white: 0, alpha: 0.28)), .shadowRadius: .number(24),
            .shadowOffset: .point(Point2(x: 0, y: 10)),
        ], radius: 30, inputs: ["tint": .color(ColorValue(red: 0.05, green: 0.10, blue: 0.20, alpha: 0.56))], [
            S.text("Elev Caption", "ELEVATION", at: Point2(x: 148, y: 20), size: 10, weight: 700, color: faint(0.55), width: 78, align: "Center"),
            S.text("Grade Caption", "PITCH", at: Point2(x: 230, y: 20), size: 10, weight: 700, color: faint(0.55), width: 58, align: "Center"),
            S.text("Time Caption", "TIME", at: Point2(x: 292, y: 20), size: 10, weight: 700, color: faint(0.55), width: 62, align: "Center"),
        ])

        var liveSpeed = S.text("Live Speed", "12 mph", at: Point2(x: deckX + 18, y: deckY + 14),
                               size: 30, weight: 700, color: white, width: 126, height: 36)
        liveSpeed.properties[.singleLine] = .bool(true)
        var liveStatus = S.text("Live Status", "SUMMIT START", at: Point2(x: deckX + 18, y: deckY + 50),
                                size: 10, weight: 700, color: runColors[0], width: 130, height: 14)
        liveStatus.properties[.singleLine] = .bool(true)
        var liveElevation = S.text("Live Elevation", "11,420 ft", at: Point2(x: deckX + 148, y: deckY + 36),
                                   size: 16, weight: 700, color: white, width: 78, height: 22, align: "Center")
        liveElevation.properties[.singleLine] = .bool(true)
        var liveGrade = S.text("Live Grade", "29°", at: Point2(x: deckX + 230, y: deckY + 36),
                               size: 16, weight: 700, color: white, width: 58, height: 22, align: "Center")
        liveGrade.properties[.singleLine] = .bool(true)
        var liveTime = S.text("Live Time", "0:00", at: Point2(x: deckX + 292, y: deckY + 36),
                              size: 16, weight: 700, color: white, width: 62, height: 22, align: "Center")
        liveTime.properties[.singleLine] = .bool(true)

        // Custom Metal Elevation & Speed Profile Scrubber.
        let profileX = deckX + 16, profileY = deckY + 74, profileW = deckW - 32, profileH = 74.0
        var profileView = Layer.new(.shader, name: "Elevation Profile")
        profileView.shader = ShaderUse(source: skiProfileShader, inputs: [
            "run": .number(0), "progress": .number(0), "active": .number(0), "accent": .color(runColors[0]),
        ])
        profileView.properties = [
            .position: .point(Point2(x: profileX, y: profileY)), .size: .size(Size2(width: profileW, height: profileH)),
            .cornerRadius: .number(16), .clips: .bool(true),
            .strokeColor: .color(faint(0.14)), .strokeWidth: .number(1),
        ]
        // Generous invisible touch strip over the profile for effortless thumb scrubbing.
        let scrubArea = Layer(name: "Scrub Area", kind: .view, properties: [
            .position: .point(Point2(x: profileX - 8, y: profileY - 6)),
            .size: .size(Size2(width: profileW + 16, height: profileH + 12)),
        ])

        // Bottom row of deck: Play/Pause Replay button + 3-Run Switcher with sliding pill.
        let controlY = deckY + 164
        let playSymbol = S.symbol("Play Icon", "play.fill", side: 14, color: white, weight: 700)
        let playLabel = S.text("Play Label", "Play", size: 14, weight: 700, color: white)
        let playButton = Layer(name: "Play Button", kind: .view, properties: [
            .position: .point(Point2(x: deckX + 16, y: controlY)), .size: .size(Size2(width: 92, height: 46)),
            .cornerRadius: .number(23), .fill: .color(runColors[0]),
            .shadowColor: .color(ColorValue(white: 0, alpha: 0.22)), .shadowRadius: .number(10),
            .shadowOffset: .point(Point2(x: 0, y: 4)),
            .layout: .text("Stack"), .axis: .text("Horizontal"), .alignment: .text("Center"),
            .distribution: .text("Center"), .spacing: .number(6),
        ], children: [playSymbol, playLabel])

        let switcherX = deckX + 118, switcherW = deckW - 134 // 236 pt
        let tabW = (switcherW - 8) / 3.0 // 76 pt
        let switcherTrack = Layer(name: "Run Switcher", kind: .view, properties: [
            .position: .point(Point2(x: switcherX, y: controlY)), .size: .size(Size2(width: switcherW, height: 46)),
            .cornerRadius: .number(23), .fill: .color(faint(0.12)),
            .strokeColor: .color(faint(0.18)), .strokeWidth: .number(1),
        ])
        let runPill = Layer(name: "Run Pill", kind: .view, properties: [
            .position: .point(Point2(x: switcherX + 4, y: controlY + 4)),
            .size: .size(Size2(width: tabW, height: 38)),
            .cornerRadius: .number(19), .fill: .color(ColorValue(white: 1, alpha: 0.94)),
            .shadowColor: .color(ColorValue(white: 0, alpha: 0.16)), .shadowRadius: .number(6),
            .shadowOffset: .point(Point2(x: 0, y: 2)),
        ])
        let tabLabels: [Layer] = M.runs.enumerated().map { i, run in
            S.text("\(run.shortName) Tab Label", run.shortName,
                   at: Point2(x: switcherX + 4 + Double(i) * tabW, y: controlY + 14),
                   size: 13, weight: 600, color: i == 0 ? S.ink : faint(0.88), width: tabW, align: "Center")
        }
        let runTabs: [Layer] = M.runs.enumerated().map { i, run in
            Layer(name: "\(run.shortName) Tab", kind: .view, properties: [
                .position: .point(Point2(x: switcherX + 4 + Double(i) * tabW, y: controlY)),
                .size: .size(Size2(width: tabW, height: 46)),
            ])
        }

        let explorer = page("Explorer", fill: darkBg, [
            explorerSky, explorerStage, back, explorerBadge, cameraButton,
            telemetryDeck, liveSpeed, liveStatus, liveElevation, liveGrade, liveTime,
            profileView, scrubArea, playButton, switcherTrack, runPill,
        ] + tabLabels + runTabs + [
            screenHint("Explorer", "Drag mountain · Scrub or play run", symbol: "hand.draw.fill", y: 800, dark: true),
        ])

        let device = Layer(name: "Device", kind: .screen, properties: [.fill: .color(.black)], children: [overview, explorer])

        // MARK: Graph

        var b = Builder(screen: device)
        func scenePort(_ input: String) -> String { SceneUse.portID(input) }
        func objPort(_ object: String, _ input: String) -> String { SceneUse.portID(object: object, input) }

        // 1. Overview card orbit (disjoint Y band 2760..3120 so Overview comments stay in Overview).
        let cardPan = b.attach(PatchKind.pan, to: overviewStage.id, at: Point2(x: 48, y: 2760))
        let cardSplit = b.add("splitPoint", at: Point2(x: 336, y: 2760), name: "Card Drag")
        let cardYawMap = b.add("transition", at: Point2(x: 624, y: 2760), name: "Card Yaw", type: .number,
                               inputs: ["start": .number(22), "end": .number(22.45)])
        let cardYawSpring = b.add("spring", at: Point2(x: 912, y: 2760), name: "Card Orbit",
                                  inputs: ["target": .number(22), "response": .number(0.65), "damping": .number(0.62)])
        let cardPitchMap = b.add("transition", at: Point2(x: 624, y: 3072), name: "Card Pitch", type: .number,
                                 inputs: ["start": .number(30), "end": .number(30.22)])
        let cardPitchClamp = b.add("clamp", at: Point2(x: 912, y: 3072), name: "Pitch Limit",
                                   inputs: ["min": .number(12), "max": .number(60)])
        let cardPitchSpring = b.add("spring", at: Point2(x: 1200, y: 3072), name: "Card Tilt",
                                    inputs: ["target": .number(30), "response": .number(0.65), "damping": .number(0.66)])

        b.connect(cardPan, "translation", to: cardSplit, "point")
        b.connect(cardSplit, "x", to: cardYawMap, "progress")
        b.connect(cardYawMap, "value", to: cardYawSpring, "held")
        b.connect(cardPan, "panning", to: cardYawSpring, "hold")
        b.connect(cardSplit, "y", to: cardPitchMap, "progress")
        b.connect(cardPitchMap, "value", to: cardPitchClamp, "value")
        b.connect(cardPitchClamp, "result", to: cardPitchSpring, "held")
        b.connect(cardPan, "panning", to: cardPitchSpring, "hold")

        let overviewStageView = b.view(overviewStage.id, at: Point2(x: 1488, y: 2760))
        let overviewSkyView = b.view(overviewSky.id, at: Point2(x: 1488, y: 3072))
        b.connect(cardYawSpring, "value", to: overviewStageView, scenePort("cameraYaw"))
        b.connect(cardPitchSpring, "value", to: overviewStageView, scenePort("cameraPitch"))
        b.connect(cardYawSpring, "value", to: overviewSkyView, ShaderUse.portID("yaw"))
        b.note("Orbit · Drag the card to circle the peak", around: [cardPan, cardSplit, cardYawMap, cardYawSpring, cardPitchMap, cardPitchClamp, cardPitchSpring])

        // 2. Overview taps (attached inside Overview, Y band 3456..4128).
        let tapRun0 = b.attach(PatchKind.tap, to: runRows[0].id, at: Point2(x: 48, y: 3456))
        let tapRun1 = b.attach(PatchKind.tap, to: runRows[1].id, at: Point2(x: 48, y: 3624))
        let tapRun2 = b.attach(PatchKind.tap, to: runRows[2].id, at: Point2(x: 48, y: 3792))
        let tapCard = b.attach(PatchKind.tap, to: overviewStage.id, at: Point2(x: 48, y: 3960))
        let tapChip = b.attach(PatchKind.tap, to: replayChip.id, at: Point2(x: 48, y: 4128))

        // Top level (Device): Row 1 (Y 96..360) — Morph navigation into Explorer.
        let pickA = b.add("eitherPulse", at: Point2(x: 48, y: 96), name: "Glacier or Timber")
        let pickB = b.add("eitherPulse", at: Point2(x: 48, y: 264), name: "Valley or Card")
        let pickC = b.add("eitherPulse", at: Point2(x: 336, y: 96), name: "Run or Card")
        let openAny = b.add("eitherPulse", at: Point2(x: 336, y: 264), name: "Open Explorer")
        let open = b.attach(PatchKind.navigate, to: explorer.id, at: Point2(x: 624, y: 180), inputs: [
            "style": .text(Navigation.Style.morph.rawValue), "response": .number(0.48),
        ])
        b.connect(tapRun0, "tapped", to: pickA, "a")
        b.connect(tapRun1, "tapped", to: pickA, "b")
        b.connect(tapRun2, "tapped", to: pickB, "a")
        b.connect(tapCard, "tapped", to: pickB, "b")
        b.connect(pickA, "pulse", to: pickC, "a")
        b.connect(pickB, "pulse", to: pickC, "b")
        b.connect(pickC, "pulse", to: openAny, "a")
        b.connect(tapChip, "tapped", to: openAny, "b")
        b.connect(openAny, "pulse", to: open, "go")
        b.view(overview.id, at: Point2(x: 912, y: 96))
        b.view(explorer.id, at: Point2(x: 912, y: 240))
        b.note("Morph · Mountain card grows into Explorer", around: [pickA, pickB, pickC, openAny, open])

        // 3. Inside Explorer (disjoint Y band 1320..2550): Back, Scrub Focus, and controls.
        let tapBack = b.attach(PatchKind.tap, to: back.id, at: Point2(x: 48, y: 1320))
        let goBack = b.add(PatchKind.navigateBack, at: Point2(x: 336, y: 1320), name: "Back to Overview", inputs: [
            "response": .number(0.46),
        ])
        b.connect(tapBack, "tapped", to: goBack, "go")
        b.note("Return · Morph back to Overview", around: [tapBack, goBack])

        // 4. Interactive inputs: top-level Row 2 (Y 492) maps 3D orbit & profile scrub; Explorer handles local focus.
        let explorerPan = b.attach(PatchKind.pan, to: explorerStage.id, at: Point2(x: 48, y: 1896))
        let explorerDrag = b.add("splitPoint", at: Point2(x: 48, y: 492), name: "Orbit Drag")
        b.connect(explorerPan, "translation", to: explorerDrag, "point")

        let scrubTouch = b.interaction(on: scrubArea.id, at: Point2(x: 48, y: 1584))
        let scrubXY = b.add("splitPoint", at: Point2(x: 336, y: 492), name: "Scrub Point")
        let scrubRatio = b.add("progress", at: Point2(x: 624, y: 492), name: "Along Profile", inputs: [
            "start": .number(profileX + 12), "end": .number(profileX + profileW - 12),
        ])
        let scrubClamp = b.add("clamp", at: Point2(x: 912, y: 492), name: "Scrub 0–1")
        let scrubActive = b.add("spring", at: Point2(x: 336, y: 1584), name: "Scrub Focus", inputs: [
            "response": .number(0.22), "damping": .number(0.84),
        ])
        let speedLift = b.add("transition", at: Point2(x: 624, y: 1584), name: "Speed Lift", type: .number, inputs: [
            "start": .number(1.0), "end": .number(1.07),
        ])
        b.connect(scrubTouch, "position", to: scrubXY, "point")
        b.connect(scrubXY, "x", to: scrubRatio, "value")
        b.connect(scrubRatio, "progress", to: scrubClamp, "value")
        b.connect(scrubTouch, "down", to: scrubActive, "target")
        b.connect(scrubActive, "value", to: speedLift, "progress")
        b.note("Orbit & Scrub · Map drag and curve to 3D", around: [explorerDrag, scrubXY, scrubRatio, scrubClamp])
        b.note("Scrub Focus · Lifts speed readout while dragging", around: [scrubTouch, scrubActive, speedLift])

        let tapPlay = b.attach(PatchKind.tap, to: playButton.id, at: Point2(x: 48, y: 2064))
        let tapCamera = b.attach(PatchKind.tap, to: cameraButton.id, at: Point2(x: 48, y: 2232))
        let tapTab0 = b.attach(PatchKind.tap, to: runTabs[0].id, at: Point2(x: 48, y: 2400))
        let tapTab1 = b.attach(PatchKind.tap, to: runTabs[1].id, at: Point2(x: 336, y: 2400))
        let tapTab2 = b.attach(PatchKind.tap, to: runTabs[2].id, at: Point2(x: 624, y: 2400))

        // 5. Shared 3D Ski Engine (top level): drives both scenes, skier beacon, camera, trails and telemetry.
        // Serialize the exact 3D spline samples from SkiModels so the JS skier rides the exact OBJ ribbon.
        func encodeSamples(_ run: M.RunSpec, mountainY: Double, mountainScale: Double) -> String {
            func f(_ v: Double) -> String { String(format: "%.4f", v) }
            return "[" + run.samples.map { s in
                let p = M.scenePoint(s.pos, mountainY: mountainY, mountainScale: mountainScale)
                return "[\(f(p.x)),\(f(p.y)),\(f(p.z)),\(f(s.speed)),\(f(s.gradeDeg)),\(s.elevFt)]"
            }.joined(separator: ",") + "]"
        }
        let overviewRunsJS = M.runs.map { encodeSamples($0, mountainY: K.overviewMountainY, mountainScale: K.overviewMountainScale) }.joined(separator: ",\n          ")
        let explorerRunsJS = M.runs.map { encodeSamples($0, mountainY: K.explorerMountainY, mountainScale: K.explorerMountainScale) }.joined(separator: ",\n          ")
        let runsMetaJS = M.runs.map { run in
            let vertStr = NumberFormatter.localizedString(from: NSNumber(value: run.verticalFt), number: .decimal)
            return "{\"name\":\"\(run.name)\",\"diff\":\"\(run.difficulty)\",\"accent\":\"\(run.accentHex)\",\"vert\":\"\(vertStr) ft\",\"top\":\(run.topSpeedMph),\"dur\":\(run.durationSec)}"
        }.joined(separator: ",\n          ")

        let clock = b.add("time", at: Point2(x: 48, y: 780), name: "Clock")
        let engine = b.document.graph.add(PatchNode(
            kind: PatchKind.javascript, position: PatchGrid.snap(Point2(x: 336, y: 780)), name: "Ski Engine",
            script: """
            // Runs the 3D ski tracker: active run selection, trail glow, 3D skier beacon
            // riding the exact mountain spline, interactive scrubbing, timed 3D replay with
            // alpine snow flurries, orbit drag and camera viewpoints. Sleeps at 0% CPU when still.
            inputs = {
              clock: 0,
              pick0: pulse(), pick1: pulse(), pick2: pulse(),
              tab0: pulse(), tab1: pulse(), tab2: pulse(),
              playTap: pulse(), cameraTap: pulse(), backTap: pulse(),
              dragX: 0, dragY: 0, panning: false,
              scrubX: 0, scrubbing: false
            };
            outputs = {
              moving: false,
              runMix: 0, progress: 0, pillX: \(switcherX + 4),
              runName: "Glacier Bowl", heroVert: "2,480 ft", heroSub: "Black Diamond · 48 mph",
              accent: color("#FF451A"),
              liveSpeed: "12 mph", liveStatus: "SUMMIT START", liveElev: "11,420 ft", liveGrade: "29°", liveTime: "0:00",
              playSymbol: "play.fill", playLabel: "Play", cameraLabel: "Orbit",
              camYaw: 22, camPitch: 30, camDist: 3.95,
              em0: 1.15, em1: 0, em2: 0, op0: 1, op1: 0.42, op2: 0.42,
              skierX: 0, skierY: 0, skierZ: 0, haloY: 0, haloScale: 0.15,
              ovSkierX: 0, ovSkierY: 0, ovSkierZ: 0, ovHaloY: 0,
              snowCount: 0, snowTime: 0,
              tab0Color: color("#18181D"), tab1Color: color("#FFFFFFE0"), tab2Color: color("#FFFFFFE0"),
              row0Fill: color("#FF451A14"), row1Fill: color("#00000000"), row2Fill: color("#00000000"),
              row0Stroke: color("#FF451A52"), row1Stroke: color("#00000000"), row2Stroke: color("#00000000")
            };

            const meta = [
              \(runsMetaJS)
            ];
            const explorerTrails = [
              \(explorerRunsJS)
            ];
            const overviewTrails = [
              \(overviewRunsJS)
            ];
            // Ideal hero yaw per run so the active slope faces the viewer dramatically.
            const runYaws = [18, 44, -28];
            const camPresets = [
              { label: "Orbit", pitch: 30, dist: 3.95, yawBias: 0 },
              { label: "Close", pitch: 22, dist: 3.05, yawBias: 14 },
              { label: "Top",   pitch: 58, dist: 4.25, yawBias: -6 }
            ];

            function fmtTime(sec) {
              const s = Math.max(0, Math.round(sec));
              const m = Math.floor(s / 60);
              const r = s % 60;
              return m + ":" + (r < 10 ? "0" : "") + r;
            }
            function fmtInt(n) {
              return Math.round(n).toString().replace(/\\B(?=(\\d{3})+(?!\\d))/g, ",");
            }
            function rgb(h) { return [1, 3, 5].map(i => parseInt(h.substr(i, 2), 16)); }
            function hex(c) { return "#" + c.map(v => Math.round(Math.max(0, Math.min(255, v))).toString(16).padStart(2, "0")).join(""); }

            function sampleTrail(trail, t) {
              const clamped = Math.max(0, Math.min(1, t));
              const n = trail.length - 1;
              const pos = clamped * n;
              const i = Math.min(Math.floor(pos), n - 1);
              const u = pos - i;
              const a = trail[i], b = trail[i + 1];
              return [
                a[0] + (b[0] - a[0]) * u,
                a[1] + (b[1] - a[1]) * u,
                a[2] + (b[2] - a[2]) * u,
                a[3] + (b[3] - a[3]) * u,
                a[4] + (b[4] - a[4]) * u,
                a[5] + (b[5] - a[5]) * u
              ];
            }

            let chosen = 0;
            let camMode = 0;
            let playing = false;
            let progress = 0;
            let runMix = 0;
            let pill = 0;
            let yaw = runYaws[0];
            let pitch = camPresets[0].pitch;
            let dist = camPresets[0].dist;
            let userYaw = 0;
            let userPitch = 0;
            let wasPanning = false;
            let dragStartYaw = 0;
            let dragStartPitch = 0;
            let em = [1.15, 0, 0];
            let op = [1, 0.42, 0.42];
            let snow = 0;
            let accentRGB = rgb(meta[0].accent);
            let lastClock = null;

            function selectRun(i, resetProgress) {
              chosen = i;
              userYaw = 0;
              userPitch = 0;
              if (resetProgress) { progress = 0; playing = false; }
            }

            function evaluate(inputs, outputs) {
              if (inputs.pick0) selectRun(0, true);
              if (inputs.pick1) selectRun(1, true);
              if (inputs.pick2) selectRun(2, true);
              if (inputs.tab0) selectRun(0, true);
              if (inputs.tab1) selectRun(1, true);
              if (inputs.tab2) selectRun(2, true);

              if (inputs.backTap) { playing = false; }

              if (inputs.cameraTap) {
                camMode = (camMode + 1) % camPresets.length;
                userYaw = 0;
                userPitch = 0;
              }

              if (inputs.playTap) {
                if (!playing && progress >= 0.985) progress = 0;
                playing = !playing;
              }

              if (inputs.scrubbing) {
                playing = false;
              }

              // Orbit drag on the full-bleed Explorer mountain.
              if (inputs.panning) {
                if (!wasPanning) { dragStartYaw = userYaw; dragStartPitch = userPitch; }
                userYaw = Math.max(-165, Math.min(165, dragStartYaw - inputs.dragX * 0.48));
                userPitch = Math.max(-18, Math.min(34, dragStartPitch + inputs.dragY * 0.28));
              }
              wasPanning = inputs.panning;

              const dt = lastClock === null ? 0 : Math.max(0, Math.min(0.1, inputs.clock - lastClock));
              lastClock = inputs.clock;
              let still = true;

              // Advance playback along the run with terrain-coupled pacing (faster on steep pitches).
              if (playing) {
                const cur = sampleTrail(explorerTrails[chosen], progress);
                const pace = 0.095 + (cur[3] / 52) * 0.115;
                progress = Math.min(1, progress + dt * pace);
                if (progress >= 1) { playing = false; }
                else { still = false; }
              } else if (inputs.scrubbing) {
                const k = 1 - Math.exp(-24 * dt);
                progress += (inputs.scrubX - progress) * (dt > 0 ? k : 1);
                if (Math.abs(inputs.scrubX - progress) > 0.0005) still = false; else progress = inputs.scrubX;
              }

              const easeFast = 1 - Math.exp(-10 * dt);
              const easeMed = 1 - Math.exp(-6.5 * dt);
              function approach(val, target, k, eps) {
                const next = val + (target - val) * k;
                if (Math.abs(target - next) > eps) { still = false; return next; }
                return target;
              }

              runMix = approach(runMix, chosen, easeMed, 0.001);
              pill = approach(pill, chosen, 1 - Math.exp(-14 * dt), 0.001);

              const preset = camPresets[camMode];
              // Gentle camera sweep along the descent while replaying or scrubbing.
              const followSweep = (progress - 0.3) * (chosen === 2 ? 14 : -16);
              const targetYaw = runYaws[chosen] + preset.yawBias + userYaw + (inputs.panning ? 0 : followSweep * 0.5);
              const targetPitch = Math.max(12, Math.min(64, preset.pitch + userPitch));
              const targetDist = preset.dist;
              const camK = inputs.panning ? (1 - Math.exp(-22 * dt)) : easeMed;
              yaw = approach(yaw, targetYaw, camK, 0.03);
              pitch = approach(pitch, targetPitch, camK, 0.03);
              dist = approach(dist, targetDist, easeMed, 0.003);

              for (let i = 0; i < 3; i++) {
                em[i] = approach(em[i], i === chosen ? 1.15 : 0.0, easeFast, 0.005);
                op[i] = approach(op[i], i === chosen ? 1.0 : 0.42, easeFast, 0.005);
              }
              snow = approach(snow, playing ? 1 : 0, easeMed, 0.005);
              if (snow > 0.01) still = false;

              const targetRGB = rgb(meta[chosen].accent);
              for (let c = 0; c < 3; c++) {
                accentRGB[c] = approach(accentRGB[c], targetRGB[c], easeFast, 0.5);
              }

              const m = meta[chosen];
              const s = sampleTrail(explorerTrails[chosen], progress);
              const ov = sampleTrail(overviewTrails[chosen], progress);
              const haloPulse = playing ? (0.15 + 0.028 * Math.sin(inputs.clock * 7.5)) : (inputs.scrubbing ? 0.185 : 0.15);

              outputs.moving = !still;
              outputs.runMix = runMix;
              outputs.progress = progress;
              outputs.pillX = \(switcherX + 4) + pill * \(tabW);
              outputs.runName = m.name;
              outputs.heroVert = m.vert;
              outputs.heroSub = m.diff + " · " + m.top + " mph";
              outputs.accent = color(hex(accentRGB));

              outputs.liveSpeed = Math.round(s[3]) + " mph";
              outputs.liveStatus = inputs.scrubbing ? "SCRUBBING RUN" : (playing ? "LIVE 3D REPLAY" : (progress < 0.02 ? "SUMMIT START" : (progress > 0.98 ? "BASE LODGE" : "PAUSED ON SLOPE")));
              outputs.liveElev = fmtInt(s[5]) + " ft";
              outputs.liveGrade = Math.round(s[4]) + "°";
              outputs.liveTime = fmtTime(progress * m.dur);

              outputs.playSymbol = playing ? "pause.fill" : "play.fill";
              outputs.playLabel = playing ? "Pause" : (progress > 0.98 ? "Replay" : "Play");
              outputs.cameraLabel = preset.label;

              outputs.camYaw = yaw;
              outputs.camPitch = pitch;
              outputs.camDist = dist;

              outputs.em0 = em[0]; outputs.em1 = em[1]; outputs.em2 = em[2];
              outputs.op0 = op[0]; outputs.op1 = op[1]; outputs.op2 = op[2];

              outputs.skierX = s[0]; outputs.skierY = s[1] + 0.042; outputs.skierZ = s[2];
              outputs.haloY = s[1] + 0.016; outputs.haloScale = haloPulse;

              outputs.ovSkierX = ov[0]; outputs.ovSkierY = ov[1] + 0.042; outputs.ovSkierZ = ov[2];
              outputs.ovHaloY = ov[1] + 0.016;

              outputs.snowCount = snow > 0.02 ? Math.round(420 * snow) : 0;
              outputs.snowTime = inputs.clock;

              const activeInk = color("#18181D"), idleInk = color("#FFFFFFE0");
              outputs.tab0Color = chosen === 0 ? activeInk : idleInk;
              outputs.tab1Color = chosen === 1 ? activeInk : idleInk;
              outputs.tab2Color = chosen === 2 ? activeInk : idleInk;

              const clear = color("#00000000");
              outputs.row0Fill = chosen === 0 ? color("#FF451A14") : clear;
              outputs.row1Fill = chosen === 1 ? color("#0A84FF14") : clear;
              outputs.row2Fill = chosen === 2 ? color("#10B98114") : clear;
              outputs.row0Stroke = chosen === 0 ? color("#FF451A52") : clear;
              outputs.row1Stroke = chosen === 1 ? color("#0A84FF52") : clear;
              outputs.row2Stroke = chosen === 2 ? color("#10B98152") : clear;
            }
            """
        ))

        b.connect(clock, "time", to: engine, "clock")
        b.connect(engine, "moving", to: clock, "running")
        b.connect(tapRun0, "tapped", to: engine, "pick0")
        b.connect(tapRun1, "tapped", to: engine, "pick1")
        b.connect(tapRun2, "tapped", to: engine, "pick2")
        b.connect(tapTab0, "tapped", to: engine, "tab0")
        b.connect(tapTab1, "tapped", to: engine, "tab1")
        b.connect(tapTab2, "tapped", to: engine, "tab2")
        b.connect(tapPlay, "tapped", to: engine, "playTap")
        b.connect(tapCamera, "tapped", to: engine, "cameraTap")
        b.connect(tapBack, "tapped", to: engine, "backTap")
        b.connect(explorerDrag, "x", to: engine, "dragX")
        b.connect(explorerDrag, "y", to: engine, "dragY")
        b.connect(explorerPan, "panning", to: engine, "panning")
        b.connect(scrubClamp, "result", to: engine, "scrubX")
        b.connect(scrubTouch, "down", to: engine, "scrubbing")
        b.note("Engine · 3D skier spline, trails, camera and telemetry", around: [clock, engine])

        // Wire Overview 3D trails, skier beacon, hero text & row highlights.
        b.connect(engine, "accent", to: overviewSkyView, ShaderUse.portID("accent"))
        for i in 0..<3 {
            b.connect(engine, "em\(i)", to: overviewStageView, objPort(K.runIDs[i], "emission"))
            b.connect(engine, "op\(i)", to: overviewStageView, objPort(K.runIDs[i], "opacity"))
        }
        b.connect(engine, "ovSkierX", to: overviewStageView, objPort(K.beacon, "x"))
        b.connect(engine, "ovSkierY", to: overviewStageView, objPort(K.beacon, "y"))
        b.connect(engine, "ovSkierZ", to: overviewStageView, objPort(K.beacon, "z"))
        b.connect(engine, "accent", to: overviewStageView, objPort(K.beacon, "emissionColor"))
        b.connect(engine, "ovSkierX", to: overviewStageView, objPort(K.beaconRing, "x"))
        b.connect(engine, "ovHaloY", to: overviewStageView, objPort(K.beaconRing, "y"))
        b.connect(engine, "ovSkierZ", to: overviewStageView, objPort(K.beaconRing, "z"))
        b.connect(engine, "accent", to: overviewStageView, objPort(K.beaconRing, "color"))

        b.connect(engine, "accent", to: b.property(.fill, of: overviewBadgeDot.id, at: Point2(x: 1488, y: 720)), "value")
        b.connect(engine, "runName", to: b.property(.text, of: overviewBadgeText.id, at: Point2(x: 1488, y: 864)), "value")
        b.connect(engine, "heroVert", to: b.property(.text, of: heroVert.id, at: Point2(x: 1488, y: 1008)), "value")
        b.connect(engine, "heroSub", to: b.property(.text, of: heroSub.id, at: Point2(x: 1488, y: 1152)), "value")
        for i in 0..<3 {
            let fillProp = b.property(.fill, of: runRows[i].id, at: Point2(x: 1488, y: 1296 + Double(i) * 144))
            let strokeProp = b.property(.strokeColor, of: runRows[i].id, at: Point2(x: 1488, y: 1296 + Double(i) * 144))
            b.connect(engine, "row\(i)Fill", to: fillProp, "value")
            b.connect(engine, "row\(i)Stroke", to: strokeProp, "value")
        }

        // Wire Explorer 3D scene, sky, profile shader, telemetry, play button & run switcher.
        let explorerStageView = b.view(explorerStage.id, at: Point2(x: 1200, y: 96))
        let explorerSkyView = b.view(explorerSky.id, at: Point2(x: 1200, y: 1200))
        let profileLayerView = b.view(profileView.id, at: Point2(x: 1200, y: 1488))

        b.connect(engine, "camYaw", to: explorerStageView, scenePort("cameraYaw"))
        b.connect(engine, "camPitch", to: explorerStageView, scenePort("cameraPitch"))
        b.connect(engine, "camDist", to: explorerStageView, scenePort("cameraDistance"))
        for i in 0..<3 {
            b.connect(engine, "em\(i)", to: explorerStageView, objPort(K.runIDs[i], "emission"))
            b.connect(engine, "op\(i)", to: explorerStageView, objPort(K.runIDs[i], "opacity"))
        }
        b.connect(engine, "skierX", to: explorerStageView, objPort(K.beacon, "x"))
        b.connect(engine, "skierY", to: explorerStageView, objPort(K.beacon, "y"))
        b.connect(engine, "skierZ", to: explorerStageView, objPort(K.beacon, "z"))
        b.connect(engine, "accent", to: explorerStageView, objPort(K.beacon, "emissionColor"))
        b.connect(engine, "skierX", to: explorerStageView, objPort(K.beaconRing, "x"))
        b.connect(engine, "haloY", to: explorerStageView, objPort(K.beaconRing, "y"))
        b.connect(engine, "skierZ", to: explorerStageView, objPort(K.beaconRing, "z"))
        b.connect(engine, "haloScale", to: explorerStageView, objPort(K.beaconRing, "scale"))
        b.connect(engine, "accent", to: explorerStageView, objPort(K.beaconRing, "color"))
        b.connect(engine, "snowCount", to: explorerStageView, objPort(K.snow, "count"))
        b.connect(engine, "snowTime", to: explorerStageView, objPort(K.snow, "time"))

        b.connect(engine, "accent", to: explorerSkyView, ShaderUse.portID("accent"))
        b.connect(engine, "camYaw", to: explorerSkyView, ShaderUse.portID("yaw"))

        b.connect(engine, "runMix", to: profileLayerView, ShaderUse.portID("run"))
        b.connect(engine, "progress", to: profileLayerView, ShaderUse.portID("progress"))
        b.connect(scrubActive, "value", to: profileLayerView, ShaderUse.portID("active"))
        b.connect(engine, "accent", to: profileLayerView, ShaderUse.portID("accent"))

        b.connect(engine, "accent", to: b.property(.fill, of: explorerBadgeDot.id, at: Point2(x: 1488, y: 96)), "value")
        b.connect(engine, "runName", to: b.property(.text, of: explorerBadgeText.id, at: Point2(x: 1488, y: 240)), "value")
        b.connect(engine, "cameraLabel", to: b.property(.text, of: cameraLabel.id, at: Point2(x: 1488, y: 384)), "value")
        b.connect(engine, "liveSpeed", to: b.property(.text, of: liveSpeed.id, at: Point2(x: 1488, y: 528)), "value")
        b.connect(speedLift, "value", to: b.property(.scale, of: liveSpeed.id, at: Point2(x: 1488, y: 528)), "value")
        b.connect(engine, "liveStatus", to: b.property(.text, of: liveStatus.id, at: Point2(x: 1488, y: 672)), "value")
        b.connect(engine, "accent", to: b.property(.textColor, of: liveStatus.id, at: Point2(x: 1488, y: 672)), "value")
        b.connect(engine, "liveElev", to: b.property(.text, of: liveElevation.id, at: Point2(x: 1488, y: 816)), "value")
        b.connect(engine, "liveGrade", to: b.property(.text, of: liveGrade.id, at: Point2(x: 1488, y: 960)), "value")
        b.connect(engine, "liveTime", to: b.property(.text, of: liveTime.id, at: Point2(x: 1488, y: 1104)), "value")
        b.connect(engine, "accent", to: b.property(.fill, of: playButton.id, at: Point2(x: 1488, y: 1248)), "value")
        b.connect(engine, "playSymbol", to: b.property(.symbol, of: playSymbol.id, at: Point2(x: 1488, y: 1392)), "value")
        b.connect(engine, "playLabel", to: b.property(.text, of: playLabel.id, at: Point2(x: 1488, y: 1536)), "value")
        b.connect(engine, "pillX", to: b.view(runPill.id, at: Point2(x: 1488, y: 1680)), "x")
        for i in 0..<3 {
            b.connect(engine, "tab\(i)Color", to: b.property(.textColor, of: tabLabels[i].id, at: Point2(x: 1488, y: 1824 + Double(i) * 144)), "value")
        }

        return SkiTrack(
            document: b.document,
            overview: overview.id,
            explorer: explorer.id,
            overviewStage: overviewStage.id,
            explorerStage: explorerStage.id,
            runRows: runRows.map(\.id),
            runTabs: runTabs.map(\.id),
            runPill: runPill.id,
            back: back.id,
            cameraButton: cameraButton.id,
            cameraLabel: cameraLabel.id,
            playButton: playButton.id,
            playLabel: playLabel.id,
            scrubArea: scrubArea.id,
            liveSpeed: liveSpeed.id,
            liveElevation: liveElevation.id,
            liveGrade: liveGrade.id,
            liveTime: liveTime.id,
            engine: engine
        )
    }
}
