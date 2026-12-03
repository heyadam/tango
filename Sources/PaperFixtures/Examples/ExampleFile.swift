import Foundation
import PaperModel
import PaperGallery

/// A gallery example read from its bundled `.tango` file, with what a test needs found in it by
/// name. The examples are made in Tango, not in code, so a test reaches a view or a patch the way
/// a person would: by what it is called. Each lookup must find exactly one thing, and stops the
/// test run with the name when it does not, which is how a renamed view in a re-saved example
/// shows up.
public struct ExampleFile {
    public let package: DocumentPackage
    public var document: Document { package.document }

    /// The gallery example with this id (`Gallery.items`).
    public init(_ id: String) {
        guard let item = Gallery.item(id) else { preconditionFailure("There is no gallery example \"\(id)\"") }
        package = item.package()
        precondition(!package.document.graph.nodes.isEmpty, "The gallery's \(item.fileName) did not load")
    }

    /// The views whose path ends with these names, split by "/": "Play/Glyph" is a Glyph inside
    /// a Play, at any depth. The screen's own name may begin the path.
    public func layers(_ path: String) -> [LayerID] {
        let names = path.split(separator: "/").map(String.init)
        return document.screen.flattened.filter { layer in
            let chain = document.screen.path(to: layer.id).map(\.name)
            return chain.count >= names.count && Array(chain.suffix(names.count)) == names
        }.map(\.id)
    }

    /// The one view whose path ends with these names.
    public func layer(_ path: String) -> LayerID {
        let found = layers(path)
        precondition(found.count == 1, "\(found.count) views match \"\(path)\" in the example; name a parent too")
        return found[0]
    }

    /// The one patch with this name (and this kind, when given), not counting view patches.
    /// Patches attached to a view, such as a named interaction, count.
    public func node(_ name: String, kind: String? = nil) -> NodeID {
        let found = document.graph.nodes.filter {
            $0.kind != PatchKind.view && $0.name == name && (kind == nil || $0.kind == kind)
        }
        precondition(found.count == 1, "\(found.count) patches are named \"\(name)\" in the example")
        return found[0].id
    }

    /// The patches of a kind, in the graph's order.
    public func nodes(kind: String) -> [NodeID] {
        document.graph.nodes.filter { $0.kind == kind }.map(\.id)
    }

    /// A view's patch.
    public func view(_ path: String) -> NodeID {
        let id = layer(path)
        guard let node = document.graph.viewNode(layer: id) else { preconditionFailure("\"\(path)\" has no view patch") }
        return node.id
    }

    /// The one patch of a kind bound to a view, such as its interaction.
    public func node(kind: String, on path: String) -> NodeID {
        let id = layer(path)
        let found = document.graph.nodes.filter { $0.kind == kind && $0.layerID == id }
        precondition(found.count == 1, "\(found.count) \(kind) patches are on \"\(path)\" in the example")
        return found[0].id
    }
}
