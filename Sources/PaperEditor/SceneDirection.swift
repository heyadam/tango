import Foundation
import PaperModel

/// Turn-local guidance. A connected transport keeps its system prompt, so
/// changes of subject and follow-up requests travel with the user turn.
enum SceneDirection {
    case botanical, landscape, architecture, automotive, product, general

    private static func words(in text: String) -> Set<String> {
        let normalized = text.lowercased().replacingOccurrences(of: "3-d", with: "3d")
            .replacingOccurrences(of: "3‑d", with: "3d")
        return Set(normalized.split { !$0.isLetter && !$0.isNumber }.map(String.init))
    }

    static func detect(_ text: String, existing: Bool = false, selected: Bool = false) -> Self? {
        let words = words(in: text)
        func has(_ keys: String...) -> Bool { !words.isDisjoint(with: keys) }
        let meshGradient = has("mesh") && has("gradient", "gradients")
        let geometry = has("meshes", "usdz") || (has("mesh") && !meshGradient)
        let explicit = geometry || (has("3d") && has("scene", "model", "sculpture", "render",
            "world", "object", "environment", "diorama"))
        let ui = has("icon", "icons", "logo", "button", "buttons", "sidebar", "form", "font", "label",
            "list", "typography", "navbar", "toolbar", "controls", "slider", "toggle", "panel", "menu",
            "interface", "ui", "layout", "picker", "card", "badge", "text", "app")
        if !explicit && (ui || meshGradient || has("2d", "svg", "wallpaper")) { return nil }
        let subject = subject(words)
        let spatial = has("photorealistic", "photoreal", "render", "renders", "diorama", "sculpture")
            || (has("studio") && has("photography", "lighting", "shot", "black", "photo"))
            || (has("realistic", "cinematic") && has("lighting", "scene", "materials"))
        let known = existing || selected
        let followup = known && (has("lighting", "material", "materials", "reflection", "reflections", "roughness", "shadows",
            "tracing", "silhouette", "geometry", "texture", "textures", "realism", "photorealistic", "3d")
            || (has("camera") && has("move", "rotate", "zoom", "orbit", "pan", "pitch", "yaw", "distance", "angle"))
            || (subject != .general && has("fix", "make", "improve", "change", "more", "better"))
            || (selected && has("prettier", "better", "improve", "realistic", "darker", "brighter")))
        guard explicit || followup || has("3d", "usdz") || (spatial && (subject != .general || has("scene", "product", "model", "sculpture", "diorama"))) else { return nil }
        return subject
    }

    static func subject(in text: String) -> Self {
        subject(words(in: text))
    }

    private static func subject(_ words: Set<String>) -> Self {
        func has(_ keys: String...) -> Bool { !words.isDisjoint(with: keys) }
        if has("bonsai", "tree", "trees", "botanical", "trunk", "foliage", "plant", "flower", "branches") { return .botanical }
        if has("car", "coupe", "supercar", "automotive", "vehicle", "motorcycle") { return .automotive }
        if has("mountain", "mountains", "alpine", "clouds", "terrain", "landscape", "ocean", "rain", "valley", "cloudline") { return .landscape }
        if has("room", "architecture", "interior", "building", "gallery", "villa", "atrium") { return .architecture }
        if has("studio", "product", "watch", "bottle", "headphones", "camera", "ceramic", "jewelry", "keyboard") { return .product }
        return .general
    }

    static func direction(for text: String, forced: Bool, store: DocumentStore) -> Self? {
        let screen = store.document.screen
        let layers = screen.flattened.filter { $0.scene != nil }
        let selected = layers.first { store.selectedLayers.contains($0.id) }
        let only = layers.count == 1 ? layers.first : nil
        let focused = selected != nil || (only != nil && screen.children.count == 1)
        guard let intent = forced ? subject(in: text) : detect(text, existing: !layers.isEmpty, selected: focused) else {
            return nil
        }
        guard intent == .general, let layer = selected ?? only, let scene = layer.scene else { return intent }
        let names = [layer.name] + scene.objects.prefix(24).map(\.name)
        return subject(in: names.joined(separator: " "))
    }

    /// Adapt techniques from the examples without copying a document or
    /// forcing a preset onto a scene with a different visual brief.
    var technique: String {
        switch self {
        case .botanical:
            "Bonsai technique: design an asymmetric silhouette and visible gaps first. For wood, use sweep with thinning radii, changing curvature, flared roots and joined branch forks. Group foliage into unequal, overlapping pads with broken edges, sparse fine tips and visible branch structure. Vary leaf orientation, size and value with a stable seed. Preserve dark gaps and avoid stacks of solid green balls."
        case .landscape:
            "Cloudline and Breakwater techniques: separate foreground, middle distance and sky by scale, contrast and haze. Break the skyline with asymmetric ridges and use grazing light for relief. For weather changes check an intermediate time and the end, with parallax, evolving density and consistent light direction."
        case .architecture:
            "Ray Room technique: choose a human scale, ground the forms and frame depth with foreground edges. Keep verticals intentional. Use broad practical sources with local shadows, reflected light on nearby walls and a distant focal point."
        case .automotive:
            "Material Study technique for vehicles: settle wheelbase, tire contact and the roof silhouette before trim. Shape long continuous highlights across curved panels with a large source, clearcoat and contrasting rubber, glass and metal."
        case .product:
            "Material Study and Ray Room techniques: frame a clean silhouette, bevel manufactured edges and light each finish with broad reflections. Separate dielectric, brushed and glossy surfaces by physical response. Give the subject a believable support, contact shadow and restrained rim."
        case .general:
            "Establish a focal point with large shapes and negative space. Use medium forms to explain construction, then add fine geometry where it changes a silhouette, reflection or shadow."
        }
    }

    var note: String {
        "[3D art direction, subject to the brief. \(technique) Review a scene with preview:{\"scene\":\"Stage\",\"review\":true} using its actual name. Assess shape, composition, material separation, contact and lighting. Fix the largest visible defect, check the same hero view again, and stop when further edits lack a concrete benefit. Use inspect_material for suspect finishes and capture_debug_view for ambiguous shading. Profile only for performance questions.]"
    }
}
