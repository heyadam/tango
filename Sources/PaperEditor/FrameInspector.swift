import Foundation
import PaperEngine
import PaperHost
import PaperModel
import PaperRender
import SwiftUI

/// Freeze the viewport and resolved values too. A resize or a model arriving
/// after the click on Freeze must not change which object the picture selects.
@Observable final class FrameInspector {
    private let root: ResolvedLayer
    private let models: [String: SceneSpace.Model]
    private let assets: [String: Data]
    private let start, end: Point2
    let images: [SceneIntermediateImage]
    private(set) var picked: SceneMaterialInspection?
    private(set) var selection: CGPoint?
    private(set) var viewName = ""

    init(host: PrototypeHost, images: [SceneIntermediateImage]) {
        root = host.runtime.resolved
        models = host.renderer.sceneModels
        assets = host.assets
        start = host.screenPoint(.zero)
        end = host.screenPoint(CGPoint(x: host.layer.bounds.width, y: host.layer.bounds.height))
        self.images = images
    }

    func pick(_ unit: CGPoint) {
        selection = unit
        picked = nil
        viewName = ""
        let point = CGPoint(x: start.x + unit.x * (end.x - start.x), y: start.y + unit.y * (end.y - start.y))
        guard let (view, object) = hit(root, point: point), let scene = view.scene else { return }
        viewName = view.name
        picked = SceneMaterialInspection(scene: scene, object: object, assets: assets)
    }

    /// Use the editor's solid geometry hits, including objects which opt out of
    /// touch. Ignore non-scene artwork over the prototype.
    private func hit(_ layer: ResolvedLayer, point: CGPoint) -> (ResolvedLayer, SceneObject)? {
        let transform = layer.transformToParent
        guard layer.opacity > 0, abs(transform.a * transform.d - transform.b * transform.c) > 1e-12 else { return nil }
        let local = point.applying(transform.inverted())
        let inside = local.x >= 0 && local.y >= 0 && local.x <= layer.size.width && local.y <= layer.size.height
        if !inside && layer.clips { return nil }
        for child in layer.children.reversed() {
            if let found = hit(child, point: local) { return found }
        }
        guard inside, let scene = layer.scene,
              let hit = SceneSpace(scene.applyingMaterials()).pick(Point2(x: local.x, y: local.y),
                    size: layer.size, editing: true, models: models),
              let object = scene.object(hit.id) else { return nil }
        return (layer, object)
    }

    static func warnings(scenes: [GPUTiming.Scene], history: [Double]) -> [String] {
        var messages = scenes.compactMap { scene -> String? in
            guard let reason = scene.fallbackReason else { return nil }
            // Resting previews and deliberate raster-only views are expected.
            let issues = reason.components(separatedBy: ", ").filter {
                $0 != "Temporal preview inactive" && $0 != "Raster inspection"
            }
            guard !issues.isEmpty else { return nil }
            return "\(scene.name) — \(issues.joined(separator: ", "))"
        }
        let window = history.suffix(10)
        let misses = window.count { $0 > 1000.0 / 60.0 }
        if misses >= 3 {
            messages.append("GPU work exceeded the 60 Hz budget (16.67 ms) in \(misses) of the last \(window.count) timed renders.")
        }
        return messages
    }
}

struct FrameInspectorSections: View {
    let inspector: FrameInspector
    @State private var index = 0

    var body: some View {
        if let item = inspector.picked {
            Section(item.name.isEmpty ? item.id : item.name) {
                LabeledContent("Scene", value: inspector.viewName)
                LabeledContent("Object ID", value: item.id)
                LabeledContent("Shape", value: item.shape)
                if let material = item.material { LabeledContent("Material", value: material) }
                ForEach(Array(item.warnings.enumerated()), id: \.offset) { _, warning in
                    Label(warning, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
                if !item.textures.isEmpty { fields(item.textures) }
                if !item.inputs.isEmpty {
                    DisclosureGroup("Material inputs") { fields(item.inputs) }
                }
            }
            .textSelection(.enabled)
        }
        if !inspector.images.isEmpty {
            Section("Normal frame intermediates") {
                Picker("Stage", selection: $index) {
                    ForEach(inspector.images.indices, id: \.self) { i in
                        Text(inspector.images[i].name).tag(i)
                    }
                }
                if inspector.images.indices.contains(index) {
                    let image = inspector.images[index]
                    Image(decorative: image.image, scale: 1).resizable()
                        .scaledToFit().frame(maxHeight: 240)
                    Text("\(image.width)×\(image.height) · Linear light converted to sRGB. Highlights clip at white.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func fields(_ values: [String: String]) -> some View {
        ForEach(values.keys.sorted(), id: \.self) { key in
            LabeledContent(key, value: values[key] ?? "")
        }
    }
}
