import Foundation
import PaperModel
import PaperEngine

extension SampleDocuments {
    public struct LiquidGlass {
        public let document: Document
        /// The optical poster shader view that renders both Liquid Glass bodies over its artwork.
        public let stage: LayerID
        /// The Segmented Control that switches between Clear, Frosted and Prism finishes.
        public let finish: LayerID
        public let dropX: NodeID
        public let dropY: NodeID
        public let lift: NodeID
        public let blurSpring: NodeID
        public let bendSpring: NodeID
        public let prismSpring: NodeID

        public static let stageOrigin = Point2(x: ExampleStyle.margin, y: 146)
        public static let stageSize = Size2(width: ExampleStyle.column, height: 532)
        /// Where the floating glass droplet rests inside the stage on launch.
        public static let restDrop = Point2(x: 181, y: 198)
        /// Where the anchored glass capsule sits inside the stage.
        public static let dockCenter = Point2(x: 181, y: 418)
        /// The three optical finishes: Clear, Frosted, Prism.
        public static let finishTints: [ColorValue] = [
            ColorValue(white: 1, alpha: 0.05),
            ColorValue(white: 1, alpha: 0.28),
            ColorValue(red: 0.92, green: 0.96, blue: 1.0, alpha: 0.08),
        ]
    }

    /// A silky, jewel-toned normalized mesh gradient behind the poster graphics. Uses no
    /// time, so it renders once at full resolution and costs nothing at rest.
    static let liquidGlassBackdropSource = """
    float mesh_hash(float2 p) {
        return fract(sin(dot(p, float2(127.1, 311.7))) * 43758.5453);
    }

    float mesh_w(float2 p, float2 center, float radius) {
        float2 d = (p - center) / radius;
        return exp(-dot(d, d));
    }

    float4 shader(Frame frame, Inputs in) {
        float2 uv = frame.uv;
        // Gentle domain warp so the studio color fields flow organically.
        float2 p = uv + 0.05 * float2(sin(uv.y * 4.5 + 0.8), cos(uv.x * 3.8 - 0.6));

        float3 col = float3(0.0);
        float wsum = 0.0;
        float w;

        // Deep midnight sapphire core behind the hero typography so white glass rims & text pop.
        w = mesh_w(p, float2(0.50, 0.40), 0.42) * 1.45; col += float3(0.09, 0.11, 0.28) * w; wsum += w;
        // Rich studio color wells framing the optical plate.
        w = mesh_w(p, float2(0.08, 0.14), 0.44) * 1.25; col += float3(0.92, 0.24, 0.18) * w; wsum += w; // vermilion
        w = mesh_w(p, float2(0.92, 0.12), 0.42) * 1.15; col += float3(0.94, 0.54, 0.10) * w; wsum += w; // deep amber
        w = mesh_w(p, float2(0.08, 0.58), 0.44) * 1.20; col += float3(0.14, 0.28, 0.88) * w; wsum += w; // royal cobalt
        w = mesh_w(p, float2(0.92, 0.52), 0.44) * 1.25; col += float3(0.46, 0.18, 0.86) * w; wsum += w; // deep violet
        w = mesh_w(p, float2(0.86, 0.90), 0.44) * 1.15; col += float3(0.05, 0.56, 0.50) * w; wsum += w; // emerald teal
        w = mesh_w(p, float2(0.12, 0.90), 0.42) * 1.15; col += float3(0.76, 0.16, 0.44) * w; wsum += w; // berry rose

        float3 c = col / max(wsum, 0.001);
        // Subtle vignette and whisper-fine optical print grain.
        float vig = 1.0 - 0.18 * dot(uv - 0.5, uv - 0.5);
        c *= vig;
        c += (mesh_hash(floor(frame.position * frame.scale)) - 0.5) * 0.018;
        return float4(saturate(c), 1.0);
    }
    """

    static let liquidGlassSource = """
    // Liquid Glass: a draggable droplet and a docked capsule unified by a smooth-minimum
    // metaball SDF. Features hydrodynamic velocity squish, magnetic dock breathing,
    // curved-bevel Snell refraction, 5-band physical chromatic dispersion, IGN-dithered
    // linear-light optical frost, jewel-cut Fresnel speculars, and colored caustics.
    struct Inputs {
        float2 drop = float2(181, 198);
        float2 velocity = float2(0, 0);
        float lift = 0;
        float2 dock = float2(181, 418);
        float blur = 1.2;
        float refraction = 20;
        float dispersion = 0.5;
        float4 tint = float4(1, 1, 1, 0.05);
    };

    float3 glass_linear(float3 c) { return pow(max(c, 0.0), float3(2.2)); }
    float3 glass_stored(float3 c) { return pow(max(c, 0.0), float3(1.0 / 2.2)); }

    float sd_pill(float2 p, float2 halfSize, float r) {
        float2 q = abs(p) - halfSize + r;
        return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
    }

    float sd_smin(float a, float b, float k) {
        float h = saturate(0.5 + 0.5 * (b - a) / max(k, 1.0));
        return mix(b, a, h) - k * h * (1.0 - h);
    }

    // The combined liquid glass silhouette: a velocity-squished droplet melting into the dock.
    float glass_field(float2 p, Inputs in) {
        float radius = 64.0 + 7.0 * in.lift;
        float2 q = p - in.drop;
        float speed = min(length(in.velocity), 1500.0);
        float stretch = 1.0 + 0.24 * (speed / (speed + 420.0));
        float2 dir = speed > 1.0 ? in.velocity / speed : float2(1.0, 0.0);
        float2 perp = float2(-dir.y, dir.x);
        float2 local = float2(dot(q, dir) / stretch, dot(q, perp) * stretch);
        float dDrop = length(local) - radius;

        // Magnetic dock breathing as the droplet approaches.
        float prox = 1.0 - smoothstep(65.0, 175.0, length(in.drop - in.dock));
        float2 dockHalf = float2(96.0 + 2.5 * prox, 34.0 + 2.0 * prox);
        float dDock = sd_pill(p - in.dock, dockHalf, dockHalf.y);

        float mergeK = 44.0 + 10.0 * prox + 8.0 * in.lift;
        return sd_smin(dDrop, dDock, mergeK);
    }

    // 5-band spectral sample along the refraction offset: continuous rainbow dispersion
    // whose color-matching weights sum cleanly to (1, 1, 1) for neutral white.
    float3 sample_spectrum(Frame frame, float2 p, float2 offset, float disp, float2 lo, float2 hi) {
        if (disp <= 0.02) {
            return content(frame, clamp(p + offset, lo, hi)).rgb;
        }
        float3 cR = content(frame, clamp(p + offset * (1.0 - disp), lo, hi)).rgb;
        float3 cY = content(frame, clamp(p + offset * (1.0 - 0.5 * disp), lo, hi)).rgb;
        float3 cG = content(frame, clamp(p + offset, lo, hi)).rgb;
        float3 cC = content(frame, clamp(p + offset * (1.0 + 0.5 * disp), lo, hi)).rgb;
        float3 cB = content(frame, clamp(p + offset * (1.0 + disp), lo, hi)).rgb;
        return float3(
            0.60 * cR.r + 0.40 * cY.r,
            0.34 * cY.g + 0.42 * cG.g + 0.24 * cC.g,
            0.40 * cC.b + 0.60 * cB.b
        );
    }

    float4 shader(Frame frame, Inputs in) {
        float2 p = frame.position;
        float4 base = content(frame, p);
        float d = glass_field(p, in);

        // Floating ambient shadow, tight contact occlusion, and a colored transmitted caustic.
        float dShadow = glass_field(p - float2(0.0, 9.0 + 10.0 * in.lift), in);
        float shadowWidth = 22.0 + 14.0 * in.lift;
        float shadow = exp(-max(dShadow, 0.0) / shadowWidth) * (0.36 - 0.07 * in.lift);
        float contact = exp(-max(dShadow + 1.5, 0.0) / 5.5) * (0.22 * (1.0 - 0.55 * in.lift));
        float dCaustic = glass_field(p - float2(6.0, 12.0 + 8.0 * in.lift), in);
        float caustic = exp(-abs(dCaustic - 5.0) / 13.0) * (0.13 + 0.07 * in.lift);
        float3 causticHue = mix(float3(1.0), saturate(base.rgb * 1.4 + 0.18), 0.55);
        float3 backdrop = base.rgb * (1.0 - saturate(shadow + contact)) + causticHue * caustic;

        if (d >= 1.5) {
            return float4(saturate(backdrop), base.a);
        }

        // Outward normal of the merged liquid contour, smoothly damped at interior saddle points.
        float2 grad = float2(
            glass_field(p + float2(1.0, 0.0), in) - glass_field(p - float2(1.0, 0.0), in),
            glass_field(p + float2(0.0, 1.0), in) - glass_field(p - float2(0.0, 1.0), in)
        );
        float gradLen = length(grad);
        float2 outward = gradLen > 0.001 ? (grad / gradLen) * smoothstep(0.0, 0.85, gradLen) : float2(0.0);

        // 3D curved-bevel height profile: crisp meniscus rim tapering smoothly into a convex face.
        float rim = 24.0;
        float t = saturate(-d / rim);
        float edgeCurve = pow(1.0 - t, 2.5);
        float domeCurve = (1.0 - saturate(-d / 110.0)) * 0.16;
        float3 N = normalize(float3(outward * (edgeCurve * 0.88 + domeCurve * 0.32), 0.28 + 0.72 * sqrt(t)));

        // Snell refraction and 5-band chromatic dispersion strongest along the curved bevel.
        float bend = in.refraction * (edgeCurve * 0.88 + domeCurve * 0.50) * (1.0 + 0.14 * in.lift);
        float2 offset = -outward * bend;
        float disp = in.dispersion * (0.17 + 0.04 * in.lift) * (0.22 + 0.78 * edgeCurve);

        float2 lo = float2(1.0), hi = frame.size - float2(1.0);
        float3 sharpRGB = sample_spectrum(frame, p, offset, disp, lo, hi);
        float3 sharpLin = glass_linear(sharpRGB);

        // Deterministic IGN-rotated 36-tap Vogel frost in linear light (zero ring banding).
        float3 refractedLin = sharpLin;
        if (in.blur > 0.25) {
            float spin = fract(52.9829189 * fract(dot(p * frame.scale, float2(0.06711056, 0.00583715)))) * 6.2831853;
            float3 sum = float3(0.0);
            float wsum = 0.0;
            float2 seenG = p + offset;
            float2 seenR = p + offset * (1.0 - disp * 0.75);
            float2 seenB = p + offset * (1.0 + disp * 0.75);
            for (int i = 0; i < 36; i++) {
                float angle = spin + 2.39996323 * float(i);
                float frac = (float(i) + 0.5) / 36.0;
                float rTap = in.blur * sqrt(frac);
                float2 tap = float2(cos(angle), sin(angle)) * rTap;
                float w = exp(-1.35 * frac);
                float2 pG = clamp(seenG + tap, lo, hi);
                float3 c;
                if (disp > 0.04) {
                    float2 pR = clamp(seenR + tap, lo, hi);
                    float2 pB = clamp(seenB + tap, lo, hi);
                    c = float3(content(frame, pR).r, content(frame, pG).g, content(frame, pB).b);
                } else {
                    c = content(frame, pG).rgb;
                }
                sum += glass_linear(c) * w;
                wsum += w;
            }
            float3 blurredLin = sum / max(wsum, 0.001);
            float detail = mix(0.82, 0.16, saturate(in.blur / 20.0));
            refractedLin = mix(blurredLin, sharpLin, detail);
        }

        // Light veil and linear-to-sRGB vibrancy preservation so colors glow richly through glass.
        float3 tintLin = glass_linear(in.tint.rgb);
        float3 glass = glass_stored(mix(refractedLin, tintLin, saturate(in.tint.a)));
        float luma = dot(glass, float3(0.2126, 0.7152, 0.0722));
        float vibrancy = 1.15 + 0.35 * saturate(in.blur / 20.0);
        glass = saturate(mix(float3(luma), glass, vibrancy));

        // Dynamic studio specular lighting tilted subtly by the droplet's motion.
        float2 vTilt = clamp(in.velocity / 1200.0, float2(-0.35), float2(0.35));
        float3 keyDir = normalize(float3(-0.54 + vTilt.x * 0.4, -0.74 + vTilt.y * 0.4, 0.40));
        float3 rimDir = normalize(float3(0.56 - vTilt.x * 0.3, 0.72 - vTilt.y * 0.3, 0.38));
        float3 viewDir = float3(0.0, 0.0, 1.0);

        float fresnel = pow(1.0 - saturate(N.z), 3.0);
        float3 halfKey = normalize(keyDir + viewDir);
        float3 halfRim = normalize(rimDir + viewDir);
        float specKey = pow(saturate(dot(N, halfKey)), 44.0);
        float specRim = pow(saturate(dot(N, halfRim)), 22.0);

        // Razor-crisp jewel-cut edge filament with strong light-to-shadow contrast around the rim.
        float edgeLine = smoothstep(1.4, 0.0, abs(d + 0.85));
        float facingKey = pow(saturate(dot(outward, normalize(float2(-0.62, -0.78)))), 1.6);
        float facingBounce = pow(saturate(dot(outward, normalize(float2(0.62, 0.78)))), 2.0);
        float rimLight = edgeLine * (0.07 + 0.94 * facingKey + 0.56 * facingBounce);

        // Whisper-thin internal total-reflection shadow along the dark flanks for physical thickness.
        float innerDark = smoothstep(3.2, 0.0, abs(d + 3.2)) * (1.0 - 0.65 * facingKey - 0.35 * facingBounce) * 0.18;
        glass *= (1.0 - max(innerDark, 0.0));

        // Broad overhead softbox gloss sheen across the upper-left bevel.
        float sheen = pow(saturate(dot(N, normalize(float3(-0.38, -0.58, 0.72)))), 9.0) * (0.09 + 0.05 * in.lift);

        // Spectral iridescence on the Fresnel rim in high-dispersion Prism mode.
        float angle = atan2(outward.y, outward.x);
        float3 irid = 0.72 + 0.28 * cos(angle * 2.0 + float3(0.0, 2.1, 4.2));
        float3 prismSheen = mix(float3(1.0), irid, saturate((in.dispersion - 1.2) * 0.55));
        float boost = 1.0 + 0.26 * in.lift;
        glass += prismSheen * (rimLight * 0.80 + specKey * 0.64 + specRim * 0.28 + fresnel * 0.20 + sheen) * boost;

        float alpha = saturate(0.5 - d);
        float3 finalColor = mix(backdrop, saturate(glass), alpha);
        return float4(saturate(finalColor), base.a);
    }
    """

    /// An interactive Liquid Glass optical studio: drag a glass droplet over vibrant poster
    /// artwork and bold typography to see curved-bevel Snell refraction, 5-band chromatic
    /// dispersion, velocity stretch, and liquid metaball merging with an anchored glass
    /// capsule. Switch between Clear, Frosted and Prism finishes with spring-animated optics.
    public static func liquidGlass() -> LiquidGlass {
        typealias S = ExampleStyle
        typealias L = LiquidGlass
        let w = L.stageSize.width
        let white = ColorValue(white: 1)
        func faint(_ alpha: Double) -> ColorValue { ColorValue(white: 1, alpha: alpha) }

        func ring(_ name: String, center: Point2, side: Double, alpha: Double) -> Layer {
            Layer(name: name, kind: .ellipse, properties: [
                .position: .point(Point2(x: center.x - side / 2, y: center.y - side / 2)),
                .size: .size(Size2(width: side, height: side)),
                .fill: .color(.clear), .strokeColor: .color(faint(alpha)), .strokeWidth: .number(1),
            ])
        }
        func tick(_ name: String, at point: Point2, size: Size2, alpha: Double = 0.45) -> Layer {
            Layer(name: name, kind: .view, properties: [
                .position: .point(point), .size: .size(size), .fill: .color(faint(alpha)),
            ])
        }
        func rule(_ name: String, y: Double, alpha: Double = 0.22) -> Layer {
            Layer(name: name, kind: .view, properties: [
                .position: .point(Point2(x: 24, y: y)), .size: .size(Size2(width: w - 48, height: 1)),
                .fill: .color(faint(alpha)),
            ])
        }
        func mono(_ name: String, _ text: String, at point: Point2, width: Double, align: String = "Left", alpha: Double = 0.78) -> Layer {
            var layer = S.text(name, text, at: point, size: 11, weight: 600, color: faint(alpha), width: width, align: align)
            layer.properties[.fontFamily] = .text("SF Mono")
            return layer
        }

        // Seamless smooth color-field gradient rendered once beneath the crisp Swiss optics.
        var backdrop = Layer.new(.shader, name: "Backdrop")
        backdrop.shader = ShaderUse(source: liquidGlassBackdropSource)
        backdrop.properties = [
            .position: .point(.zero), .size: .size(L.stageSize), .enabled: .bool(false),
        ]

        // Precision cardinal ticks around the inner optical calibration ring.
        let rInner = 108.0
        let cx = L.restDrop.x, cy = L.restDrop.y
        let ticks: [Layer] = [
            tick("North Tick", at: Point2(x: cx - 0.5, y: cy - rInner - 5), size: Size2(width: 1, height: 10)),
            tick("South Tick", at: Point2(x: cx - 0.5, y: cy + rInner - 5), size: Size2(width: 1, height: 10)),
            tick("West Tick", at: Point2(x: cx - rInner - 5, y: cy - 0.5), size: Size2(width: 10, height: 1)),
            tick("East Tick", at: Point2(x: cx + rInner - 5, y: cy - 0.5), size: Size2(width: 10, height: 1)),
        ]

        // Seven luminous spectrograph bars behind the docked glass capsule.
        let spectrumHex = ["#FF4D38", "#FF9F1C", "#FACC15", "#10B981", "#06B6D4", "#3B62FF", "#8B5CF6"]
        let barCount = spectrumHex.count
        let barGap = 8.0
        let barWidth = (w - 48 - barGap * Double(barCount - 1)) / Double(barCount)
        let spectrumBars: [Layer] = spectrumHex.enumerated().map { index, hex in
            let x = 24 + Double(index) * (barWidth + barGap)
            return Layer(name: "Band \(index + 1)", kind: .view, properties: [
                .position: .point(Point2(x: x, y: 360)), .size: .size(Size2(width: barWidth, height: 114)),
                .fill: .color(ColorValue(hex: hex)!), .cornerRadius: .number(11),
            ], children: [
                Layer(name: "Dot", kind: .ellipse, properties: [
                    .position: .point(Point2(x: (barWidth - 4) / 2, y: 10)),
                    .size: .size(Size2(width: 4, height: 4)), .fill: .color(faint(0.65)),
                ]),
                Layer(name: "Spine", kind: .view, properties: [
                    .position: .point(Point2(x: (barWidth - 3) / 2, y: 22)),
                    .size: .size(Size2(width: 3, height: 80)),
                    .fill: .color(faint(0.32)), .cornerRadius: .number(1.5),
                ]),
            ])
        }

        var stage = Layer.new(.shader, name: "Stage")
        stage.shader = ShaderUse(source: liquidGlassSource)
        stage.properties = [
            .position: .point(L.stageOrigin), .size: .size(L.stageSize),
            .fill: .color(ColorValue(hex: "#121526")!), .cornerRadius: .number(32), .clips: .bool(true),
            .shadowColor: .color(S.shadow), .shadowRadius: .number(22), .shadowOffset: .point(Point2(x: 0, y: 10)),
        ]
        stage.children = [
            backdrop,
            // Fine optical rings and ruled hairlines make refraction immediately readable.
            ring("Outer Ring", center: L.restDrop, side: 312, alpha: 0.20),
            ring("Inner Ring", center: L.restDrop, side: rInner * 2, alpha: 0.28),
        ] + ticks + [
            rule("Top Rule", y: 46, alpha: 0.24),
            rule("Upper Rule", y: 148, alpha: 0.22),
            rule("Lower Rule", y: 248, alpha: 0.22),
            rule("Spectrum Rule", y: 338, alpha: 0.20),
            rule("Bottom Rule", y: 492, alpha: 0.24),
            // Crisp editorial poster typography refracted by the droplet.
            mono("Index Label", "IOR 1.52", at: Point2(x: 24, y: 22), width: 120),
            mono("Field Label", "METABALL SDF", at: Point2(x: w - 164, y: 22), width: 140, align: "Right"),
            S.text("Display", "PRISM", at: Point2(x: 0, y: 154), size: 74, weight: 800, color: white, width: w, align: "Center"),
            mono("Subtitle", "SNELL REFRACTION · DISPERSION", at: Point2(x: 0, y: 264), width: w, align: "Center", alpha: 0.84),
        ] + spectrumBars + [
            mono("Wave Low", "420 NM", at: Point2(x: 24, y: 502), width: 90),
            mono("Wave Mid", "560 NM", at: Point2(x: (w - 90) / 2, y: 502), width: 90, align: "Center"),
            mono("Wave High", "700 NM", at: Point2(x: w - 114, y: 502), width: 90, align: "Right"),
        ]

        let screen = Layer(name: "Screen", kind: .screen, properties: [.fill: .color(S.paper)],
                           children: S.header("Optical Study", "Liquid Glass") + [
                               stage,
                               S.hint("Drag to bend and merge", symbol: "hand.draw.fill", y: 702),
                           ])

        var b = Builder(screen: screen)

        // Row 1: Dragging or tapping glides the droplet with spring inertia and velocity stretch.
        let touch = b.interaction(on: stage.id, at: Point2(x: 48, y: 96))
        let aim = b.document.graph.add(PatchNode(
            kind: PatchKind.javascript, position: PatchGrid.snap(Point2(x: 336, y: 96)), name: "Aim",
            script: """
            // Converts a screen touch into the droplet's resting spot inside the poster.
            // Double-tapping returns it smoothly to the hero position.
            inputs = { down: false, position: point(0, 0), reset: pulse() };
            outputs = { x: \(Int(L.restDrop.x)), y: \(Int(L.restDrop.y)) };

            let x = \(Int(L.restDrop.x)), y = \(Int(L.restDrop.y));
            function evaluate(inputs, outputs) {
              if (inputs.reset) {
                x = \(Int(L.restDrop.x));
                y = \(Int(L.restDrop.y));
              } else if (inputs.down) {
                x = Math.min(Math.max(inputs.position.x - \(Int(L.stageOrigin.x)), 56), \(Int(L.stageSize.width) - 56));
                y = Math.min(Math.max(inputs.position.y - \(Int(L.stageOrigin.y)), 68), \(Int(L.stageSize.height) - 68));
              }
              outputs.x = x;
              outputs.y = y;
            }
            """
        ))
        let dropX = b.add("spring", at: Point2(x: 624, y: 96), name: "Drop X", inputs: [
            "target": .number(L.restDrop.x), "response": .number(0.38), "damping": .number(0.70),
        ])
        let dropY = b.add("spring", at: Point2(x: 624, y: 324), name: "Drop Y", inputs: [
            "target": .number(L.restDrop.y), "response": .number(0.38), "damping": .number(0.70),
        ])
        let drop = b.add("makePoint", at: Point2(x: 912, y: 96), name: "Drop")
        let velocity = b.add("makePoint", at: Point2(x: 912, y: 324), name: "Velocity")
        let stageView = b.view(stage.id, at: Point2(x: 1200, y: 96))

        b.connect(touch, "down", to: aim, "down")
        b.connect(touch, "position", to: aim, "position")
        b.connect(touch, "doubleTap", to: aim, "reset")
        b.connect(aim, "x", to: dropX, "target")
        b.connect(aim, "y", to: dropY, "target")
        b.connect(dropX, "value", to: drop, "x")
        b.connect(dropY, "value", to: drop, "y")
        b.connect(dropX, "velocity", to: velocity, "x")
        b.connect(dropY, "velocity", to: velocity, "y")
        b.connect(drop, "point", to: stageView, ShaderUse.portID("drop"))
        b.connect(velocity, "point", to: stageView, ShaderUse.portID("velocity"))

        // Row 2: Pressing swells the droplet, softens its shadow, and boosts the Fresnel rim.
        let lift = b.add("spring", at: Point2(x: 336, y: 648), name: "Lift", inputs: [
            "response": .number(0.28), "damping": .number(0.68),
        ])
        b.connect(touch, "down", to: lift, "target")
        b.connect(lift, "value", to: stageView, ShaderUse.portID("lift"))

        // Row 3: Switching finishes springs the glass between Clear, Frosted and Prism optics.
        let controls = b.place(
            ComponentLibrary.iOS("Segmented Control"), name: "Finish",
            at: Point2(x: 40, y: 762), width: S.device.width - 80,
            inputs: ["Segments": .text("Clear, Frosted, Prism"), "Selected": .number(0)],
            patchAt: Point2(x: 48, y: 948)
        )
        let blurPick = b.add("optionPicker", at: Point2(x: 336, y: 948), name: "Blur", type: .number, inputs: [
            "value0": .number(1.2), "value1": .number(20), "value2": .number(1.6),
        ])
        let bendPick = b.add("optionPicker", at: Point2(x: 336, y: 1176), name: "Refraction", type: .number, inputs: [
            "value0": .number(20), "value1": .number(16), "value2": .number(30),
        ])
        let prismPick = b.add("optionPicker", at: Point2(x: 336, y: 1404), name: "Dispersion", type: .number, inputs: [
            "value0": .number(0.5), "value1": .number(0.35), "value2": .number(3.0),
        ])
        let tintPick = b.add("optionPicker", at: Point2(x: 336, y: 1632), name: "Tint", type: .color, inputs: [
            "value0": .color(L.finishTints[0]), "value1": .color(L.finishTints[1]), "value2": .color(L.finishTints[2]),
        ])
        let blurSpring = b.add("spring", at: Point2(x: 624, y: 948), name: "Blur Spring", inputs: [
            "target": .number(1.2), "response": .number(0.45), "damping": .number(0.85),
        ])
        let bendSpring = b.add("spring", at: Point2(x: 624, y: 1176), name: "Refraction Spring", inputs: [
            "target": .number(20), "response": .number(0.45), "damping": .number(0.85),
        ])
        let prismSpring = b.add("spring", at: Point2(x: 624, y: 1404), name: "Dispersion Spring", inputs: [
            "target": .number(0.5), "response": .number(0.45), "damping": .number(0.85),
        ])

        let finishNode = controls.node!
        b.wire(finishNode, "Selected", to: blurPick, "option")
        b.wire(finishNode, "Selected", to: bendPick, "option")
        b.wire(finishNode, "Selected", to: prismPick, "option")
        b.wire(finishNode, "Selected", to: tintPick, "option")
        b.connect(blurPick, "value", to: blurSpring, "target")
        b.connect(bendPick, "value", to: bendSpring, "target")
        b.connect(prismPick, "value", to: prismSpring, "target")
        b.connect(blurSpring, "value", to: stageView, ShaderUse.portID("blur"))
        b.connect(bendSpring, "value", to: stageView, ShaderUse.portID("refraction"))
        b.connect(prismSpring, "value", to: stageView, ShaderUse.portID("dispersion"))
        b.connect(tintPick, "value", to: stageView, ShaderUse.portID("tint"))

        b.note("Follow · Springs glide and stretch the drop", around: [touch, aim, dropX, dropY, drop, velocity])
        b.note("Lift · Press swells it", around: [lift])
        b.note("Finish · Presets spring the glass optics", around: [blurPick, bendPick, prismPick, tintPick, blurSpring, bendSpring, prismSpring])

        return LiquidGlass(
            document: b.document, stage: stage.id, finish: controls.layer,
            dropX: dropX, dropY: dropY, lift: lift,
            blurSpring: blurSpring, bendSpring: bendSpring, prismSpring: prismSpring
        )
    }
}
