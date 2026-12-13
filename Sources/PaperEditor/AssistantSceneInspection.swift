import Foundation
import PaperEngine
import PaperModel
import simd

extension AssistantToolbox {
    /// An outline doesn't load models, enumerate ports or repeat inherited values.
    func sceneOutline(_ scene: SceneUse, range: Range<Int>) -> [String: Any] {
        let page = scene.objects.dropFirst(range.lowerBound).prefix(range.count)
        var result: [String: Any] = [
            "count": scene.objects.count,
            "shapes": Dictionary(grouping: scene.objects, by: { $0.shape.rawValue }).mapValues(\.count),
            "inputs": scene.values.mapValues(Self.plain),
            "objects": page.map { object in
                var item = ["id": object.id, "name": object.name, "shape": object.shape.rawValue]
                item["parent"] = object.parentID
                item["material"] = object.materialID
                item["model"] = object.modelName
                return item
            },
            "inspect": "get_document with scene (view id), object (name or id) or offset (next page).",
        ]
        if range.upperBound < scene.objects.count { result["next"] = range.upperBound }
        return result
    }

    func inspectScene(_ id: LayerID, _ query: [String: Any]) throws -> AssistantToolResult {
        let graph = store.document.graph
        guard let layer = store.document.layer(id), let scene = layer.scene, let node = graph.viewNode(layer: id) else {
            throw Problem("Choose a scene view.")
        }
        var report: [String: Any]
        let space = SceneSpace(scene)
        let size = layer.value(.size).sizeValue
        var selected: String?
        if let name = query["object"] as? String {
            guard let object = scene.object(name) ?? scene.object(named: name) else { throw Problem("No scene object \(name).") }
            selected = object.id
            report = ["id": object.id, "name": object.name, "shape": object.shape.rawValue,
                      "stored": object.values.mapValues(Self.plain)]
            report["model"] = object.modelName
            report["parent"] = object.parentID
            report["material"] = object.materialID
            if let material = object.materialID.flatMap({ scene.object($0) }) { report["inherited"] = material.values.mapValues(Self.plain) }
            if object.shape == .model { report["shape_error"] = SceneSections.problem(with: object, in: id, store: store) }
            if let placement = space[object.id] {
                report["visible"] = placement.visible
                let p = placement.world.columns.3
                if let point = SceneMath.screenPoint(SIMD3(p.x, p.y, p.z), in: scene, size: size) {
                    report["pivot"] = Self.plain(.point(point))
                }
            }
        } else {
            let offset = Self.whole(query["offset"] ?? 0) ?? -1
            guard (0...scene.objects.count).contains(offset) else { throw Problem("Invalid scene offset.") }
            report = sceneOutline(scene, range: offset..<(offset + 64))
            var outside = [String](), missing = Set<String>(), instances = 0
            for object in scene.objects {
                let files = [object.modelName] + ["texture","normalMap","armMap","emissionMap","heightMap","scatterMask"].map {
                    object.values[$0]?.textValue
                }
                for case let file? in files where !file.isEmpty && store.assets[file] == nil && PolyHaven.Name(file) == nil {
                    missing.insert(file)
                }
                guard let pose = space[object.id], pose.visible, object.shape != .group else { continue }
                if object.shape == .particles { instances += min(SceneObject.mostParticles, max(0, object.number("count").whole)) }
                let c = pose.world.columns.3
                let p = SceneMath.screenPoint(SIMD3(c.x, c.y, c.z), in: scene, size: size)
                if let p, p.x >= 0, p.x <= size.width, p.y >= 0, p.y <= size.height { continue }
                outside.append(object.name)
            }
            report["offscreen_pivots"] = ["count": outside.count, "sample": Array(outside.prefix(6))] as [String: Any]
            report["missing_files"] = missing.sorted()
            report["particle_instances"] = instances
            let notes = SceneDiagnostics.geometry(scene, space: space)
            if !notes.isEmpty { report["checks"] = notes }
        }
        report["view"] = Self.short(id)
        report["basis"] = "Stored pose and view size, before cables and layout. Pivots don't measure occlusion."
        report["drivers"] = graph.connections.compactMap { cable -> [String: String]? in
            guard cable.to.node == node.id, let key = SceneUse.key(port: cable.to.port),
                  key.object == selected else { return nil }
            return ["input": key.input, "from": Self.short(cable.from.node) + "." + cable.from.port]
        }
        return AssistantToolResult(text: Self.json(report), summary: "Inspected \(layer.name)")
    }

    /// Fit transformed corners against both sides of the renderer's actual projection.
    /// A model is fitted to a unit box. This estimates displaced and animated bounds.
    func frameScene(_ scene: inout SceneUse, target: Any, layer: Layer) throws {
        guard let name = target as? String else { throw Problem("frame takes an object, group or *.") }
        let graph = store.document.graph
        if let node = graph.viewNode(layer: layer.id),
           ["Distance", "TargetX", "TargetY", "TargetZ"].contains(where: {
               graph.connection(into: PortRef(node: node.id, port: SceneUse.portID("camera" + $0))) != nil
           }) { throw Problem("Camera framing is cabled. Edit its driver first.") }
        var ids = Set<String>()
        if name != "*" {
            guard let item = scene.object(name) ?? scene.object(named: name) else { throw Problem("Unknown subject \(name).") }
            ids = scene.descendants(of: item.id).union([item.id])
        }
        let space = SceneSpace(scene)
        var corners = [SIMD4<Float>]()
        for item in scene.objects where ids.isEmpty || ids.contains(item.id) {
            guard let pose = space[item.id], pose.visible, item.shape != .group, item.shape != .light else { continue }
            let scatter = item.shape == .particles
            let radius = Float(item.number("size")) * 0.71
            let x = scatter ? Float(item.number("spreadX")) * 0.5 + radius : 0.5
            let z = scatter ? Float(item.number("spreadZ")) * 0.5 + radius : 0.5
            let y = scatter ? Float(item.number("spreadY")) * 0.5 : (item.shape == .plane ? 0 : Float(0.5))
            let copyHeight = scatter ? Float(item.number("size") * item.number("stretch")) : 0
            let rise = item.values["heightMap"] == nil ? 0 : Float(item.number("relief"))
            for a in [-x,x] {
                for b in [-y + min(0,rise), y + max(0,rise) + copyHeight] {
                    for c in [-z,z] { corners.append(pose.world * SIMD4(a,b,c,1)) }
                }
            }
        }
        let size = layer.value(.size).sizeValue
        guard let first = corners.first, size.width > 0, size.height > 0 else { throw Problem("Need a visible subject and positive view size.") }
        let center = (corners.reduce(first, simd_min) + corners.reduce(first, simd_max)) * 0.5
        guard simd_reduce_max(abs(center)) <= Float(Self.limit) else { throw Problem("Subject is too far from the origin.") }
        for (i, axis) in ["X","Y","Z"].enumerated() { scene.values["cameraTarget" + axis] = .number(Double(center[i])) }
        scene.values["cameraDistance"] = .number(1)
        let view = SceneMath.view(of: scene)
        let projection = SceneMath.projection(of: scene, aspect: Float(size.width / size.height))
        let ortho = scene.value("cameraOrthographic").boolValue
        var distance: Float = 0.1
        for corner in corners {
            let p = view * (corner - center)
            let fit = max(abs(p.x * projection[0].x), abs(p.y * projection[1].y)) * 1.12
            distance = max(distance, p.z + 0.06, fit + (ortho ? 0 : p.z))
        }
        guard distance <= 1000 else { throw Problem("Subject exceeds the camera range. Frame a smaller group.") }
        scene.values["cameraDistance"] = .number(Double(distance))
    }

    func sceneShots(_ id: LayerID, _ query: [String: Any], start: LayerID?) throws -> AssistantToolResult {
        let edited = store.document
        let preview = store.runtimeDocument
        let scope = store.scope
        guard let shots = query["shots"] as? [[String: Any]], (1...4).contains(shots.count),
              let original = edited.layer(id)?.scene,
              let node = edited.graph.viewNode(layer: id) else {
            throw Problem("Supply a scene view and one to four shots.")
        }
        let screen = store.screen(holding: id)?.id
        if let start, let screen, start != screen { throw Problem("That scene belongs to another screen.") }
        let report = try inspectScene(id, [:])
        var result = AssistantToolResult(text: "Fresh previews in order \(Self.json(shots))\n" + report.text, summary: "Rendered \(shots.count) shots")
        let assets = store.assets, registry = store.runtimeRegistry
        for shot in shots {
            var document = edited
            var scene = original
            for (key, port) in ["yaw": "cameraYaw", "pitch": "cameraPitch", "distance": "cameraDistance"] where shot[key] != nil {
                guard let n = Self.number(shot[key]), key != "distance" || (0.05...1000).contains(n) else {
                    throw Problem("Invalid shot \(key).")
                }
                document.graph.disconnect(input: PortRef(node: node.id, port: SceneUse.portID(port)))
                scene.values[port] = .number(n)
            }
            document.screen.update(id) { $0.scene = scene }
            if let scope { document = preview.merging(inside: document, of: scope) }
            let tap = Self.point(shot["tap"])
            guard shot["tap"] == nil || tap != nil, let seconds = Self.number(shot["seconds"] ?? 0), (0...30).contains(seconds) else {
                throw Problem("Use seconds 0–30 and tap {x,y}.")
            }
            result.pendingShots.append { [document] in
                ViewerSnapshot.jpeg(of: document, assets: assets, registry: registry, tap: tap,
                                    seconds: seconds, startScreen: start ?? screen)
            }
        }
        if preparation == nil {
            for render in result.pendingShots {
                guard let image = render() else { throw Problem("Could not render scene.") }
                result.appendShot(image)
            }
            result.pendingShots.removeAll()
        }
        return result
    }
}
