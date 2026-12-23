import Foundation
import PaperEngine
import PaperModel
import PaperRender

extension AssistantToolbox {
    static let diagnosticNames = ["profile_scene", "capture_debug_view", "inspect_material", "compare_render_quality"]

    /// Resolve refs while the chat owns them. Only a value snapshot crosses
    /// the suspension point. No Viewer, undo history or live inputs are changed.
    func sceneDiagnostic(_ name: String, input: [String: Any], sceneID: LayerID?) throws -> AssistantToolResult {
        var package = store.package
        package.document = store.runtimeDocument
        let registry = store.runtimeRegistry
        let runtime = Runtime(document: package.document, registry: registry)
        runtime.tick(dt: 0)
        let scenes = runtime.resolved.children.filter { $0.scene != nil }
        guard scenes.count == 1, let layer = scenes.first, let scene = layer.scene,
              sceneID == nil || sceneID == layer.id else {
            throw Problem("Choose a document with one top-level 3D scene and target that view.")
        }
        if name == "inspect_material" {
            guard let key = input["object"] as? String, !key.isEmpty else { throw Problem("Supply an object name or id.") }
            let matches = scene.objects.filter { $0.name == key }
            guard let object = scene.object(key) ?? (matches.count == 1 ? matches.first : nil) else {
                throw Problem("No unique object named \(key). Use its exact id from get_document.")
            }
            let material = SceneMaterialInspection(scene: scene, object: object, assets: package.assets)
            let data = try JSONEncoder().encode(material)
            return AssistantToolResult(text: String(decoding: data, as: UTF8.self), summary: "Inspected \(object.name)")
        }
        func integer(_ key: String, _ fallback: Int, _ bounds: ClosedRange<Int>) throws -> Int {
            guard let raw = input[key] else { return fallback }
            guard let value = raw as? Int, let number = raw as? NSNumber,
                  CFGetTypeID(number) != CFBooleanGetTypeID(), bounds.contains(value) else {
                throw Problem("\(key) must be an integer in \(bounds).")
            }
            return value
        }
        let frames = try integer("frames", 32, 1...90)
        let frame = try integer("frame", min(24, frames - 1), 0...(frames - 1))
        guard let replay = (input["replay"] ?? "pan") as? String,
              ["pan", "RayRoom", "Midnight", "Cloudline"].contains(replay) else { throw Problem("Unknown replay.") }
        let capture = name == "capture_debug_view"
        let compare = name == "compare_render_quality"
        guard let mode = SceneDebugMode(rawValue: input["view"] as? String ?? (capture ? "" : "normal")) else {
            throw Problem("Choose a supported debug view.")
        }
        var request = SceneReplay(document: layer.name, name: replay, comparison: compare ? .quality : nil,
                                  runs: compare ? 2 : 1, warmup: 4, frames: frames, scale: 1, frame: frame,
                                  revision: ProcessInfo.processInfo.environment["TANGO_REVISION"] ?? "unspecified", view: mode)
        request.registry = registry
        request.maxSide = 2048
        request.targetID = layer.id
        do { _ = try request.sceneIndex(in: runtime.resolved) }
        catch { throw Problem(error.localizedDescription) }
        if compare {
            guard let quality = input["quality"] as? String,
                  ["Off", "Reflections", "Interactive", "Full", "Automatic"].contains(quality) else {
                throw Problem("Choose Off, Reflections, Interactive, Full or Automatic.")
            }
            request.quality = quality
        }
        var result = AssistantToolResult(text: "Replay requires the live tool transport.", isError: true, summary: "Inspecting 3D scene")
        result.pendingDiagnostic = {
            do {
                let report = try await request.run(package, captureOnly: capture)
                try Task.checkCancellation()
                let summary = capture ? "Captured frame \(frame)" : compare ? "Compared ray quality" : "Profiled \(frames) frames"
                return AssistantToolResult(text: String(decoding: report.data, as: UTF8.self), images: report.images,
                                           isError: !report.complete, summary: summary)
            } catch {
                return AssistantToolResult(text: error.localizedDescription, isError: true, summary: "Scene replay stopped")
            }
        }
        return result
    }
}
