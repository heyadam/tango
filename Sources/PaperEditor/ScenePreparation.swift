import Foundation

/// Prepare only immutable inputs before opening the edit. Applying operations
/// still resolves names and conflicts against the current document in order.
nonisolated struct ScenePreparation: Sendable {
    var imports: [[String: String]: Result<[String: Data], Error>] = [:]
    var geometry: [String: Result<Data, Error>] = [:]
    var meshes: [String: Result<[SceneMeshProgram.Part], Error>] = [:]
    var maps: [Int: Result<Data, Error>] = [:]

    struct Plan: Sendable {
        var files = [[String: String]]()
        var geometry = [String]()
        var scripts = [String]()
        var seeds = [Int]()
        let folder: URL
        fileprivate init(folder: URL) { self.folder = folder }

        @MainActor init?(_ operations: [[String: Any]], folder: URL = AssistantToolbox.sceneInbox) {
            self.folder = folder
            var seen = Set<[String: String]>()
            for op in operations {
                guard op["op"] as? String == "set_scene" ||
                        (op["op"] as? String == "add_view" && op["kind"] as? String == "scene") else { continue }
                if let list = op["imports"] as? [String: String], (1...32).contains(list.count),
                   seen.insert(list).inserted { files.append(list) }
                if let script = op["mesh"] as? String { scripts.append(script) }
                if let digest = op["geometry"] as? String { geometry.append(digest) }
                guard let generators = op["generate"] as? [[String: Any]], generators.count <= 32 else { continue }
                // Prepare at most one full batch of distinct maps. Later seeds
                // still resolve on demand when their operations actually apply.
                for generator in generators {
                    if seeds.count >= 32 { break }
                    let kind = generator["kind"] as? String
                    if kind == "terrain", let seed = AssistantToolbox.whole(generator["seed"] ?? 1), !seeds.contains(seed) { seeds.append(seed) }
                    if kind == "forest" || kind == "scatter", let seed = AssistantToolbox.whole(generator["terrainSeed"]), !seeds.contains(seed) {
                        seeds.append(seed)
                    }
                }
            }
            if scripts.isEmpty && files.isEmpty && seeds.isEmpty && geometry.isEmpty { return nil }
        }

        @concurrent func prepare() async -> ScenePreparation {
            var result = ScenePreparation()
            // Bound speculative data, never reject a valid later operation.
            // The parser loads uncached entries in order if the batch is huge.
            var budget = 64 * 1024 * 1024
            for list in files {
                if Task.isCancelled || budget < 32 * 1024 * 1024 { break }
                result.imports[list] = Result {
                    let data = try AssistantToolbox.loadSceneFiles(list, folder: folder)
                    for asset in data.values { budget -= asset.count }
                    return data
                }
            }
            for digest in geometry where result.geometry[digest] == nil {
                if Task.isCancelled || budget < 1024 * 1024 { break }
                result.geometry[digest] = Result {
                    let data = try AssistantToolbox.stagedData(digest, remaining: 1024 * 1024, folder: folder)
                    budget -= data.count
                    return data
                }
            }
            for script in scripts where result.meshes[script] == nil {
                if Task.isCancelled { break }
                if budget < 32 * 1024 * 1024 || result.meshes.count >= 4 {
                    result.meshes[script] = .failure(AssistantToolbox.Problem("Split large mesh batches across edits."))
                    continue
                }
                result.meshes[script] = Result {
                    let parts = try SceneMeshProgram.build(script)
                    budget -= parts.reduce(0) { $0 + $1.data.count }
                    return parts
                }
            }
            for seed in seeds {
                if Task.isCancelled || budget <= 0 { break }
                let map = Result { try AssistantToolbox.heightPNG(seed) }
                if case .success(let data) = map {
                    guard data.count <= budget else { break }
                    budget -= data.count
                }
                result.maps[seed] = map
            }
            return result
        }
    }
}

extension ScenePreparation.Plan {
    @MainActor static func work(_ name: String, _ input: [String: Any]) -> Self? {
        if AssistantToolbox.diagnosticNames.contains(name) { return Self(folder: AssistantToolbox.sceneInbox) }
        if name == "edit_document", let operations = input["operations"] as? [[String: Any]],
           let plan = Self(operations) { return plan }
        let preview = name == "edit_document" ? input["preview"] as? [String: Any] : input
        guard (name == "view_prototype" || name == "edit_document"), preview?["shots"] != nil || preview?["review"] != nil else { return nil }
        return Self(folder: AssistantToolbox.sceneInbox)
    }
}
