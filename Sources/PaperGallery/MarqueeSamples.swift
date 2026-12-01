import Foundation
import PaperModel
import PaperEngine

// Three showcase prototypes, where shaders, glass and motion work together as they would in
// a finished app: a music player, a weather screen and a holographic card. Each is still
// small enough to take apart, and says in its graph what each group of patches does.

extension SampleDocuments {
    // MARK: Weather

    public struct Weather {
        public let document: Document
        public let sky: LayerID
        public let scrubber: LayerID
        public let temperature: LayerID
        public let clock: LayerID
        public let hour: NodeID

        /// The hour it starts at: late afternoon.
        public static let startHour: Double = 17.5
        /// The track the knob runs along, inside the card.
        public static let track = (x: 24.0, width: 322.0)
    }

    static let skySource = """
    // A whole day's sky from one number: `hour`, from 0 to 24. The sun rises at six on the
    // left and sets at six on the right, the moon takes its place, the colors follow, stars
    // come out at night and clouds drift all the time.
    struct Inputs {
        float hour = 17.5;
    };

    float sky_hash(float2 p) {
        return fract(sin(dot(p, float2(127.1, 311.7))) * 43758.5453);
    }

    float sky_noise(float2 p) {
        float2 cell = floor(p);
        float2 f = fract(p);
        f = f * f * (3.0 - 2.0 * f);
        float top = mix(sky_hash(cell), sky_hash(cell + float2(1, 0)), f.x);
        float bottom = mix(sky_hash(cell + float2(0, 1)), sky_hash(cell + float2(1, 1)), f.x);
        return mix(top, bottom, f.y);
    }

    float sky_clouds(float2 p) {
        float sum = 0.0;
        float weight = 0.5;
        for (int i = 0; i < 4; i++) {
            sum += sky_noise(p) * weight;
            p = p * 2.03 + float2(1.7, 9.2);
            weight *= 0.5;
        }
        return sum;
    }

    float4 shader(Frame frame, Inputs in) {
        float h = fmod(fmod(in.hour, 24.0) + 24.0, 24.0);
        // How high the sun is: -1 at midnight, 1 at noon.
        float height = -cos(h / 24.0 * 6.2831853);
        float day = smoothstep(-0.2, 0.35, height);
        float golden = exp(-pow(height * 3.0, 2.0));
        float night = 1.0 - smoothstep(-0.35, 0.0, height);
        float2 uv = frame.uv;

        float3 top = mix(float3(0.02, 0.03, 0.10), float3(0.13, 0.42, 0.90), day);
        float3 low = mix(float3(0.07, 0.09, 0.24), float3(0.60, 0.80, 1.00), day);
        top = mix(top, float3(0.28, 0.22, 0.52), golden * 0.6);
        low = mix(low, float3(1.00, 0.52, 0.30), golden * 0.9);
        float3 color = mix(top, low, smoothstep(0.0, 0.78, uv.y));

        // The sun along its arc, and the moon twelve hours behind it.
        float along = (h - 6.0) / 12.0;
        float2 sun = float2(0.1 + 0.8 * along, 0.66 - 0.5 * height) * frame.size;
        float r = length(frame.position - sun);
        float3 sunColor = mix(float3(1.0, 0.50, 0.28), float3(1.0, 0.97, 0.88), day);
        float up = smoothstep(-0.25, 0.0, height);
        color += sunColor * exp(-r * r / 20000.0) * 0.55 * up;
        color = mix(color, sunColor, smoothstep(30.0, 27.0, r) * up);
        float moonAlong = fmod(h + 6.0, 24.0) / 12.0;
        float2 moon = float2(0.1 + 0.8 * moonAlong, 0.66 + 0.5 * height) * frame.size;
        float m = length(frame.position - moon);
        float moonUp = smoothstep(-0.25, 0.0, -height);
        color += float3(0.6, 0.7, 1.0) * exp(-m * m / 9000.0) * 0.25 * moonUp;
        color = mix(color, float3(0.92, 0.94, 1.0), smoothstep(20.0, 18.0, m) * moonUp);

        // Stars, which twinkle.
        float star = sky_hash(floor(frame.position / 3.0));
        float twinkle = 0.55 + 0.45 * sin(frame.time * 2.5 + star * 60.0);
        color += step(0.995, star) * twinkle * night * (1.0 - uv.y);

        // Clouds drift; their color follows the light.
        float2 drift = float2(uv.x * 2.6 + frame.time * 0.012, uv.y * 7.0);
        float cloud = smoothstep(0.52, 0.82, sky_clouds(drift)) * smoothstep(0.7, 0.1, uv.y);
        float3 cloudColor = mix(float3(0.13, 0.14, 0.26), float3(1.0), day);
        cloudColor = mix(cloudColor, float3(1.0, 0.68, 0.55), golden * 0.7);
        color = mix(color, cloudColor, cloud * 0.8);

        // Two lines of hills.
        float far = 0.70 + 0.035 * sin(uv.x * 6.0 + 1.0) + 0.015 * sin(uv.x * 17.0);
        float near = 0.79 + 0.045 * sin(uv.x * 3.5 + 2.4) + 0.012 * sin(uv.x * 23.0);
        float3 hills = mix(float3(0.05, 0.06, 0.15), float3(0.28, 0.46, 0.62), day);
        hills = mix(hills, float3(0.46, 0.28, 0.44), golden * 0.5);
        color = mix(color, hills, smoothstep(far, far + 0.003, uv.y));
        color = mix(color, hills * 0.55, smoothstep(near, near + 0.003, uv.y));
        return float4(color, 1);
    }
    """

    /// A weather screen whose sky is one shader with an hour as its input. A finger along
    /// the card scrubs through the day: the sun crosses, the light turns golden, the stars
    /// come out, and a script works out what the words say.
    public static func weather() -> Weather {
        typealias S = ExampleStyle
        typealias Library = ComponentLibrary
        let w = S.device.width
        let white = ColorValue(white: 1)
        func faint(_ alpha: Double) -> ColorValue { ColorValue(white: 1, alpha: alpha) }
        func lift(_ layer: Layer) -> Layer {
            var layer = layer
            layer.properties[.shadowColor] = .color(ColorValue(white: 0, alpha: 0.22))
            layer.properties[.shadowRadius] = .number(10)
            layer.properties[.shadowOffset] = .point(Point2(x: 0, y: 2))
            return layer
        }

        var sky = Layer.new(.shader, name: "Sky")
        sky.shader = ShaderUse(source: skySource, inputs: ["hour": .number(Weather.startHour)])
        sky.properties[.size] = .size(S.device)

        let place = lift(S.text("Place", "MY LOCATION", at: Point2(x: 0, y: 82), size: 13, weight: 700, color: faint(0.8), width: w, align: "Center"))
        let city = lift(S.text("City", "Lisbon", at: Point2(x: 0, y: 102), size: 34, weight: 600, color: white, width: w, align: "Center"))
        let temperature = lift(S.text("Temperature", "22°", at: Point2(x: 0, y: 140), size: 104, weight: 200, color: white, width: w, align: "Center"))
        let condition = lift(S.text("Condition", "Golden hour", at: Point2(x: 0, y: 272), size: 20, weight: 500, color: white, width: w, align: "Center"))
        let range = lift(S.text("Range", "H 22°  L 12°", at: Point2(x: 0, y: 300), size: 17, weight: 500, color: faint(0.8), width: w, align: "Center"))

        let track = Weather.track
        let ticks: [Layer] = ["12 AM", "6 AM", "12 PM", "6 PM", "12 AM"].enumerated().map { index, label in
            S.text("Tick \(index + 1)", label, at: Point2(x: track.x + Double(index) * track.width / 4 - 30, y: 150),
                   size: 11, weight: 600, color: faint(0.6), width: 60, align: "Center")
        }
        let rail = Layer(name: "Rail", kind: .view, properties: [
            .position: .point(Point2(x: track.x, y: 128)), .size: .size(Size2(width: track.width, height: 4)),
            .fill: .color(faint(0.3)), .cornerRadius: .number(2),
        ])
        let knob = Layer(name: "Knob", kind: .ellipse, properties: [
            .position: .point(Point2(x: track.x + track.width * Weather.startHour / 24 - 11, y: 119)),
            .size: .size(Size2(width: 22, height: 22)), .fill: .color(white),
            .shadowColor: .color(ColorValue(red: 1, green: 0.85, blue: 0.5, alpha: 0.9)), .shadowRadius: .number(10),
        ])
        let clock = S.text("Clock", "5:30 PM", at: Point2(x: 24, y: 46), size: 30, weight: 600, color: white)
        let icon = S.symbol("Icon", "sun.haze.fill", at: Point2(x: 314, y: 48), side: 32, color: white)
        let card = Library.glass("Card", [
            .position: .point(Point2(x: 16, y: 596)), .size: .size(Size2(width: w - 32, height: 190)),
        ], radius: 30, inputs: ["tint": .color(ColorValue(white: 1, alpha: 0.16))], [
            S.text("Heading", "THROUGH THE DAY", at: Point2(x: 24, y: 22), size: 12, weight: 700, color: faint(0.7)),
            clock, icon, rail, knob,
        ] + ticks)
        // What the finger touches: the whole card.
        let scrubber = Layer(name: "Scrubber", kind: .view, properties: [
            .position: .point(Point2(x: 16, y: 596)), .size: .size(Size2(width: w - 32, height: 190)),
        ])
        let screen = Layer(name: "Screen", kind: .screen, properties: [.fill: .color(.black)], children: [
            sky, place, city, temperature, condition, range, card, scrubber,
            S.hint("Drag across the card to change the hour", symbol: "hand.draw.fill", y: 800, dark: true),
        ])

        var b = Builder(screen: screen)
        // The finger moves the hour: a spring held by the finger follows it from wherever it
        // was, and on release it stays where it was let go.
        let touch = b.interaction(on: scrubber.id, at: Point2(x: 48, y: 96))
        let split = b.add("splitPoint", at: Point2(x: 336, y: 96))
        let hours = b.add("multiply", at: Point2(x: 624, y: 96), name: "In Hours", inputs: ["b": .number(24 / track.width)])
        let hour = b.add("spring", at: Point2(x: 912, y: 96), name: "Hour", inputs: [
            "target": .number(Weather.startHour), "response": .number(0.5), "damping": .number(1),
        ])
        let edges = b.add("pulse", at: Point2(x: 336, y: 432), name: "Touch Began / Ended")
        let offset = b.add("subtract", at: Point2(x: 624, y: 432), name: "From the Start", inputs: ["b": .number(Weather.startHour)])
        let kept = b.add("sampleHold", at: Point2(x: 912, y: 432), name: "Let Go At", type: .number)
        let resting = b.add("add", at: Point2(x: 1200, y: 432), name: "Resting Hour", inputs: ["b": .number(Weather.startHour)])
        b.connect(touch, "position", to: split, "point")
        b.connect(split, "x", to: hours, "a")
        b.connect(hours, "result", to: hour, "held")
        b.connect(touch, "down", to: hour, "hold")
        b.connect(touch, "down", to: edges, "value")
        b.connect(hour, "value", to: offset, "a")
        b.connect(offset, "result", to: kept, "value")
        b.connect(edges, "turnedOff", to: kept, "sample")
        b.connect(kept, "value", to: resting, "a")
        b.connect(resting, "result", to: hour, "target")

        // The hour paints the sky and, through a script, writes the words.
        let skyView = b.view(sky.id, at: Point2(x: 1488, y: 96))
        b.connect(hour, "value", to: skyView, ShaderUse.portID("hour"))
        let forecast = b.document.graph.add(PatchNode(
            kind: PatchKind.javascript, position: PatchGrid.snap(Point2(x: 912, y: 696)), name: "Forecast",
            script: """
            // What the screen says at an hour of the day: the time, the temperature, a few
            // words and a symbol, and where the knob is along the track.
            inputs = { hour: 17.5 };
            outputs = { time: "", temperature: "", condition: "", symbol: "", knob: 0 };

            function evaluate(inputs, outputs) {
              const h = ((inputs.hour % 24) + 24) % 24;
              const minutes = Math.floor(h * 60) % 1440;
              const hh = Math.floor(minutes / 60), mm = minutes % 60;
              const twelve = hh % 12 === 0 ? 12 : hh % 12;
              outputs.time = twelve + ":" + String(Math.floor(mm / 15) * 15).padStart(2, "0") + (hh < 12 ? " AM" : " PM");
              // Coolest just before dawn, warmest late in the afternoon.
              const warmth = 0.5 - 0.5 * Math.cos((h - 4.5) / 24 * 2 * Math.PI);
              outputs.temperature = Math.round(12 + 10 * warmth) + "°";
              const [words, symbol] =
                h < 5 ? ["Clear night", "moon.stars.fill"] :
                h < 7.5 ? ["Sunrise", "sunrise.fill"] :
                h < 11 ? ["Bright morning", "sun.max.fill"] :
                h < 15.5 ? ["Sunny", "sun.max.fill"] :
                h < 18 ? ["Golden hour", "sun.haze.fill"] :
                h < 19.5 ? ["Sunset", "sunset.fill"] :
                ["Clear night", "moon.stars.fill"];
              outputs.condition = words;
              outputs.symbol = symbol;
              outputs.knob = \(track.x) + h / 24 * \(track.width) - 11;
            }
            """
        ))
        b.connect(hour, "value", to: forecast, "hour")
        let temperatureText = b.property(.text, of: temperature.id, at: Point2(x: 1200, y: 648))
        let conditionText = b.property(.text, of: condition.id, at: Point2(x: 1200, y: 816))
        let clockText = b.property(.text, of: clock.id, at: Point2(x: 1200, y: 984))
        let iconSymbol = b.property(.symbol, of: icon.id, at: Point2(x: 1200, y: 1152))
        let knobView = b.view(knob.id, at: Point2(x: 1200, y: 1320))
        b.connect(forecast, "temperature", to: temperatureText, "value")
        b.connect(forecast, "condition", to: conditionText, "value")
        b.connect(forecast, "time", to: clockText, "value")
        b.connect(forecast, "symbol", to: iconSymbol, "value")
        b.connect(forecast, "knob", to: knobView, "x")

        b.note("Scrub · Held, the hour follows the finger", around: [touch, split, hours, hour])
        b.note("Stay · Let go, it rests where it was left", around: [edges, offset, kept, resting])
        b.note("Words · A script reads the hour", around: [forecast])

        return Weather(document: b.document, sky: sky.id, scrubber: scrubber.id, temperature: temperature.id, clock: clock.id, hour: hour)
    }
}
