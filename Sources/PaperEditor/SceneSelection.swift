import PaperModel
import PaperEngine

extension SceneUse {
    func ancestors(of object: String) -> Set<String> {
        let parents = Dictionary(uniqueKeysWithValues: objects.map { ($0.id, $0.parentID) })
        var ancestors = Set<String>()
        var cursor = parents[object] ?? nil
        while let id = cursor, ancestors.insert(id).inserted { cursor = parents[id] ?? nil }
        return ancestors
    }

    /// A selection containing both a group and its child acts on the subtree once.
    func roots(of selection: Set<String>) -> [SceneObject] {
        let parents = Dictionary(uniqueKeysWithValues: objects.map { ($0.id, $0.parentID) })
        return objects.filter { item in
            guard selection.contains(item.id), item.shape != .material else { return false }
            var cursor = item.parentID, seen: Set<String> = []
            while let id = cursor, seen.insert(id).inserted {
                if selection.contains(id) { return false }
                cursor = parents[id] ?? nil
            }
            return true
        }
    }
}

extension DocumentStore {
    /// Revert just the editable channels, including per-axis overrides of uniform scale.
    func resetSceneInputs(_ inputs: [String], of object: String, in id: LayerID) {
        guard let node = viewNode(for: id) else { return }
        let cabled = Set(document.graph.connections.filter { $0.to.node == node.id }.map { $0.to.port })
        setScene(of: id, named: "Reset Object Properties") { scene in
            guard let index = scene.objects.firstIndex(where: { $0.id == object }) else { return }
            for key in inputs where !cabled.contains(SceneUse.portID(object: object, key)) {
                scene.objects[index].values[key] = nil
            }
        }
    }

    @discardableResult
    func groupSceneObjects(_ selection: Set<String>, in id: LayerID) -> String? {
        guard let scene = document.layer(id)?.scene else { return nil }
        let roots = scene.roots(of: selection)
        guard let first = roots.first, roots.allSatisfy({ $0.parentID == first.parentID }) else { return nil }
        let ids = Set(roots.map(\.id))
        var name = "Group", index = 2
        while scene.objects.contains(where: { $0.name == name }) { name = "Group \(index)"; index += 1 }
        let group = SceneObject(name: name, shape: .group, parentID: first.parentID)
        setScene(of: id, named: "Group Objects") { scene in
            scene.objects.append(group)
            for i in scene.objects.indices where ids.contains(scene.objects[i].id) { scene.objects[i].parentID = group.id }
        }
        return group.id
    }

    /// Keep the local values, including any live cables, just as setting Parent in the Inspector does.
    func reparentSceneObjects(_ selection: Set<String>, to parent: String?, in id: LayerID) {
        setScene(of: id, named: "Change Parent") { scene in
            let roots = Set(scene.roots(of: selection).map(\.id))
            if let parent {
                guard scene.object(parent)?.shape == .group, !roots.contains(parent),
                      !roots.contains(where: { scene.descendants(of: $0).contains(parent) }) else { return }
            }
            for i in scene.objects.indices where roots.contains(scene.objects[i].id) {
                scene.objects[i].parentID = parent
            }
        }
    }

    func alignSceneObjects(_ selection: Set<String>, along axis: String, in id: LayerID) {
        guard ["x", "y", "z"].contains(axis), let node = viewNode(for: id),
              !document.graph.connections.contains(where: { cable in
                  guard cable.to.node == node.id, let key = SceneUse.key(port: cable.to.port),
                        let object = key.object else { return false }
                  return key.input == axis && selection.contains(object)
              }) else { return }
        setScene(of: id, named: "Align Objects") { scene in
            let roots = scene.roots(of: selection)
            guard let first = roots.first, roots.count > 1, roots.allSatisfy({ $0.parentID == first.parentID }) else { return }
            let ids = Set(roots.map(\.id))
            for i in scene.objects.indices where ids.contains(scene.objects[i].id) {
                scene.objects[i].values[axis] = first.value(axis)
            }
        }
    }

    @discardableResult
    func duplicateSceneObjects(_ selection: Set<String>, in id: LayerID) -> Set<String> {
        guard let scene = document.layer(id)?.scene else { return [] }
        let roots = Set(scene.roots(of: selection).map(\.id))
        var members = roots
        for object in scene.objects where object.shape == .group && roots.contains(object.id) {
            members.formUnion(scene.descendants(of: object.id))
        }
        let ids = Dictionary(uniqueKeysWithValues: members.map { ($0, SceneObject.newID()) })
        var used = Set(scene.objects.map(\.name))
        var copies: [SceneObject] = []
        for var item in scene.objects where members.contains(item.id) {
            guard let newID = ids[item.id] else { continue }
            item.id = newID
            if let parent = item.parentID, let newParent = ids[parent] { item.parentID = newParent }
            var suffix = 2
            while used.contains("\(item.name) \(suffix)") { suffix += 1 }
            item.name += " \(suffix)"
            used.insert(item.name)
            copies.append(item)
        }
        setScene(of: id, named: "Duplicate Objects") { $0.objects += copies }
        return Set(roots.compactMap { ids[$0] })
    }
}
