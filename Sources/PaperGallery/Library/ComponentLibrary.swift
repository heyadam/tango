import Foundation
import PaperModel
import PaperEngine

/// Prebuilt components. Each is an ordinary component — layers and patches — so it can be
/// entered, studied and changed like one made in the document.
public enum ComponentLibrary {
    /// A part of the shelf, as it is listed where components are picked.
    public struct Group: Identifiable, Sendable {
        public let name: String
        public let components: [ComponentDefinition]
        public let templates: [ViewTemplate]
        public var id: String { name }
    }

    public static let bundled: DocumentPackage = {
        guard let url = Bundle.module.url(forResource: "iOS", withExtension: DesignSystem.fileExtension, subdirectory: "DesignSystems"),
              let package = try? DocumentPackage(libraryAt: url) else {
            preconditionFailure("Bundled iOS design system missing or damaged.")
        }
        return package
    }()

    public static let groups = groups(in: bundled.document)
    public static let iOS = groups.flatMap(\.components)
    public static func iOS(_ name: String) -> ComponentDefinition {
        iOS.first { $0.name == name }!
    }

    public static func groups(in document: Document) -> [Group] {
        guard let system = document.designSystem?.organized(in: document) else { return [] }
        let tokens = document.graph.nodes.filter {
            $0.kind == "broadcast" && $0.inputs["value"] != nil &&
            document.graph.connection(into: PortRef(node: $0.id, port: "value")) == nil
        }
        // Keep Receives intact. Only expansion knows which enclosing instance
        // supplies a closer Broadcast than the library default.
        func definition(_ id: UUID) -> ComponentDefinition? {
            guard var item = document.component(id) else { return nil }
            if item.library == nil { item.library = system.name }
            if !tokens.isEmpty {
                for (i, node) in item.graph.nodes.enumerated() where node.kind == "receive" {
                    let token = tokens.first {
                        ($0.inputs["name"]?.textValue ?? "Variable") == (node.inputs["name"]?.textValue ?? "Variable")
                            && ($0.valueType ?? .number) == (node.valueType ?? .number)
                    }
                    if let token { item.graph.nodes[i].inputs["libraryDefault"] = token.inputs["value"] }
                }
            }
            return item
        }
        func template(_ entry: DesignSystem.Template) -> ViewTemplate? {
            guard var root = document.layer(entry.root) else { return nil }
            root.set(.position, .point(.zero))
            let layers = Set(root.flattened.map(\.id))
            let nodes = document.graph.nodes.filter {
                $0.layerID.map(layers.contains) == true || $0.home.map(layers.contains) == true
            }
            let ids = Set(nodes.map(\.id))
            let connections = document.graph.connections.filter { ids.contains($0.from.node) && ids.contains($0.to.node) }
            let used = document.componentsUsed(by: ComponentDefinition(name: root.name, root: root))
            return ViewTemplate(
                id: "\(system.name)/\(root.name)", libraryName: system.name, name: root.name, summary: entry.summary, root: root,
                nodes: nodes, connections: connections,
                components: document.components.filter { used.contains($0.id) }.compactMap { definition($0.id) },
                placement: entry.placement, contentName: entry.contentName
            )
        }
        return system.sections.map {
            Group(name: $0.name, components: $0.components.compactMap(definition), templates: $0.templates.compactMap(template))
        }
    }

    static var sheet: ViewTemplate { template("Sheet")! }
    static var listRow: ComponentDefinition { iOS("List Row") }


    // Helpers used by the SwiftUI comparison rig.
    static let secondaryLabel = SystemStyle.secondaryLabel.light
    typealias Builder = SampleDocuments.Builder

    /// Where patch number (`column`, `row`) goes in a component's graph.
    static func at(_ column: Double, _ row: Double) -> Point2 {
        Point2(x: 40 + column * 230, y: 50 + row * 150)
    }

    static func group(_ name: String, _ properties: [LayerProperty: Value], _ children: [Layer] = []) -> Layer {
        Layer(name: name, kind: .view, properties: properties, children: children)
    }

    static func text(_ name: String, _ string: String, size: Double = 17, weight: Double = 400,
                     color: ColorValue = .black, _ extra: [LayerProperty: Value] = [:]) -> Layer {
        var properties: [LayerProperty: Value] = [
            .text: .text(string), .fontSize: .number(size), .fontWeight: .number(weight),
            .textColor: .color(color), .widthMode: .text("Auto"), .heightMode: .text("Auto"),
            // Control labels stay on one line, like the system's.
            .singleLine: .bool(true),
        ]
        properties.merge(extra) { _, new in new }
        return Layer(name: name, kind: .text, properties: properties)
    }

    static func size(_ width: Double, _ height: Double) -> Value { .size(Size2(width: width, height: height)) }

}

extension SampleDocuments.Builder {
    /// Publishes an input of the component being built.
    @discardableResult
    public mutating func input(_ name: String, _ type: PortType, _ value: Value, at position: Point2, options: [String] = []) -> NodeID {
        var inputs = ["value": value]
        // A text input that picks from a list says what is on it.
        if !options.isEmpty { inputs["options"] = .text(options.joined(separator: ", ")) }
        return document.graph.add(PatchNode(
            kind: PatchKind.componentInput, position: PatchGrid.snap(position), name: name, inputs: inputs, valueType: type
        ))
    }

    /// Publishes an output of the component being built.
    @discardableResult
    public mutating func output(_ name: String, _ type: PortType, at position: Point2) -> NodeID {
        document.graph.add(PatchNode(kind: PatchKind.componentOutput, position: PatchGrid.snap(position), name: name, valueType: type))
    }

    /// Adds a patch that attaches to a layer (Scroll, Layer Size).
    @discardableResult
    public mutating func bound(_ kind: String, to layer: LayerID, at position: Point2, inputs: [String: Value] = [:]) -> NodeID {
        document.graph.add(PatchNode(kind: kind, position: PatchGrid.snap(position), inputs: inputs, layerID: layer))
    }

    /// Places a component in the document: its definition, a layer using it, and the patch
    /// that exposes its ports. Input values are given by port name.
    public mutating func place(
        _ definition: ComponentDefinition, name: String? = nil, in parent: LayerID? = nil, at position: Point2 = .zero,
        width: Double? = nil, inputs: [String: Value] = [:], properties: [LayerProperty: Value] = [:],
        patchAt: Point2? = nil
    ) -> (layer: LayerID, node: NodeID?) {
        document.adopt(definition)
        var values: [String: Value] = [:]
        for (portName, value) in inputs {
            if let port = definition.input(named: portName) { values[port] = value }
        }
        var layer = definition.instance(name: name, at: position, inputs: values)
        if let width {
            layer.set(.size, .size(Size2(width: width, height: layer.value(.size).sizeValue.height)))
        }
        for (property, value) in properties { layer.set(property, value) }
        document.screen.insert(layer, into: parent ?? document.screen.id)
        let node = patchAt.map { view(layer.id, at: $0) }
        return (layer.id, node)
    }

    /// Connects by published port name on either end; plain port ids work for other patches.
    public mutating func wire(_ from: NodeID, _ output: String, to: NodeID, _ input: String) {
        func component(_ node: NodeID) -> ComponentDefinition? {
            guard let patch = document.graph.node(node), patch.isInstance else { return nil }
            return patch.componentID.flatMap { document.component($0) }
        }
        connect(
            from, component(from)?.output(named: output) ?? output,
            to: to, component(to)?.input(named: input) ?? input
        )
    }
}
