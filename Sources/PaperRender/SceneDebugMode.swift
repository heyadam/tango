/// A presentation choice on a renderer. Never persisted in the scene.
public nonisolated enum SceneDebugMode: String, CaseIterable, Sendable, Identifiable {
    case normal, depth, normals, roughness, metalness, reflections, shadows, motion, history, overdraw, rayDensity

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .normal: "Normal rendering"
        case .depth: "Depth"
        case .normals: "World normals"
        case .roughness: "Roughness"
        case .metalness: "Metalness"
        case .reflections: "Reflections"
        case .shadows: "Shadow visibility"
        case .motion: "Motion vectors"
        case .history: "History rejection"
        case .overdraw: "Mesh overdraw (prototype)"
        case .rayDensity: "Ray density (prototype)"
        }
    }

    public var legend: String {
        switch self {
        case .normal: "Original scene"
        case .overdraw: "Mesh layers before depth testing · Black 0, blue 1, green 2, yellow 4, red 8+."
        case .rayDensity: "Nearest mesh ray queries · Black 0, blue 1, green 4, yellow 16, red 64+. Amber stripes mean unavailable."
        case .depth: "Solid depth · Near is white, far is black. Gray marks the camera target plane."
        case .normals: "Mesh normals · Red X, green Y, blue Z. Gray is zero."
        case .roughness: "Mesh surfaces · Smooth is black, rough is white."
        case .metalness: "Mesh surfaces · Dielectric is black, metal is white."
        case .reflections: "Mesh reflections · Environment and ray hits, before clearcoat."
        case .shadows: "Directional light · White passes, black is blocked."
        case .motion: "Camera reprojection · Red right, green down, gray still. Amber stripes mean unavailable."
        case .history: "Reactive mask · White favors this frame. Amber stripes mean unavailable."
        }
    }

    var inspectsTemporal: Bool { self == .motion || self == .history }

    var inspectsMesh: Bool {
        switch self {
        case .normals, .roughness, .metalness, .reflections, .shadows, .overdraw, .rayDensity: true
        default: false
        }
    }

    // Shared with the diagnostic shaders in Scene.metal and ScenePost.metal.
    var shaderID: Float {
        switch self {
        case .normal: 0
        case .depth: 1
        case .normals: 2
        case .roughness: 3
        case .metalness: 4
        case .reflections: 5
        case .shadows: 6
        case .motion: 7
        case .history: 8
        case .overdraw: 9
        case .rayDensity: 10
        }
    }
}
