import AppKit
import PaperModel

extension AssistantToolbox {
    static let sceneFields: Set<String> = ["mesh","objects","inputs","remove","materials","geometry","generate","lighting","weather","frame","animate"]

    /// Recipes expand once into ordinary, individually editable scene inputs. The
    /// existing set_scene parser validates the expanded objects and resolves links.
    func expandScene(_ request: [String: Any], in scene: SceneUse, view: LayerID) throws -> [String: Any] {
        var result = request
        if let imports = request["imports"] { try importSceneFiles(imports) }
        var inputs = [String: Any]()
        if let lighting = request["lighting"] {
            inputs = ["backdrop": true, "shadowSpan": 12, "contactShade": 0.45, "edgeSmoothing": 0.55]
            let values: [String: Any]
            switch lighting as? String {
            case "photo":
                values = ["environment":"Softbox", "backdrop":false, "lightYaw":-43, "lightPitch":48,
                          "lightColor":"#ffeed8", "lightIntensity":3.1, "environmentIntensity":0.42,
                          "lightSoftness":0.19, "contactShade":0.65, "bounceLight":0.28,
                          "refineStill":true, "toneMap":"ACES", "aperture":0.045, "vignette":0.16,
                          "edgeSmoothing":0.7, "rayTracing":true, "rayQuality":"Full"]
            case "studio":
                values = ["environment":"Softbox", "lightColor":"#fff3e8", "lightYaw":42, "lightPitch":47,
                          "lightIntensity":2.3, "environmentIntensity":1, "bloom":0.09, "sunShafts":0]
            case "golden":
                values = ["environment":"Alpenglow", "lightColor":"#ffc896", "lightYaw":165, "lightPitch":12,
                          "lightIntensity":3.2, "environmentIntensity":0.78, "bloom":0.19, "sunShafts":0.15]
            case "neon":
                values = ["environment":"Night", "lightColor":"#72baff", "lightYaw":-32, "lightPitch":34,
                          "lightIntensity":0.51, "environmentIntensity":0.69, "bloom":0.34, "sunShafts":0]
            default: throw Problem("Use photo, studio, golden or neon lighting.")
            }
            inputs.merge(values) { _, value in value }
        }
        if let weather = request["weather"] {
            let values: [String: Any]
            switch weather as? String {
            case "clear": values = [:]
            case "snow": values = ["snow":0.89, "snowCover":0.67, "mistHeight":0.75, "mistDensity":0.088,
                                   "fogColor":"#b2bfdf", "fogDensity":0.017, "windX":0.43, "windZ":0.12]
            case "rain": values = ["rain":0.95, "wetness":0.92, "mistHeight":0.21, "mistDensity":0.044,
                                   "fogColor":"#203356", "fogDensity":0.058, "windX":-1.62, "windZ":0.48]
            case "mist": values = ["mistDensity":0.16, "mistHeight":1.3, "windX":0.15, "fogColor":"#c6c9d3"]
            default: throw Problem("Use clear, snow, rain or mist weather.")
            }
            for key in ["snow","rain","wetness","snowCover","mistDensity","fogDensity"] { inputs[key] = 0 }
            inputs.merge(values) { _, value in value }
        }
        // A preset promises a change to the visible scene. Keep existing drivers
        // intact and explain how to edit them instead of changing hidden literals.
        if !inputs.isEmpty, let node = store.document.graph.viewNode(layer: view) {
            let graph = store.document.graph
            let conflicts = inputs.keys.sorted().compactMap { key -> String? in
                let port = PortRef(node: node.id, port: SceneUse.portID(key))
                guard let driver = graph.connection(into: port)?.from else { return nil }
                return "\(key) from \(Self.short(driver.node)).\(driver.port)"
            }
            if !conflicts.isEmpty {
                throw Problem("Preset would change cabled inputs. Edit or disconnect these drivers first: " + conflicts.joined(separator: ", "))
            }
        }
        guard let overrides = (request["inputs"] ?? [:]) as? [String: Any] else { throw Problem("inputs must be an object.") }
        inputs.merge(overrides) { _, value in value }
        result["inputs"] = inputs

        if request["generate"] != nil || request["geometry"] != nil || request["materials"] != nil {
            guard let generators = (request["generate"] ?? []) as? [[String: Any]], generators.count <= 32,
                  !generators.isEmpty || request["geometry"] != nil || request["materials"] != nil,
                  let objects = (request["objects"] ?? []) as? [[String: Any]] else {
                throw Problem("Use a list of 1–32 generators and an optional list of objects.")
            }
            var expanded = try request["geometry"].map(geometry) ?? []
            if let raw = request["materials"] {
                guard let choices = raw as? [String: String], (1...32).contains(choices.count) else {
                    throw Problem("materials maps 1–32 new names to finish presets.")
                }
                for (name, preset) in choices.sorted(by: { $0.key < $1.key }) {
                    var material: [String: Any] = ["shape":"material", "name":name]
                    switch preset {
                    case "aluminum":
                        material["surfaceFinish"] = SceneObject.Finish.aluminum.rawValue
                        material["scratches"] = 0.18
                        material["edgeWear"] = 0.12
                    case "glass":
                        material["surfaceFinish"] = SceneObject.Finish.glass.rawValue
                        material["color"] = "#dff5ff"
                    case "carbon":
                        material["surfaceFinish"] = SceneObject.Finish.carbon.rawValue
                        material["color"] = "#353840"
                    case "wax":
                        material["color"] = "#ffedce"
                        material["subsurface"] = 0.55
                        material["scatterColor"] = "#ff9960"
                    default: throw Problem("Choose aluminum, glass, carbon or wax for \(name).")
                    }
                    expanded.append(material)
                }
            }
            for generator in generators {
                expanded += try generate(generator)
                guard expanded.count <= Self.mostSceneObjects else { throw Problem("Too many generated objects.") }
            }
            // Never let a generated name quietly replace a person's existing work.
            var names = Set(scene.objects.map { $0.name.lowercased() })
            let ids = Set(scene.objects.map(\.id))
            for item in expanded {
                guard let name = (item["name"] as? String)?.trimmingCharacters(in: .whitespaces), !name.isEmpty,
                      !ids.contains(name), names.insert(name.lowercased()).inserted else {
                    throw Problem("Generated name already in use. Give the generator a different name.")
                }
            }
            result["objects"] = expanded + objects
        }
        if let script = request["mesh"] {
            guard let objects = (result["objects"] ?? []) as? [[String: Any]] else { throw Problem("Expected objects array.") }
            result["objects"] = try meshObjects(script, scene: scene) + objects
        }
        return result
    }

    private func generate(_ spec: [String: Any]) throws -> [[String: Any]] {
        guard let name = (spec["name"] as? String)?.trimmingCharacters(in: .whitespaces), !name.isEmpty,
              let kind = spec["kind"] as? String, let seed = Self.whole(spec["seed"] ?? 1),
              let fields = (spec["fields"] ?? [:]) as? [String: Any],
              Set(["id","shape","name"]).isDisjoint(with: fields.keys) else {
            throw Problem("A generator needs name, kind, optional numeric seed and object fields.")
        }
        func dimension(_ key: String, _ fallback: Double) throws -> Double {
            guard let n = Self.number(spec[key] ?? fallback), n > 0 else { throw Problem("Invalid \(key) for \(name).") }
            return n
        }
        let width = try dimension("width", 12), depth = try dimension("depth", 12)
        let height = try dimension("height", 3)
        var object: [String: Any] = ["name": name, "scaleX": width, "scaleZ": depth]
        switch kind {
        case "terrain":
            object.merge(["shape":"plane", "relief":height, "color":"#727c65", "roughness":0.9,
                          "heightMap":try reliefMap(seed)]) { _, value in value }
        case "water":
            object.merge(["shape":"ocean", "seed":seed, "color":"#256579", "wavelength":2.5,
                          "waveHeight":0.23, "roughness":0.18]) { _, value in value }
        case "scatter", "forest":
            let count = try dimension("count", 180)
            guard count.rounded() == count, count <= Double(SceneObject.mostParticles) else {
                throw Problem("Scatter count must be an integer from 1 to \(SceneObject.mostParticles).")
            }
            object = ["name":name, "shape":"particles", "placement":"Surface", "seed":seed,
                      "count":count, "spreadX":width, "spreadZ":depth, "size":0.75]
            if kind == "forest", fields["model"] == nil, fields["particle"] == nil {
                guard let url = Bundle.module.url(forResource: "Spruce", withExtension: "obj") else {
                    throw Problem("The forest mesh is unavailable.")
                }
                object["model"] = store.addAsset(try Data(contentsOf: url), named: "Spruce.obj")
                object["size"] = 1.6
                object["sway"] = 0.04
                object["color"] = "#153346"
            }
            if let terrain = spec["terrainSeed"] {
                guard let seed = Self.whole(terrain) else { throw Problem("Use the terrain's seed for terrainSeed.") }
                object["heightMap"] = try reliefMap(seed)
                object["relief"] = height
            }
        case "city":
            let count = try dimension("count", 36)
            guard count.rounded() == count, count < Double(Self.mostSceneObjects) else { throw Problem("Invalid city count.") }
            let columns = ceil(sqrt(count)), rows = ceil(count / columns)
            var random = SceneRandom(seed)
            var blocks: [[String: Any]] = [["name":name, "shape":"group"]]
            for index in 0..<count.whole {
                let h = height * (0.15 + 0.85 * random.next())
                let x = Double(index).truncatingRemainder(dividingBy: columns)
                let z = floor(Double(index) / columns)
                var block: [String: Any] = ["shape":"box", "color":"#516174", "roughness":0.34,
                    "x":width * ((x+0.5)/columns - 0.5), "z":depth * ((z+0.5)/rows - 0.5),
                    "y":h/2, "scaleX":width * 0.74/columns, "scaleY":h, "scaleZ":depth * 0.76/rows]
                if fields["material"] != nil {
                    block["color"] = nil
                    block["roughness"] = nil
                }
                block.merge(fields) { _, value in value }
                block["name"] = "\(name) \(index+1)"
                block["parent"] = name
                blocks.append(block)
            }
            return blocks
        default: throw Problem("Generate terrain, forest, scatter, city or water.")
        }
        if fields["material"] != nil || fields["model"] != nil {
            object["color"] = nil
            object["roughness"] = nil
        }
        object.merge(fields) { _, value in value }
        return [object]
    }

    /// A bounded height field shared by a terrain and its scatter. Save the actual
    /// samples with the prototype so playback never has to run a generator.
    private func reliefMap(_ seed: Int) throws -> String {
        let png = try preparation?.maps[seed]?.get() ?? Self.heightPNG(seed)
        return store.addAsset(png, named: "Terrain-\(seed).png")
    }

    nonisolated static func heightPNG(_ seed: Int) throws -> Data {
        let side = 192
        var random = SceneRandom(seed)
        var samples = [Double](repeating: 0, count: side * side)
        for cells in [3, 6, 12, 24, 48] {
            let stride = cells + 1
            let grid = (0..<(stride * stride)).map { _ in random.next() }
            func axis(_ i: Int) -> (Int, Double) {
                let u = Double(i * cells) / Double(side)
                let t = u - floor(u)
                return (floor(u).whole, t*t*(3-2*t))
            }
            let coords = (0..<side).map(axis)
            for (j,(y,v)) in coords.enumerated() {
                for (i,(x,u)) in coords.enumerated() {
                    let a = y * stride + x, b = a + stride
                    let top = grid[a] + (grid[a+1] - grid[a]) * u
                    let bottom = grid[b] + (grid[b+1] - grid[b]) * u
                    samples[j*side+i] += (top + (bottom-top)*v) * 1.5 / Double(cells)
                }
            }
        }
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side,
            bitsPerSample: 8, samplesPerPixel: 1, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceWhite,
            bytesPerRow: side, bitsPerPixel: 8), let bytes = bitmap.bitmapData else { throw Problem("Could not allocate terrain.") }
        for i in samples.indices { bytes[i] = UInt8(clamping: (samples[i] * 255).whole) }
        guard let png = bitmap.representation(using: .png, properties: [:]) else { throw Problem("Could not save terrain.") }
        return png
    }
}

nonisolated private struct SceneRandom {
    var state: UInt64
    init(_ seed: Int) { state = UInt64(bitPattern: Int64(seed)) }
    mutating func next() -> Double {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Double(state >> 32) / 4294967296
    }
}
