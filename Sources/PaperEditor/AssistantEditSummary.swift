import Foundation
import PaperEngine
import PaperModel

extension AssistantSession {
    /// Structured summary of what an agent edit or turn changed between two document snapshots,
    /// used by Agent mode's inline edit cards and to scope the summoned Canvas or Patch Editor.
    public struct EditSummary: Equatable, Sendable {
        public struct Item: Identifiable, Equatable, Sendable {
            public enum Kind: Equatable, Sendable {
                case view(LayerID)
                case patch(NodeID)
            }

            public var kind: Kind
            public var name: String
            public var symbol: String
            public var isNew: Bool

            public var id: String {
                switch kind {
                case let .view(id): "view-\(id.uuidString)"
                case let .patch(id): "patch-\(id.uuidString)"
                }
            }
        }

        public var addedViews: [Item]
        public var modifiedViews: [Item]
        public var removedViewCount: Int
        public var addedPatches: [Item]
        public var modifiedPatches: [Item]
        public var removedPatchCount: Int
        public var addedCables: Int
        public var removedCables: Int
        /// Container level (`openView`) where the changed views or patches live; nil is the root screen.
        public var targetLevel: LayerID?
        /// All touched views (excluding the root screen unless only the root screen changed).
        public var touchedLayerIDs: Set<LayerID>
        /// All touched patches plus the view patches of touched views (for Patch Editor framing).
        public var touchedNodeIDs: Set<NodeID>
        /// Names of components defined or changed elsewhere than where the person is editing
        /// (a component's inside is itemized as views and patches when it is the one open).
        public var addedComponents: [String] = []
        public var modifiedComponents: [String] = []
        public var removedComponentCount = 0
        /// Whether the document itself (its screens and graph) changed while the views and
        /// patches above were itemized inside a component: the agent can step out, edit, and
        /// step back in within one turn.
        public var documentChanged = false
        /// The components the person was editing inside (`DocumentStore.scopePath`) when this
        /// was itemized; the views and patches above live there. Empty is the document itself.
        public var scopePath: [ComponentID] = []

        public var isEmpty: Bool {
            addedViews.isEmpty && modifiedViews.isEmpty && removedViewCount == 0
                && addedPatches.isEmpty && modifiedPatches.isEmpty && removedPatchCount == 0
                && addedCables == 0 && removedCables == 0 && !hasComponentChanges && !documentChanged
        }

        public var hasComponentChanges: Bool {
            !addedComponents.isEmpty || !modifiedComponents.isEmpty || removedComponentCount > 0
        }

        public var hasVisualChanges: Bool {
            !addedViews.isEmpty || !modifiedViews.isEmpty || removedViewCount > 0 || hasComponentChanges
                || documentChanged
        }

        public var hasGraphChanges: Bool {
            !addedPatches.isEmpty || !modifiedPatches.isEmpty || removedPatchCount > 0
                || addedCables > 0 || removedCables > 0
        }

        /// The most natural surface to inspect this change first.
        public var preferredSurface: AgentSurface {
            if hasGraphChanges, !hasVisualChanges { return .patches }
            if hasVisualChanges, !hasGraphChanges { return .canvas }
            return hasGraphChanges ? .patches : .canvas
        }

        /// Up to five named views and patches touched by the change, new views first.
        public var highlights: [Item] {
            Array((addedViews + modifiedViews + addedPatches + modifiedPatches).prefix(5))
        }

        /// Concise title for an inline edit card or summoned pane header.
        public var headline: String {
            let newViews = addedViews.count
            let editedViews = modifiedViews.count
            let newPatches = addedPatches.count
            let editedPatches = modifiedPatches.count

            if newViews > 0, editedViews == 0, removedViewCount == 0 {
                if newViews == 1, let first = addedViews.first {
                    return newPatches > 0 ? "Added \(first.name) with \(Self.plural(newPatches, "patch", "patches"))" : "Added \(first.name)"
                }
                let names = addedViews.prefix(2).map(\.name).joined(separator: ", ")
                return newViews <= 2 ? "Added \(names)" : "Added \(names) and \(newViews - 2) more"
            }
            if editedViews > 0, newViews == 0 {
                if editedViews == 1, let first = modifiedViews.first {
                    return "Updated \(first.name)"
                }
                let names = modifiedViews.prefix(2).map(\.name).joined(separator: ", ")
                return editedViews <= 2 ? "Updated \(names)" : "Updated \(names) and \(editedViews - 2) more"
            }
            if newViews > 0 || editedViews > 0 {
                let first = (addedViews + modifiedViews).first?.name ?? "views"
                let total = newViews + editedViews
                return total == 1 ? "Updated \(first)" : "Updated \(first) and \(total - 1) more"
            }
            if newPatches > 0 {
                if newPatches == 1, let first = addedPatches.first { return "Added \(first.name)" }
                return "Added \(Self.plural(newPatches, "patch", "patches"))"
            }
            if editedPatches > 0 {
                if editedPatches == 1, let first = modifiedPatches.first { return "Updated \(first.name)" }
                return "Updated \(Self.plural(editedPatches, "patch", "patches"))"
            }
            if !addedComponents.isEmpty || !modifiedComponents.isEmpty {
                let names = addedComponents + modifiedComponents
                let verb = modifiedComponents.isEmpty ? "Added" : "Updated"
                if names.count == 1, let only = names.first { return "\(verb) component \(only)" }
                return "\(verb) \(Self.plural(names.count, "component", "components"))"
            }
            if documentChanged, removedViewCount == 0, removedPatchCount == 0, removedComponentCount == 0 {
                return "Updated the document"
            }
            if removedViewCount > 0 || removedPatchCount > 0 || removedComponentCount > 0 {
                var removed: [String] = []
                if removedViewCount > 0 { removed.append(Self.plural(removedViewCount, "view", "views")) }
                if removedPatchCount > 0 { removed.append(Self.plural(removedPatchCount, "patch", "patches")) }
                if removedComponentCount > 0 {
                    removed.append(Self.plural(removedComponentCount, "component", "components"))
                }
                return "Removed " + removed.joined(separator: " and ")
            }
            if addedCables > 0 || removedCables > 0 {
                return addedCables > 0 ? "Wired \(Self.plural(addedCables, "cable", "cables"))" : "Updated cables"
            }
            return "Updated prototype"
        }

        /// Compact metric breakdown (e.g. "+2 views · +4 patches · +4 cables").
        public var detailMetrics: String {
            var parts: [String] = []
            if !addedViews.isEmpty { parts.append("+\(Self.plural(addedViews.count, "view", "views"))") }
            if !modifiedViews.isEmpty { parts.append("\(Self.plural(modifiedViews.count, "view", "views")) edited") }
            if removedViewCount > 0 { parts.append("-\(Self.plural(removedViewCount, "view", "views"))") }
            if !addedPatches.isEmpty { parts.append("+\(Self.plural(addedPatches.count, "patch", "patches"))") }
            if !modifiedPatches.isEmpty { parts.append("\(Self.plural(modifiedPatches.count, "patch", "patches")) edited") }
            if removedPatchCount > 0 { parts.append("-\(Self.plural(removedPatchCount, "patch", "patches"))") }
            if addedCables > 0 { parts.append("+\(Self.plural(addedCables, "cable", "cables"))") }
            if removedCables > 0 { parts.append("-\(Self.plural(removedCables, "cable", "cables"))") }
            if !addedComponents.isEmpty {
                parts.append("+\(Self.plural(addedComponents.count, "component", "components"))")
            }
            if !modifiedComponents.isEmpty {
                parts.append("\(Self.plural(modifiedComponents.count, "component", "components")) edited")
            }
            if removedComponentCount > 0 {
                parts.append("-\(Self.plural(removedComponentCount, "component", "components"))")
            }
            if documentChanged { parts.append("document edited") }
            return parts.joined(separator: " · ")
        }

        private static func plural(_ count: Int, _ one: String, _ many: String) -> String {
            "\(count) \(count == 1 ? one : many)"
        }

        /// Computes a structured diff between two whole-document snapshots. Views and patches
        /// are itemized as the editor shows them inside `scopePath` (the inside of the component
        /// open there, as `DocumentStore.document` is); changes to every other component are
        /// counted by name, and a change to the document itself is noted. When the open
        /// component is not in both documents (made or deleted by this change), views and
        /// patches are itemized at the deepest level of `scopePath` that is, and so is
        /// `scopePath` on the result, so a summoned pane finds them.
        public static func diff(
            from wholeBefore: PaperModel.Document,
            to wholeAfter: PaperModel.Document,
            scopePath: [ComponentID] = [],
            registry: PatchRegistry
        ) -> EditSummary {
            let scopePath = Array(scopePath.prefix {
                wholeBefore.component($0) != nil && wholeAfter.component($0) != nil
            })
            let shownComponent = scopePath.last
            let before: PaperModel.Document
            let after: PaperModel.Document
            var documentChanged = false
            if let shownComponent,
               let shownBefore = wholeBefore.inside(of: shownComponent),
               let shownAfter = wholeAfter.inside(of: shownComponent) {
                before = shownBefore
                after = shownAfter
                var outsideBefore = wholeBefore
                var outsideAfter = wholeAfter
                outsideBefore.components = []
                outsideAfter.components = []
                documentChanged = outsideBefore != outsideAfter
            } else {
                before = wholeBefore
                after = wholeAfter
            }
            let oldLayers = indexLayers(in: before.screen)
            let newLayers = indexLayers(in: after.screen)

            // Views that kept their parent but changed places among their siblings (a reorder
            // changes stacking and layout without changing a view's own values).
            var reordered: Set<LayerID> = []
            for layer in after.screen.flattened {
                guard let previous = oldLayers.layers[layer.id] else { continue }
                let kept = Set(previous.children.map(\.id)).intersection(layer.children.map(\.id))
                let oldOrder = previous.children.map(\.id).filter(kept.contains)
                let newOrder = layer.children.map(\.id).filter(kept.contains)
                for (index, id) in newOrder.enumerated() where oldOrder[index] != id { reordered.insert(id) }
            }

            var addedViews: [Item] = []
            var modifiedViews: [Item] = []
            var rootScreenChanged = false

            for layer in after.screen.flattened {
                if let previous = oldLayers.layers[layer.id] {
                    let parentChanged = oldLayers.parents[layer.id] != newLayers.parents[layer.id]
                    if parentChanged || reordered.contains(layer.id) || !sameOwnLayer(previous, layer) {
                        if layer.id == after.screen.id {
                            rootScreenChanged = true
                        } else {
                            modifiedViews.append(Item(
                                kind: .view(layer.id), name: layer.name, symbol: layer.type.symbolName, isNew: false
                            ))
                        }
                    }
                } else if layer.id != after.screen.id {
                    addedViews.append(Item(
                        kind: .view(layer.id), name: layer.name, symbol: layer.type.symbolName, isNew: true
                    ))
                }
            }
            if rootScreenChanged, addedViews.isEmpty, modifiedViews.isEmpty {
                modifiedViews.append(Item(
                    kind: .view(after.screen.id), name: after.screen.name, symbol: after.screen.type.symbolName, isNew: false
                ))
            }

            let removedViewCount = oldLayers.layers.keys.count { $0 != before.screen.id && newLayers.layers[$0] == nil }

            let oldPatches = Dictionary(before.graph.patches.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let newPatches = Dictionary(after.graph.patches.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

            var addedPatches: [Item] = []
            var modifiedPatches: [Item] = []
            for node in after.graph.patches {
                let title = patchTitle(for: node, in: after, registry: registry)
                if let previous = oldPatches[node.id] {
                    if !sameOwnPatch(previous, node) {
                        modifiedPatches.append(Item(
                            kind: .patch(node.id), name: title, symbol: "point.3.connected.trianglepath.dotted", isNew: false
                        ))
                    }
                } else {
                    addedPatches.append(Item(
                        kind: .patch(node.id), name: title, symbol: "point.3.connected.trianglepath.dotted", isNew: true
                    ))
                }
            }
            let removedPatchCount = oldPatches.keys.count { newPatches[$0] == nil }

            let oldConnections = Set(before.graph.connections)
            let newConnections = Set(after.graph.connections)
            let addedCables = newConnections.subtracting(oldConnections).count
            // A cable that went with a patch or view taken away is part of that removal, not a
            // change of wiring of its own.
            let removedCables = oldConnections.subtracting(newConnections).count {
                after.graph.node($0.from.node) != nil && after.graph.node($0.to.node) != nil
            }

            let viewNodeByLayer = Dictionary(
                after.graph.nodes.filter { $0.kind == PatchKind.view }.compactMap { node in
                    node.layerID.map { ($0, node.id) }
                },
                uniquingKeysWith: { first, _ in first }
            )

            let touchedLayerIDs: Set<LayerID> = Set((addedViews + modifiedViews).compactMap { item in
                if case let .view(id) = item.kind { return id }
                return nil
            })

            var touchedNodeIDs: Set<NodeID> = Set((addedPatches + modifiedPatches).compactMap { item in
                if case let .patch(id) = item.kind { return id }
                return nil
            })
            for layerID in touchedLayerIDs {
                if let viewNodeID = viewNodeByLayer[layerID] {
                    touchedNodeIDs.insert(viewNodeID)
                }
            }
            // Include endpoints of cables added or taken away (those still there) so framing
            // shows where the wiring changed, even when no patch itself did.
            for cable in newConnections.symmetricDifference(oldConnections) {
                if after.graph.node(cable.from.node) != nil { touchedNodeIDs.insert(cable.from.node) }
                if after.graph.node(cable.to.node) != nil { touchedNodeIDs.insert(cable.to.node) }
            }

            let targetLevel = computeTargetLevel(
                in: after, touchedLayerIDs: touchedLayerIDs, touchedNodeIDs: touchedNodeIDs
            )

            // Component definitions, outside the one shown (whose inside is itemized above).
            let oldComponents = Dictionary(
                wholeBefore.components.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }
            )
            let newComponentIDs = Set(wholeAfter.components.map(\.id))
            var addedComponents: [String] = []
            var modifiedComponents: [String] = []
            for component in wholeAfter.components where component.id != shownComponent {
                if let previous = oldComponents[component.id] {
                    if previous != component { modifiedComponents.append(component.name) }
                } else {
                    addedComponents.append(component.name)
                }
            }
            let removedComponentCount = oldComponents.keys.count {
                $0 != shownComponent && !newComponentIDs.contains($0)
            }

            return EditSummary(
                addedViews: addedViews,
                modifiedViews: modifiedViews,
                removedViewCount: removedViewCount,
                addedPatches: addedPatches,
                modifiedPatches: modifiedPatches,
                removedPatchCount: removedPatchCount,
                addedCables: addedCables,
                removedCables: removedCables,
                targetLevel: targetLevel,
                touchedLayerIDs: touchedLayerIDs,
                touchedNodeIDs: touchedNodeIDs,
                addedComponents: addedComponents,
                modifiedComponents: modifiedComponents,
                removedComponentCount: removedComponentCount,
                documentChanged: documentChanged,
                scopePath: scopePath
            )
        }

        private static func indexLayers(in root: Layer) -> (layers: [LayerID: Layer], parents: [LayerID: LayerID]) {
            var layers: [LayerID: Layer] = [:]
            var parents: [LayerID: LayerID] = [:]
            func walk(_ layer: Layer) {
                layers[layer.id] = layer
                for child in layer.children {
                    parents[child.id] = layer.id
                    walk(child)
                }
            }
            walk(root)
            return (layers, parents)
        }

        private static func sameOwnLayer(_ a: Layer, _ b: Layer) -> Bool {
            var lhs = a
            var rhs = b
            lhs.children = []
            rhs.children = []
            return lhs == rhs
        }

        private static func sameOwnPatch(_ a: PatchNode, _ b: PatchNode) -> Bool {
            var lhs = a
            let rhs = b
            // Pure layout repositioning of an unchanged patch is not a semantic edit.
            lhs.position = rhs.position
            return lhs == rhs
        }

        private static func patchTitle(for node: PatchNode, in document: PaperModel.Document, registry: PatchRegistry) -> String {
            if let custom = node.name, !custom.isEmpty { return custom }
            let base = registry.defaultTitle(for: node)
            if let layerID = node.layerID, let layer = document.layer(layerID) {
                return "\(base) · \(layer.name)"
            }
            return base
        }

        /// Finds the graph container level (`openView`) holding the changed views/patches.
        private static func computeTargetLevel(
            in document: PaperModel.Document,
            touchedLayerIDs: Set<LayerID>,
            touchedNodeIDs: Set<NodeID>
        ) -> LayerID? {
            if !touchedLayerIDs.isEmpty {
                let level = document.level(showing: touchedLayerIDs)
                return level == document.screen.id ? nil : level
            }
            var homes: Set<LayerID?> = []
            for id in touchedNodeIDs {
                guard let node = document.graph.node(id) else { continue }
                if let layerID = node.layerID {
                    let level = document.level(showing: [layerID])
                    homes.insert(level == document.screen.id ? nil : level)
                } else {
                    homes.insert(node.home)
                }
            }
            if homes.count == 1, let only = homes.first { return only }
            return nil
        }
    }
}
