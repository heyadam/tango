import Foundation
import PaperModel
import PaperEngine

/// The gallery's prototypes, built in code. They back the tests, the app's
/// "New from Gallery" window, and the files in `Examples/`.
public enum SampleDocuments {
    /// Small helper for wiring a graph by port name.
    ///
    /// Every layer has a view patch from the start. `view(_:at:)` and `property(_:of:at:)`
    /// give one a place; the view patches nobody placed are lined up to the right of the
    /// rest whenever the document is read.
    public struct Builder {
        private var storage: Document
        private var placed: Set<LayerID> = []
        /// What `property` handed out: each stands for one input of a view patch.
        private var handles: [NodeID: PortRef] = [:]
        /// Comments to draw around patches once they are all in their places.
        private var notes: [(id: UUID, text: String, around: [NodeID])] = []

        public var document: Document {
            get {
                var result = storage
                let measure = PatchRegistry.standard.with(components: storage.components).height
                result.arrangeViews(of: Set(result.screen.flattened.map(\.id)).subtracting(placed), measure: measure)
                result.separateViews(of: placed, measure: measure)
                for note in notes {
                    // Views' patches (a component's too) are moved about to keep them apart,
                    // so the comment is drawn round the patches that do the work.
                    let all = note.around.compactMap { result.graph.node(handles[$0]?.node ?? $0) }
                    let working = all.filter { $0.kind != PatchKind.view }
                    let nodes = working.isEmpty ? all : working
                    guard !nodes.isEmpty else { continue }
                    let left = nodes.map(\.position.x).min()!, top = nodes.map(\.position.y).min()!
                    let right = nodes.map { $0.position.x + PatchGrid.nodeWidth }.max()!
                    let bottom = nodes.map { $0.position.y + measure($0) }.max()!
                    result.graph.comments.append(GraphComment(
                        id: note.id, text: note.text, origin: Point2(x: left - 24, y: top - 48),
                        size: Size2(width: right - left + 48, height: bottom - top + 72)
                    ))
                }
                // Each patch goes in the level of the views it works on.
                result.settleHomes()
                return result
            }
            set {
                storage = newValue
                // The comments `note` draws are drawn again on every read.
                let drawn = Set(notes.map(\.id))
                storage.graph.comments.removeAll { drawn.contains($0.id) }
                storage.normalize()
            }
        }

        /// A screen with no size is given the iPhone 18 Pro's, as a new document is.
        public init(screen: Layer) {
            var screen = screen
            if screen.kind == .screen, screen.properties[.size] == nil {
                screen.properties[.size] = .size(ExampleStyle.device)
            }
            storage = Document(screen: screen)
            storage.normalize()
        }

        @discardableResult
        public mutating func add(
            _ kind: String,
            at position: Point2,
            name: String? = nil,
            type: PortType? = nil,
            inputs: [String: Value] = [:]
        ) -> NodeID {
            storage.graph.add(PatchNode(kind: kind, position: PatchGrid.snap(position), name: name, inputs: inputs, valueType: type))
        }

        /// Adds a patch that attaches to a layer, such as Text Input, Swipe, Pinch or Scroll.
        @discardableResult
        public mutating func attach(
            _ kind: String, to layer: LayerID, at position: Point2, inputs: [String: Value] = [:]
        ) -> NodeID {
            document.graph.add(PatchNode(kind: kind, position: PatchGrid.snap(position), inputs: inputs, layerID: layer))
        }

        @discardableResult
        public mutating func interaction(on layer: LayerID, at position: Point2) -> NodeID {
            storage.graph.add(.interaction(on: layer, position: PatchGrid.snap(position)))
        }

        /// The view patch of a layer. The first place given for it is where it goes.
        @discardableResult
        public mutating func view(_ layer: LayerID, at position: Point2? = nil) -> NodeID {
            let id = storage.graph.viewNode(layer: layer)?.id ?? storage.graph.add(.view(of: layer))
            if let position, placed.insert(layer).inserted {
                storage.graph.update(id) { $0.position = PatchGrid.snap(position) }
            }
            return id
        }

        /// An input of a layer's view patch, to connect to as port "value".
        @discardableResult
        public mutating func property(_ property: LayerProperty, of layer: LayerID, at position: Point2) -> NodeID {
            let handle = NodeID()
            handles[handle] = PortRef(node: view(layer, at: position), port: property.rawValue)
            return handle
        }

        /// A comment drawn round these patches (or `property` handles), saying what they do
        /// together. Its place is worked out once every patch has its own.
        public mutating func note(_ text: String, around nodes: [NodeID]) {
            notes.append((UUID(), text, nodes))
        }

        /// The view patch input a handle from `property` stands for.
        public func input(_ handle: NodeID) -> PortRef {
            handles[handle] ?? PortRef(node: handle, port: "value")
        }

        public mutating func connect(_ from: NodeID, _ output: String, to: NodeID, _ input: String) {
            let target = input == "value" ? handles[to] ?? PortRef(node: to, port: input) : PortRef(node: to, port: input)
            storage.graph.connect(from: PortRef(node: from, port: output), to: target)
        }

        /// One control of a design tool: its kind (`PatchKind.slider`…), its label, where
        /// its patch goes, its own values, and the inputs it is cabled into, each as a patch
        /// (or `property` handle) and an input, and the control's output that feeds it.
        public struct Control {
            public var kind: String
            public var label: String
            public var at: Point2
            public var inputs: [String: Value]
            public var drives: [(output: String, to: NodeID, input: String)]

            public init(_ kind: String, _ label: String, at: Point2, inputs: [String: Value] = [:],
                        drives: [(output: String, to: NodeID, input: String)]) {
                self.kind = kind
                self.label = label
                self.at = at
                self.inputs = inputs
                self.drives = drives
            }
        }

        /// A design tool (`docs/tools.md`): its controls, cabled into what they tune, and
        /// shown in this order beside the Viewer. A control takes over the value of what it
        /// drives, so give it the same value.
        @discardableResult
        public mutating func tool(_ name: String, _ controls: [Control]) -> UUID {
            var ids: [NodeID] = []
            var originals: [NodeID: [String: Value]] = [:]
            for control in controls {
                let id = add(control.kind, at: control.at, name: control.label, inputs: control.inputs)
                for drive in control.drives { connect(id, drive.output, to: drive.to, drive.input) }
                ids.append(id)
                // What Reset puts back: the values given, which are the design's.
                originals[id] = control.inputs.filter { !["min", "max", "step", "options"].contains($0.key) }
            }
            let tool = DesignTool(name: name, controls: ids, originals: originals)
            storage.graph.tools.append(tool)
            return tool.id
        }
    }
}
