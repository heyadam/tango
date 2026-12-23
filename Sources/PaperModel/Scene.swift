#if os(WASI)
import FoundationEssentials
import WASILibc
#else
import Foundation
#endif

/// One input of a scene or of an object in it: a number, a color, a switch or a choice.
/// The same list says what is stored, what the Inspector shows and which ports the view's
/// patch has.
public struct SceneInput: Sendable, Hashable, Identifiable {
    /// The key a value is stored under, and the end of the port's id.
    public var id: String
    public var name: String
    public var type: PortType
    public var defaultValue: Value
    public var options: [String]

    public init(_ id: String, _ name: String, _ defaultValue: Value, options: [String] = []) {
        self.id = id
        self.name = name
        self.type = defaultValue.type
        self.defaultValue = defaultValue
        self.options = options
    }
}

/// One thing in a scene: a shape, or a model from the document's assets, with where it
/// stands and what it is made of.
public struct SceneObject: Codable, Hashable, Sendable, Identifiable {
    public enum Shape: String, Codable, Sendable, CaseIterable {
        case box, roundedBox, sphere, cylinder, cone, capsule, torus, plane
        /// A model file among the document's assets, named by `SceneObject.model`.
        case model
        /// An emitter: many copies of a shape (its `particle` input) or of a model file,
        /// spread through a box and moving through it with time.
        case particles
        /// A cloud of vapor filling its box: a cumulus shape worn away by noise, drawn by
        /// marching rays through it, lit through its depth.
        case cloud
        /// A displaced water surface, with whitecaps and spray driven by its Time input.
        case ocean
        /// A point or spot source. It lights other objects without drawing a bulb.
        case light
        /// Non-drawing objects with ordinary patchable inputs.
        case group, material

        public var displayName: String {
            switch self {
            case .box: "Box"
            case .roundedBox: "Rounded Box"
            case .sphere: "Sphere"
            case .cylinder: "Cylinder"
            case .cone: "Cone"
            case .capsule: "Capsule"
            case .torus: "Torus"
            case .plane: "Plane"
            case .model: "Model"
            case .particles: "Particles"
            case .cloud: "Cloud"
            case .ocean: "Ocean"
            case .light: "Light"
            case .group: "Group"
            case .material: "Material"
            }
        }

        /// The shapes made in code, which need no file.
        public static let builtIn: [Shape] = allCases.filter { $0 != .model }
        /// What a particle can be: a shape made in code.
        public static let particleShapes: [Shape] = builtIn.filter { $0 != .particles && $0 != .cloud && $0 != .ocean && $0 != .light && $0 != .group && $0 != .material }

        public init?(named name: String) {
            let wanted = name.lowercased().filter { $0.isLetter }
            guard let found = Shape.allCases.first(where: {
                $0.rawValue.lowercased() == wanted || $0.displayName.lowercased().filter(\.isLetter) == wanted
            }) else { return nil }
            self = found
        }
    }

    /// Short and never changed: the object's ports are named after it, so a cable survives
    /// the object being renamed. It holds only letters and digits.
    public var id: String
    public var name: String
    public var shape: Shape
    /// For a model: the name of the asset it is read from.
    public var model: String?
    /// Stable references within this scene. A group owns local coordinates, a
    /// material supplies defaults overridden by any stored or cabled input.
    public var parentID: String?
    public var materialID: String?
    /// Stored values by input id (`SceneObject.inputs`); one that is not here has its default.
    public var values: [String: Value]

    public init(id: String = SceneObject.newID(), name: String? = nil, shape: Shape, model: String? = nil, parentID: String? = nil, materialID: String? = nil, values: [String: Value] = [:]) {
        self.id = id
        self.name = name ?? shape.displayName
        self.shape = shape
        self.model = model
        self.parentID = parentID
        self.materialID = materialID
        self.values = values
    }

    public static func newID() -> String {
        String(UUID().uuidString.filter { $0.isLetter || $0.isNumber }.prefix(8)).lowercased()
    }

    /// Defaults for a finish stay sparse. Switching back to Standard restores
    /// the original material, and an individual override always wins.
    public enum Finish: String, CaseIterable, Sendable {
        case standard = "Standard"
        case aluminum = "Brushed Aluminum"
        case glass = "Frosted Glass"
        case carbon = "Carbon Fiber"

        func preset(_ key: String) -> Double? {
            switch (self, key) {
            case (.aluminum, "metalness"): 0.96
            case (.aluminum, "roughness"): 0.31
            case (.aluminum, "anisotropy"): -0.88
            case (.glass, "transmission"): 0.84
            case (.glass, "roughness"): 0.46
            case (.carbon, "roughness"): 0.37
            case (.carbon, "clearcoat"): 0.72
            case (.carbon, "coatRoughness"): 0.18
            default: nil
            }
        }
    }

    public var finish: Finish {
        guard case let .text(name) = values["surfaceFinish"] else { return .standard }
        return Finish(rawValue: name) ?? .standard
    }

    public static let finishInputs: [SceneInput] = [
        SceneInput("surfaceFinish", "Finish", .text(Finish.standard.rawValue), options: Finish.allCases.map(\.rawValue)),
        SceneInput("surfaceGrain", "Surface Grain", .number(0)),
        SceneInput("detailScale", "Detail Scale", .number(1)),
        SceneInput("scratches", "Scratches", .number(0)),
        SceneInput("fingerprints", "Fingerprints", .number(0)),
        SceneInput("edgeWear", "Edge Wear", .number(0)),
        SceneInput("subsurface", "Subsurface Scattering", .number(0)),
        SceneInput("scatterColor", "Scatter Color", .color(.white)),
        SceneInput("thickness", "Optical Thickness", .number(1)),
    ]

    /// What every object has. Distances are in the scene's units (a shape is one unit
    /// across), angles in degrees, y is up.
    public static let inputs: [SceneInput] = [
        SceneInput("x", "X", .number(0)),
        SceneInput("y", "Y", .number(0)),
        SceneInput("z", "Z", .number(0)),
        SceneInput("rotationX", "Rotation X", .number(0)),
        SceneInput("rotationY", "Rotation Y", .number(0)),
        SceneInput("rotationZ", "Rotation Z", .number(0)),
        SceneInput("scale", "Scale", .number(1)),
        // Each follows Scale until it is set: a ball squashed into a lens, a stretched drop.
        SceneInput("scaleX", "Scale X", .number(1)),
        SceneInput("scaleY", "Scale Y", .number(1)),
        SceneInput("scaleZ", "Scale Z", .number(1)),
        SceneInput("color", "Color", .color(ColorValue(white: 0.8))),
        SceneInput("metalness", "Metalness", .number(0)),
        SceneInput("roughness", "Roughness", .number(0.45)),
        SceneInput("clearcoat", "Clearcoat", .number(0)),
        SceneInput("coatRoughness", "Coat Roughness", .number(0.12)),
        SceneInput("sheen", "Sheen", .number(0)),
        SceneInput("anisotropy", "Anisotropy", .number(0)),
        SceneInput("visible", "Visible", .bool(true)),
        SceneInput("pickable", "Pickable", .bool(true)),
        // Light of its own, added to what it reflects before the picture is toned: a lamp,
        // the sun, lightning. With the scene's Bloom it glows, and it lights what is near.
        // How much of it there is, and how much light passes through what there is, bent
        // as it enters by the index of refraction: glass, water.
        SceneInput("opacity", "Opacity", .number(1)),
        SceneInput("transmission", "Transmission", .number(0)),
        SceneInput("ior", "Index of Refraction", .number(1.45)),
        // Vapor rather than a surface: light wraps round it and glows through its rim when
        // it comes from behind, and its edge thins out, unevenly: clouds, smoke, foam.
        SceneInput("softness", "Softness", .number(0)),
        SceneInput("emission", "Emission", .number(0)),
        SceneInput("emissionColor", "Emission Color", .color(ColorValue(white: 0.8))),
        SceneInput("lightSpill", "Light Spill", .number(1)),
    ] + finishInputs + textureInputs + modelInputs + particleInputs + cloudInputs + oceanInputs + lightInputs + reliefInputs

    public static let textureInputs: [SceneInput] = [
        // A material's maps: a Poly Haven texture (`polyhaven:<id>@1k`) or the name of a
        // picture among the document's assets (its color only). Each map gives way to the
        // input it stands for once that is stored or cabled; a stored Color tints the map.
        SceneInput("texture", "Texture", .text("")),
        // How many times the texture repeats across the shape.
        SceneInput("textureScale", "Texture Scale", .number(1)),
        SceneInput("textureScaleY", "Texture Scale Y", .number(1)),
        SceneInput("textureOffsetX", "Texture Offset X", .number(0)),
        SceneInput("textureOffsetY", "Texture Offset Y", .number(0)),
        SceneInput("normalMap", "Normal Map", .text("")),
        SceneInput("normalStrength", "Normal Strength", .number(1)),
        SceneInput("armMap", "ARM Map", .text("")),
        SceneInput("emissionMap", "Emission Map", .text("")),
        SceneInput("alphaCutoff", "Alpha Cutoff", .number(0)),
    ]

    /// Linear red-channel displacement. Surface scatter matches the plane's height field.
    public static let reliefInputs: [SceneInput] = [
        SceneInput("heightMap", "Height Map", .text("")),
        SceneInput("relief", "Relief", .number(1)),
    ]

    public static let lightInputs: [SceneInput] = [
        SceneInput("intensity", "Intensity", .number(6)),
        SceneInput("range", "Range", .number(5)),
        SceneInput("beamAngle", "Beam Angle", .number(360)),
        SceneInput("aimYaw", "Aim Yaw", .number(0)),
        SceneInput("aimPitch", "Aim Pitch", .number(-60)),
        SceneInput("haze", "Haze", .number(0)),
        SceneInput("lightRadius", "Source Radius", .number(0)),
        SceneInput("castsShadow", "Cast Shadows", .bool(false)),
    ]

    /// What only a model or an emitter of models has: the model a cable can bring, a Poly
    /// Haven model (`polyhaven:<id>@1k`) or an asset's name. Empty is the file chosen in
    /// the Inspector (`SceneObject.model`).
    public static let modelInputs: [SceneInput] = [
        SceneInput("model", "Model", .text("")),
        SceneInput("animationProgress", "Animation Progress", .number(0)),
        SceneInput("animationSecond", "Second Pose", .number(0)),
        SceneInput("animationBlend", "Pose Blend", .number(0)),
    ]

    /// What only an emitter has. Each copy is placed by a hash of its number in a box
    /// `spread` across (the object's own space, so x, y, z, its turn and scale move and size
    /// the whole box), moves at `velocity` units a second, so that at `time` it is somewhere
    /// else in the box, wrapping round, and shrinks away near where it enters and leaves.
    /// The picture is a function of these alone: cable a Time patch into `time`.
    public static let particleInputs: [SceneInput] = [
        SceneInput("placement", "Placement", .text("Volume"), options: ["Volume", "Surface", "Billboard"]),
        SceneInput("scatterMask", "Scatter Mask", .text("")),
        SceneInput("particle", "Particle", .text("Sphere"), options: Shape.particleShapes.map(\.displayName)),
        SceneInput("count", "Count", .number(300)),
        SceneInput("time", "Time", .number(0)),
        SceneInput("spreadX", "Spread X", .number(2)),
        SceneInput("spreadY", "Spread Y", .number(2)),
        SceneInput("spreadZ", "Spread Z", .number(1)),
        SceneInput("velocityX", "Velocity X", .number(0)),
        SceneInput("velocityY", "Velocity Y", .number(-1)),
        SceneInput("velocityZ", "Velocity Z", .number(0)),
        SceneInput("size", "Size", .number(0.05)),
        SceneInput("sizeRange", "Size Range", .number(0.5)),
        SceneInput("stretch", "Stretch", .number(1)),
        SceneInput("sway", "Sway", .number(0)),
        SceneInput("seed", "Seed", .number(0)),
    ]

    /// What only a cloud has (with `seed`, which picks another cloud of the same kind).
    /// Its box is the object's size: `scaleX`, `scaleY`, `scaleZ`.
    public static let cloudInputs: [SceneInput] = [
        // How thick the vapor is: how much light it stops.
        SceneInput("density", "Density", .number(1)),
        // How much of the box it fills, from a few puffs to a heavy mass.
        SceneInput("coverage", "Coverage", .number(0.5)),
        // How much its edge is worn into billows and wisps.
        SceneInput("fluffiness", "Fluffiness", .number(0.6)),
        // Moves the noise through it: cable a slow clock to make it billow.
        SceneInput("drift", "Drift", .number(0)),
    ]

    /// The horizontal extent comes from Scale X/Z. Wave lengths and heights are in
    /// scene units. Time and Seed are shared with emitters.
    public static let oceanInputs: [SceneInput] = [
        SceneInput("waveHeight", "Wave Height", .number(0.08)),
        SceneInput("wavelength", "Wavelength", .number(0.55)),
        SceneInput("windDirection", "Wind Direction", .number(20)),
        SceneInput("choppiness", "Choppiness", .number(0.85)),
        SceneInput("foam", "Foam", .number(0.75)),
        SceneInput("spray", "Spray", .number(0.5)),
    ]

    /// The most copies an emitter draws.
    public static let mostParticles = 20_000

    public static let materialKeys: Set<String> = Set((textureInputs + finishInputs).map(\.id)).union([
        "color", "metalness", "roughness", "clearcoat", "coatRoughness", "sheen", "anisotropy", "opacity", "transmission", "ior", "softness",
        "emission", "emissionColor", "lightSpill",
    ])

    public var takesMaterial: Bool {
        ![Shape.group, .material, .light, .cloud, .ocean].contains(shape)
    }

    /// The inputs that mean something for an object of this shape: an emitter's own only
    /// for an emitter.
    private static let shapeInputs = Dictionary(uniqueKeysWithValues: Shape.allCases.map { ($0, makeInputs(for: $0)) })

    public static func inputs(for shape: Shape) -> [SceneInput] { shapeInputs[shape] ?? [] }

    private static func makeInputs(for shape: Shape) -> [SceneInput] {
        if shape == .material { return inputs.filter { materialKeys.contains($0.id) } }
        if shape == .group {
            let keys: Set<String> = ["x", "y", "z", "rotationX", "rotationY", "rotationZ", "scale", "visible"]
            return inputs.filter { keys.contains($0.id) }
        }
        if shape == .light {
            let shared: Set<String> = ["x", "y", "z", "visible", "color"]
            return inputs.filter { shared.contains($0.id) } + lightInputs
        }
        if shape == .ocean {
            let shared: Set<String> = ["x", "y", "z", "rotationX", "rotationY", "rotationZ", "scale", "scaleX", "scaleY", "scaleZ",
                                       "color", "roughness", "visible", "pickable", "time", "seed"]
            return inputs.filter { shared.contains($0.id) } + oceanInputs
        }
        let own: [SceneInput] = switch shape {
        case .model: modelInputs + reliefInputs
        case .particles: particleInputs + modelInputs + reliefInputs
        case .plane, .sphere: reliefInputs
        case .cloud: cloudInputs + particleInputs.filter { $0.id == "seed" }
        default: []
        }
        var others = Set((modelInputs + particleInputs + cloudInputs + oceanInputs + lightInputs + reliefInputs).map(\.id)).subtracting(own.map(\.id))
        // Vapor has no surface to cover.
        if shape == .cloud { others.formUnion((textureInputs + finishInputs).map(\.id)) }
        if shape == .cloud || shape == .particles { others.formUnion(["lightSpill", "pickable"]) }
        return inputs.filter { !others.contains($0.id) }
    }

    private static let inputsByID = Dictionary(uniqueKeysWithValues: inputs.map { ($0.id, $0) })

    public static func input(_ id: String) -> SceneInput? { inputsByID[id] }

    /// Inputs that take another's value until they are stored themselves, as a side of a
    /// stack's padding follows its horizontal or vertical padding.
    public static let follows: [String: String] = [
        "emissionColor": "color", "textureScaleY": "textureScale",
        "scaleX": "scale", "scaleY": "scale", "scaleZ": "scale",
    ]

    public func value(_ input: String) -> Value {
        if let stored = values[input] { return stored }
        if let leader = SceneObject.follows[input] { return value(leader) }
        if input == "relief", shape == .sphere || shape == .model { return .number(0.05) }
        if values["surfaceFinish"] != nil, let preset = finish.preset(input) { return .number(preset) }
        if shape == .ocean && input == "color" { return .color(ColorValue(red: 0.09, green: 0.37, blue: 0.45)) }
        return SceneObject.input(input)?.defaultValue ?? .number(0)
    }

    public func number(_ input: String) -> Double { value(input).numberValue }

    /// The model it shows: the one its Model input brings, else the file chosen for it.
    public var modelName: String? {
        let cabled = value("model").textValue.trimmingCharacters(in: .whitespaces)
        if !cabled.isEmpty { return cabled }
        return model.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// The texture it is covered with, or nil.
    public var textureName: String? {
        let name = value("texture").textValue.trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : name
    }

    /// Whether an input is stored (or cabled, at run time): a map gives way to it.
    public func isSet(_ input: String) -> Bool { values[input] != nil }

    private enum CodingKeys: String, CodingKey { case id, name, shape, model, parentID, materialID, values }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? "Object"
        // A shape from a newer app is shown as a box rather than refusing the document.
        shape = (try? container.decode(Shape.self, forKey: .shape)) ?? .box
        model = try container.decodeIfPresent(String.self, forKey: .model)
        parentID = try container.decodeIfPresent(String.self, forKey: .parentID)
        materialID = try container.decodeIfPresent(String.self, forKey: .materialID)
        values = try container.decodeIfPresent([String: Value].self, forKey: .values) ?? [:]
    }
}

/// What makes a view a scene view: things in three dimensions, a camera that looks at
/// them and the light they stand in. The scene is drawn under the views inside the view,
/// over its fill. Like a shader's inputs, everything here is an input on the view's patch.
public struct SceneUse: Codable, Hashable, Sendable {
    /// Camera bookmarks live with the scene. They have no ports and never override a cable.
    public struct Shot: Codable, Hashable, Sendable, Identifiable {
        public var id: UUID
        public var name: String
        public var values: [String: Value]
        public init(name: String, scene: SceneUse) {
            id = UUID()
            self.name = name
            values = Dictionary(uniqueKeysWithValues: SceneUse.cameraKeys.map { ($0, scene.value($0)) })
        }
    }
    public static let cameraKeys = Set(inputs.map(\.id).filter {
        $0.hasPrefix("camera") || ["fieldOfView", "aperture", "focusDistance"].contains($0)
    })
    public var shots: [Shot]?
    public var objects: [SceneObject]
    /// Stored values of the scene's own inputs (`SceneUse.inputs`), by id.
    public var values: [String: Value]

    public init(objects: [SceneObject] = [], values: [String: Value] = [:]) {
        self.objects = objects
        self.values = values
    }

    public static let environments = ["Studio", "Daylight", "Sunset", "Night", "Softbox", "Alpenglow"]

    /// The camera turns round its target: yaw round the vertical, pitch above
    /// the horizon, at a distance. The light is a direction, given the same way.
    public static let inputs: [SceneInput] = [
        SceneInput("cameraOrthographic", "Orthographic", .bool(false)),
        SceneInput("cameraYaw", "Camera Yaw", .number(0)),
        SceneInput("cameraPitch", "Camera Pitch", .number(12)),
        SceneInput("cameraDistance", "Camera Distance", .number(3)),
        SceneInput("cameraTargetX", "Camera Target X", .number(0)),
        SceneInput("cameraTargetY", "Camera Target Y", .number(0)),
        SceneInput("cameraTargetZ", "Camera Target Z", .number(0)),
        // Zero focus distance tracks the orbit target. Zero aperture keeps everything sharp.
        SceneInput("focusDistance", "Focus Distance", .number(0)),
        SceneInput("aperture", "Aperture", .number(0)),
        SceneInput("fieldOfView", "Field of View", .number(35)),
        SceneInput("lightYaw", "Light Yaw", .number(35)),
        SceneInput("shadowSpan", "Shadow Span", .number(0)),
        SceneInput("sunShafts", "Sun Shafts", .number(0)),
        SceneInput("lightSoftness", "Light Softness", .number(0.045)),
        SceneInput("lightPitch", "Light Pitch", .number(50)),
        SceneInput("lightIntensity", "Light Intensity", .number(3)),
        SceneInput("lightColor", "Light Color", .color(.white)),
        // One of the presets, a Poly Haven HDRI (`polyhaven:<id>@1k`) or an `.hdr` asset.
        SceneInput("environment", "Environment", .text("Studio"), options: environments),
        // The HDRI turned round the vertical, in degrees, and how brightly it lights.
        SceneInput("environmentRotation", "Environment Rotation", .number(0)),
        SceneInput("environmentIntensity", "Environment Intensity", .number(1)),
        // The surroundings drawn behind the objects, filling the view, rather than clear.
        SceneInput("backdrop", "Backdrop", .bool(false)),
        SceneInput("fogDensity", "Fog Density", .number(0)),
        SceneInput("fogStart", "Fog Start", .number(0)),
        SceneInput("fogColor", "Fog Color", .color(ColorValue(white: 0.7))),
        // The graph supplies elapsed seconds so a stopped clock freezes the entire volume.
        SceneInput("weatherTime", "Weather Time", .number(0)),
        SceneInput("rain", "Rain", .number(0)),
        SceneInput("snow", "Snow", .number(0)),
        SceneInput("windX", "Wind X", .number(0)),
        SceneInput("windZ", "Wind Z", .number(0)),
        SceneInput("wetness", "Wetness", .number(0)),
        SceneInput("snowCover", "Snow Cover", .number(0)),
        SceneInput("mistHeight", "Mist Height", .number(0)),
        SceneInput("mistDensity", "Mist Density", .number(0)),
        SceneInput("temporal", "Temporal Preview", .text("Off"), options: ["Off", "MetalFX AA", "MetalFX Upscale", "MetalFX Performance"]),
        SceneInput("exposure", "Exposure", .number(1)),
        SceneInput("rayTracing", "Ray Tracing", .bool(true)),
        SceneInput("rayQuality", "Ray Quality", .text("Full"), options: ["Full", "Interactive", "Reflections", "Automatic"]),
        // How much of what is brighter than white spills round it as a glow.
        SceneInput("bloom", "Bloom", .number(0)),
        SceneInput("bloomThreshold", "Bloom Threshold", .number(1)),
        SceneInput("saturation", "Saturation", .number(1)),
        SceneInput("contrast", "Contrast", .number(1)),
        SceneInput("vignette", "Vignette", .number(0)),
        SceneInput("toneMap", "Tone Mapping", .text("ACES"), options: ["ACES", "Reinhard", "Linear"]),
        SceneInput("edgeSmoothing", "Edge Smoothing", .number(0)),
        SceneInput("bounceLight", "Bounce Light", .number(0)),
        SceneInput("refineStill", "Refine Still", .bool(false)),
        SceneInput("contactShade", "Contact Shade", .number(0)),
    ]

    private static let inputsByID = Dictionary(uniqueKeysWithValues: inputs.map { ($0.id, $0) })

    public static func input(_ id: String) -> SceneInput? { inputsByID[id] }

    public func value(_ input: String) -> Value {
        values[input] ?? SceneUse.input(input)?.defaultValue ?? .number(0)
    }

    public func number(_ input: String) -> Double { value(input).numberValue }

    public func object(_ id: String) -> SceneObject? { objects.first { $0.id == id } }

    /// The environment when it is not one of the presets: a Poly Haven HDRI or an asset.
    public var environmentFile: String? {
        let name = value("environment").textValue.trimmingCharacters(in: .whitespaces)
        return name.isEmpty || SceneUse.environments.contains(name) ? nil : name
    }

    /// The object called `name`, or with that id.
    public func object(named name: String) -> SceneObject? {
        objects.first { $0.name == name } ?? objects.first { $0.id == name }
            ?? objects.first { $0.name.lowercased() == name.lowercased() }
    }

    /// Resolve after cables arrive, preserving the distinction between an
    /// absent input (use model data) and an explicit override.
    public func applyingMaterials() -> SceneUse {
        guard objects.contains(where: { $0.materialID != nil }) else { return self }
        var palette: [String: [String: Value]] = [:]
        for item in objects where item.shape == .material {
            palette[item.id] = item.values.filter { SceneObject.materialKeys.contains($0.key) }
        }
        var copy = self
        for i in objects.indices {
            if let id = objects[i].materialID, let defaults = palette[id], objects[i].takesMaterial {
                copy.objects[i].values.merge(defaults) { local, _ in local }
            }
        }
        return copy
    }

    /// IDs under this group, also safe for unnormalized input.
    public func descendants(of id: String) -> Set<String> {
        var children: [String: [String]] = [:]
        for object in objects {
            if let parent = object.parentID { children[parent, default: []].append(object.id) }
        }
        var result: Set<String> = [], stack = [id]
        while let next = stack.popLast() {
            if result.insert(next).inserted { stack += children[next] ?? [] }
        }
        result.remove(id)
        return result
    }

    // MARK: Ports

    /// A scene's inputs are ports on its view's patch, under this prefix.
    public static let portPrefix = "scene."

    /// The port of one of the scene's own inputs.
    public static func portID(_ input: String) -> String { portPrefix + input }

    /// The port of one input of one object.
    public static func portID(object: String, _ input: String) -> String { portPrefix + object + "." + input }

    /// What a port of a view's patch names in a scene; nil when it is not a scene's.
    public struct Key: Hashable, Sendable {
        /// nil for one of the scene's own inputs.
        public var object: String?
        public var input: String

        public init(object: String? = nil, input: String) {
            self.object = object
            self.input = input
        }

        public var port: String {
            object.map { SceneUse.portID(object: $0, input) } ?? SceneUse.portID(input)
        }
    }

    public static func key(port id: String) -> Key? {
        guard id.hasPrefix(portPrefix) else { return nil }
        let parts = id.dropFirst(portPrefix.count).split(separator: ".", omittingEmptySubsequences: false)
        switch parts.count {
        case 1: return Key(input: String(parts[0]))
        case 2: return Key(object: String(parts[0]), input: String(parts[1]))
        default: return nil
        }
    }

    /// What an input is: its name, type and default. nil when the scene has no such input.
    public func input(for key: Key) -> SceneInput? {
        guard let object = key.object else { return SceneUse.input(key.input) }
        return self.object(object) == nil ? nil : SceneObject.input(key.input)
    }

    public func value(for key: Key) -> Value? {
        guard let input = input(for: key) else { return nil }
        if let id = key.object, var object = object(id) {
            if let source = object.materialID.flatMap({ self.object($0) }), SceneObject.materialKeys.contains(input.id) {
                object.values.merge(source.values) { local, _ in local }
            }
            return object.value(input.id)
        }
        return value(input.id)
    }

    /// Stores a value, made to fit the input's type. One that does not fit, or names
    /// nothing here, changes nothing.
    public mutating func set(_ value: Value, for key: Key) {
        guard let input = input(for: key), let fitted = value.coerced(to: input.type), fitted.isFinite else { return }
        if let id = key.object {
            guard let index = objects.firstIndex(where: { $0.id == id }) else { return }
            objects[index].values[input.id] = fitted
        } else {
            values[input.id] = fitted
        }
    }

    /// The ports a new scene view's patch shows; the rest show once chosen or cabled.
    public static let presetPorts = [portID("cameraYaw"), portID("cameraPitch")]

    /// What the view's patch needs to know of the scene to have its ports: the objects.
    public var entries: [SceneEntry] { objects.map { SceneEntry(id: $0.id, name: $0.name, shape: $0.shape) } }

    /// Keeps what is stored as a file would read it back: a number that is not finite is
    /// dropped, an object's id holds only letters and digits and is its own.
    public mutating func settleStoredValues() {
        for (key, value) in values where !value.isFinite { values[key] = nil }
        if var saved = shots {
            var ids: Set<UUID> = []
            saved.removeAll { !ids.insert($0.id).inserted }
            for i in saved.indices {
                saved[i].values = saved[i].values.filter { Self.cameraKeys.contains($0.key) && $0.value.isFinite }
            }
            shots = saved.isEmpty ? nil : saved
        }
        var seen: Set<String> = []
        for index in objects.indices {
            for (key, value) in objects[index].values where !value.isFinite { objects[index].values[key] = nil }
            let id = objects[index].id
            if id.isEmpty || !id.allSatisfy({ $0.isLetter || $0.isNumber }) || seen.contains(id) {
                repeat { objects[index].id = SceneObject.newID() } while seen.contains(objects[index].id)
            }
            seen.insert(objects[index].id)
        }
        guard objects.contains(where: { $0.materialID != nil || $0.parentID != nil }) else { return }
        let indices = Dictionary(uniqueKeysWithValues: objects.indices.map { (objects[$0].id, $0) })
        for i in objects.indices {
            if let id = objects[i].materialID, !objects[i].takesMaterial || indices[id].map({ objects[$0].shape }) != .material {
                objects[i].materialID = nil
            }
            if let id = objects[i].parentID, objects[i].shape == .material || indices[id].map({ objects[$0].shape }) != .group {
                objects[i].parentID = nil
            }
        }
        // Break malformed cycles in document order without recursive descent.
        var done = Set<Int>()
        for i in objects.indices where !done.contains(i) {
            var path = Set<Int>(), cursor = i
            while !done.contains(cursor), let next = objects[cursor].parentID.flatMap({ indices[$0] }) {
                path.insert(cursor)
                if path.contains(next) { objects[cursor].parentID = nil; break }
                cursor = next
            }
            done.formUnion(path)
        }
    }

    /// What a new scene view starts with: one rounded box, turned a little so it reads as solid.
    public static var template: SceneUse {
        SceneUse(
            objects: [SceneObject(name: "Box", shape: .roundedBox, values: [
                "rotationY": .number(30), "color": .color(ColorValue(red: 0.35, green: 0.5, blue: 1)),
            ])]
        )
    }

    private enum CodingKeys: String, CodingKey { case objects, values, shots }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        shots = try container.decodeIfPresent([Shot].self, forKey: .shots)
        objects = try container.decodeIfPresent([SceneObject].self, forKey: .objects) ?? []
        values = try container.decodeIfPresent([String: Value].self, forKey: .values) ?? [:]
    }
}

/// An object of a scene as the view's patch knows it, so the patch's ports do not need the
/// layer. Mirrors `SceneUse.objects`, as `PatchNode.script` mirrors a shader's source.
public struct SceneEntry: Codable, Hashable, Sendable {
    public var id: String
    public var name: String

    /// Older nodes carry only a name until normalization refreshes the mirror.
    public var shape: SceneObject.Shape?

    public init(id: String, name: String, shape: SceneObject.Shape? = nil) {
        self.shape = shape
        self.id = id
        self.name = name
    }

    private enum CodingKeys: String, CodingKey { case id, name, shape }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        // A newer shape is unknown here too. Normalization copies the object's fallback.
        shape = try? container.decode(SceneObject.Shape.self, forKey: .shape)
    }
}
