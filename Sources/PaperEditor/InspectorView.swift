import AppKit
import PaperEngine
import PaperHost
import PaperModel
import PaperRender
import SwiftUI
import UniformTypeIdentifiers

extension ColorValue {
    var color: Color {
        Color(.sRGB, red: red, green: green, blue: blue, opacity: alpha)
    }

    init(_ color: Color) {
        let converted = NSColor(color).usingColorSpace(.sRGB) ?? .black
        self.init(
            red: converted.redComponent, green: converted.greenComponent,
            blue: converted.blueComponent, alpha: converted.alphaComponent
        )
    }
}

/// One row of the Inspector: a single input, or several that read as one thing, such as
/// Position (X and Y) or the four sides of the padding. Each input of a row keeps its own
/// port; the letters say which field is which.
struct InspectorRow: Hashable {
    let label: String?
    let inputs: [String]
    let suffixes: [String]

    static func one(_ id: String) -> InspectorRow { InspectorRow(label: nil, inputs: [id], suffixes: [""]) }
    static func group(_ label: String, _ inputs: [String], _ suffixes: [String]) -> InspectorRow {
        InspectorRow(label: label, inputs: inputs, suffixes: suffixes)
    }
}

/// The Inspector's sections and the rows in each, by port id. A row whose inputs a view
/// does not have is left out; a group keeps the ones it has.
let inspectorSections: [(title: String, symbol: String, rows: [InspectorRow])] = [
    ("Frame", "rectangle.dashed", [
        .group("Position", ["x", "y"], ["X", "Y"]),
        .group("Size", ["width", "height"], ["W", "H"]),
        .one("anchor"), .one("rotation"), .one("scale"),
    ]),
    ("In a Stack or Grid", "rectangle.split.3x1", [.one("widthMode"), .one("heightMode"), .one("absolute")]),
    ("Children", "square.grid.2x2", [
        .one("layout"), .one("axis"), .one("columns"), .one("alignment"), .one("distribution"), .one("spacing"),
        .group("Padding", ["paddingHorizontal", "paddingVertical"], ["H", "V"]),
        .group("Sides", ["paddingTop", "paddingRight", "paddingBottom", "paddingLeft"], ["T", "R", "B", "L"]),
        .one("pageSize"),
    ]),
    ("Appearance", "paintpalette", [
        .one("visible"), .one("opacity"), .one("fill"), .one("backgroundBlur"), .one("cornerRadius"),
        .group("Stroke", ["strokeColor", "strokeWidth"], ["", "W"]),
        .one("clips"),
    ]),
    ("Text", "textformat", [
        .one("text"), .one("placeholder"), .one("fontFamily"),
        .group("Size & Weight", ["fontSize", "fontWeight"], ["pt", "wt"]), .one("italic"),
        .one("textColor"), .one("textAlignment"), .one("singleLine"), .one("padding"),
    ]),
    ("Image", "photo", [.one("image")]),
    ("Video", "play.rectangle", [
        .one("video"), .one("contentMode"), .one("playing"), .one("loops"), .one("time"), .one("playbackRate"),
        .one("muted"), .one("volume"),
    ]),
    ("Symbol", "star", [.one("symbol")]),
    ("Shadow", "shadow", [.one("shadowColor"), .one("shadowRadius"), .one("shadowOffset")]),
    ("Interaction", "hand.tap", [.one("enabled")]),
]

/// SF Symbols for the choices of a property that has a few, so they can be a segmented
/// control of icons. Alignment and distribution are drawn along the stack's own axis.
func optionSymbols(for property: LayerProperty, in layer: Layer) -> [String: String]? {
    let vertical = layer.value(.axis).textValue != "Horizontal"
    switch property {
    case .layout:
        return ["None": "rectangle.dashed", "Stack": "rectangle.split.1x2", "Grid": "square.grid.2x2"]
    case .axis:
        return ["Vertical": "arrow.down", "Horizontal": "arrow.right"]
    case .alignment:
        return vertical
            ? ["Start": "align.horizontal.left", "Center": "align.horizontal.center", "End": "align.horizontal.right"]
            : ["Start": "align.vertical.top", "Center": "align.vertical.center", "End": "align.vertical.bottom"]
    case .distribution:
        return vertical
            ? ["Start": "align.vertical.top", "Center": "align.vertical.center", "End": "align.vertical.bottom", "Space Between": "distribute.vertical.center"]
            : ["Start": "align.horizontal.left", "Center": "align.horizontal.center", "End": "align.horizontal.right", "Space Between": "distribute.horizontal.center"]
    case .contentMode:
        return ["Fill": "rectangle.fill", "Fit": "rectangle.center.inset.filled"]
    case .textAlignment:
        return ["Left": "text.alignleft", "Center": "text.aligncenter", "Right": "text.alignright"]
    case .widthMode:
        return ["Fixed": "lock", "Grow": "arrow.left.and.right", "Auto": "arrow.right.and.line.vertical.and.arrow.left"]
    case .heightMode:
        return ["Fixed": "lock", "Grow": "arrow.up.and.down", "Auto": "arrow.down.and.line.horizontal.and.arrow.up"]
    default:
        return nil
    }
}

/// Edits the selected view's inputs in a standard grouped form. The dot beside an input
/// shows or hides it as a port on the view's patch; a cable can also be dropped on a row.
struct InspectorView: View {
    let store: DocumentStore
    /// The sections the person folded away, by title, remembered between launches.
    @AppStorage("inspectorCollapsedSections") private var collapsed = ""

    private func expanded(_ title: String) -> Binding<Bool> {
        Binding(
            get: { !collapsed.split(separator: "|").contains { $0 == title } },
            set: { isExpanded in
                var titles = Set(collapsed.split(separator: "|").map(String.init))
                if isExpanded { titles.remove(title) } else { titles.insert(title) }
                collapsed = titles.sorted().joined(separator: "|")
            }
        )
    }

    var body: some View {
        if let layer = store.selectedLayer {
            let inputs = layer.inputs
            Form {
                Section {
                    HStack(spacing: 10) {
                        InspectorHeaderBadge(
                            symbol: LayerRow.symbol(for: layer, holdsViews: !layer.children.isEmpty),
                            tint: Self.tint(for: layer)
                        )
                        VStack(alignment: .leading, spacing: 1) {
                            Text(layer.name)
                                .font(.headline)
                                .lineLimit(1)
                            Text(layer.isPage ? "Screen" : layer.kind == .screen ? "Device" : layer.typeName)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 2)
                    // A view, a stack, a grid and a scroll view are one thing with different
                    // settings, so one becomes another without losing its cables or children.
                    // A screen is arranged from its Arrange Children section instead.
                    if layer.kind == .view, layer.id != store.document.screen.id, !layer.isPage {
                        Picker("Type", selection: Binding(
                            get: { layer.type }, set: { store.convert(layer.id, to: $0) }
                        )) {
                            ForEach(DocumentStore.convertibleTypes, id: \.self) { Text($0.displayName).tag($0) }
                            // What an extension draws is not something to change to, but it
                            // is what this view is until it is changed.
                            if layer.type == .custom {
                                Text(store.customView(of: layer)?.name ?? ViewType.custom.displayName).tag(ViewType.custom)
                            }
                        }
                    }
                }
                if layer.isPage || (layer.kind == .screen && !layer.pages.isEmpty) {
                    Section {
                        EmptyView()
                    } footer: {
                        Text(layer.isPage
                             ? "One of the prototype's screens. It fills the device; the first screen is where the prototype starts. Draw a flow to it from a view on the Canvas."
                             : "The device the screens are shown on: its size is every screen's size, and its fill shows behind screens while they move.")
                    }
                }
                if let component = store.component(of: layer) {
                    Section {
                        ForEach(component.inputs) { port in
                            ComponentInputRow(store: store, layer: layer, port: port)
                        }
                        if let library = store.source(of: component),
                           library.changed(in: store).contains(where: { $0.id == component.id }) {
                            Button("Update Available…", systemImage: "arrow.down.circle") { store.reviewingLibrary = library }
                        }
                        Button("Edit Component", systemImage: "square.and.pencil") {
                            store.enterComponent(component.id)
                        }
                    } header: {
                        InspectorSectionHeader(title: component.name, symbol: "puzzlepiece.extension")
                    } footer: {
                        if let summary = component.summary { Text(summary) }
                    }
                }
                if let custom = layer.custom {
                    let view = store.registry.view(custom.kind)
                    Section {
                        ForEach(view?.inputs ?? []) { port in
                            CustomInputRow(store: store, layer: layer, port: port)
                        }
                    } header: {
                        InspectorSectionHeader(title: view?.name ?? ViewType.custom.displayName, symbol: "paintbrush.pointed")
                    } footer: {
                        if let patch = store.viewNode(for: layer.id), let missing = store.missingExtension(for: patch) {
                            Label("This view is drawn by the extension \(missing), which is not installed or is switched off.", systemImage: "puzzlepiece.extension")
                                .foregroundStyle(.orange)
                        } else if let view {
                            Text(view.summary.isEmpty ? "Drawn by the extension \(view.origin.name). Its inputs are ports on the view's patch." : view.summary)
                        }
                    }
                }
                if let scene = layer.scene {
                    SceneSections(store: store, layer: layer, scene: scene)
                }
                if let shader = layer.shader {
                    Section {
                        ForEach(ShaderSource.uniforms(of: shader), id: \.name) { uniform in
                            ShaderInputRow(store: store, layer: layer, uniform: uniform)
                        }
                        Button("Edit Shader…", systemImage: "chevron.left.forwardslash.chevron.right") {
                            store.editingShader = layer.id
                        }
                    } header: {
                        InspectorSectionHeader(title: "Shader", symbol: "sparkles.rectangle.stack")
                    } footer: {
                        if let problem = ShaderCompiler.error(in: shader.source) {
                            Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                        } else {
                            Text("Metal code draws this view. It can read the views inside it, and its inputs are ports on the view's patch.")
                        }
                    }
                }
                if let patch = store.viewNode(for: layer.id), let published = patch.published, !published.isEmpty {
                    Section {
                        ForEach(published) { port in
                            LabeledContent {
                                HStack(spacing: 6) {
                                    TextValueField(text: port.name) { store.renamePublished(port.id, on: patch.id, to: $0) }
                                    Button("Unpublish", systemImage: "minus.circle") { store.unpublish(port.id, on: patch.id) }
                                        .labelStyle(.iconOnly)
                                        .buttonStyle(.borderless)
                                        .foregroundStyle(.secondary)
                                }
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: port.isOutput ? "arrow.right.circle" : "arrow.left.circle")
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundStyle(.secondary)
                                        .frame(width: 14)
                                    Text(port.isOutput ? "Output" : "Input")
                                }
                            }
                        }
                    } header: {
                        InspectorSectionHeader(title: "Published Ports", symbol: "point.3.connected.trianglepath.dotted")
                    } footer: {
                        Text("Ports from inside this view that show on its patch. Step into the view and right-click a port to publish another.")
                    }
                }
                if let source = layer.source {
                    Section {
                        LabeledContent("Source") { Text(source).textSelection(.enabled) }
                    } footer: {
                        Text("Where this view comes from in code. The agent that sketched it uses this to carry your changes back.")
                    }
                }
                ForEach(inspectorSections, id: \.title) { section in
                    let rows: [(row: InspectorRow, inputs: [ViewInput], suffixes: [String])] = section.rows.compactMap { row in
                        let present = row.inputs.indices.filter { index in inputs.contains { $0.id == row.inputs[index] } }
                        guard !present.isEmpty else { return nil }
                        return (row, present.compactMap { index in inputs.first { $0.id == row.inputs[index] } }, present.map { row.suffixes[$0] })
                    }
                    if !rows.isEmpty {
                        Section(isExpanded: expanded(section.title)) {
                            ForEach(rows, id: \.row) { item in
                                if let label = item.row.label, item.inputs.count > 1 {
                                    InputGroupRow(store: store, layer: layer, label: label, inputs: item.inputs, suffixes: item.suffixes)
                                } else {
                                    InputRow(store: store, layer: layer, input: item.inputs[0])
                                }
                            }
                        } header: {
                            InspectorSectionHeader(
                                title: title(of: section.title, for: layer),
                                symbol: symbol(of: section.title, default: section.symbol, for: layer)
                            )
                        }
                    }
                }
                if layer.id != store.document.screen.id, !layer.isPage {
                    Section {
                        ForEach(ViewOutput.allCases) { output in
                            FrameOutputRow(store: store, layer: layer, output: output)
                        }
                    } header: {
                        InspectorSectionHeader(title: "Frame Outputs", symbol: "arrow.up.right.square")
                    } footer: {
                        Text("Where layout put this view on the last frame, as outputs of its patch. Click a dot to show one as a port.")
                    }
                }
            }
            .formStyle(.grouped)
            // Its own fields per view, so an address half typed for one never lands on another.
            .id(layer.id)
        } else if let patch = store.selectedPatch {
            PatchInspector(store: store, node: patch)
                // Its own fields per patch, so a name half typed for one never lands on another.
                .id(patch.id)
        } else {
            ContentUnavailableView(
                store.selectedNodes.count > 1 ? "\(store.selectedNodes.count) Patches Selected" : "No Selection",
                systemImage: store.selectedNodes.count > 1 ? "square.on.square" : "slider.horizontal.3",
                description: Text(store.selectedNodes.count > 1
                    ? "Select a single view or patch to inspect and edit its properties."
                    : "Select a view to edit its properties and choose its ports, or a patch to edit its inputs.")
            )
        }
    }

    private static func tint(for layer: Layer) -> Color {
        if layer.component != nil { return EditorColors.Palette.teal.swiftUI }
        if layer.type == .shader || layer.type == .scene { return EditorColors.Palette.indigo.swiftUI }
        return .accentColor
    }

    /// The Children section is named for what the view does with them.
    private func title(of section: String, for layer: Layer) -> String {
        if section == "Frame", layer.kind == .screen, !layer.pages.isEmpty { return "Size of Every Screen" }
        guard section == "Children" else { return section }
        if layer.isPage { return "Arrange Children" }
        switch layer.arrangement {
        case .stack: return layer.kind == .screen ? "Arrange Children" : "Stack"
        case .grid: return layer.kind == .screen ? "Arrange Children" : "Grid"
        case .scrollView: return "Scroll View"
        default: return "Arrange Children"
        }
    }

    private func symbol(of section: String, default fallback: String, for layer: Layer) -> String {
        guard section == "Children" else { return fallback }
        switch layer.arrangement {
        case .stack: return "rectangle.split.3x1"
        case .grid: return "square.grid.2x2"
        case .scrollView: return "scroll"
        default: return fallback
        }
    }
}

/// Compact semantic icon badge for the top of the View and Patch inspectors.
struct InspectorHeaderBadge: View {
    let symbol: String
    let tint: Color

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 13, weight: .semibold))
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(tint)
            .frame(width: 28, height: 28)
            .background(tint.opacity(0.14), in: .rect(cornerRadius: 7, style: .continuous))
    }
}

/// Consistent Inspector section header with a muted SF Symbol landmark.
struct InspectorSectionHeader: View {
    let title: String
    let symbol: String

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: symbol)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(EditorColors.Text.secondary.swiftUI)
            Text(title)
        }
    }
}

/// Precision port toggle indicator + label shared across Inspector rows.
/// Explicit `Image` + `Text` with semantic NSColor tokens ensures symbols always render crisply
/// in grouped macOS Forms across light mode, dark mode, and offscreen rendering.
struct PortLabel: View {
    enum PortState {
        case hidden
        case partial
        case shown
        case driven
    }

    let title: String
    let state: PortState
    @State private var isHovered = false

    private var symbolName: String {
        switch state {
        case .driven: "circle.fill"
        case .shown: "circle.inset.filled"
        case .partial: "circle.lefthalf.filled"
        case .hidden: "circle"
        }
    }

    private var dotColor: AnyShapeStyle {
        switch state {
        case .driven: AnyShapeStyle(.tint)
        case .shown, .partial:
            AnyShapeStyle(isHovered ? EditorColors.Text.primary.swiftUI : EditorColors.Text.secondary.swiftUI)
        case .hidden:
            AnyShapeStyle(isHovered ? EditorColors.Text.secondary.swiftUI : EditorColors.Text.tertiary.swiftUI)
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbolName)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(dotColor)
                .frame(width: 12, height: 12)
            Text(title)
                .foregroundStyle(state == .driven ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                .lineLimit(1)
        }
        .contentShape(.rect)
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovered)
    }
}

/// One published input of a component instance: edit its value here, or click its name to
/// show the instance's patch so a cable can drive it.
struct ComponentInputRow: View {
    let store: DocumentStore
    let layer: Layer
    let port: ComponentPort

    private var patch: PatchNode? { store.componentPatch(for: layer.id) }

    private var isDriven: Bool {
        guard let patch else { return false }
        return store.document.graph.connection(into: PortRef(node: patch.id, port: port.id)) != nil
    }

    private var value: Value {
        layer.component?.inputs[port.id]?.coerced(to: port.type) ?? port.defaultValue
    }

    var body: some View {
        LabeledContent {
            if isDriven, let patch {
                let ref = PortRef(node: patch.id, port: port.id)
                LiveValueText(store: store, style: .driven) { [store] in store.runtime?.inputValue(ref)?.summary }
            } else {
                ValueEditor(value: value, type: port.type, options: port.options, name: port.name) { new, interactive in
                    store.setComponentInput(port.id, of: layer.id, to: new, interactive: interactive)
                    if interactive { store.endInteractiveSoon("Change \(port.name)") }
                }
            }
        } label: {
            Button {
                store.revealComponentPatch(for: layer.id)
            } label: {
                PortLabel(title: port.name, state: isDriven ? .driven : patch == nil ? .hidden : .shown)
            }
            .buttonStyle(.plain)
            .help("Click to show this component's patch, to drive \(port.name) with a cable")
        }
    }
}

/// A standard control for a value of any type.
struct ValueEditor: View {
    let value: Value
    let type: PortType
    let options: [String]
    let name: String
    /// Called with the new value and whether it is one of a stream of changes.
    let set: (Value, Bool) -> Void

    var body: some View {
        switch type {
        case .number:
            NumberField(label: nil, value: value.numberValue) { set(.number($0), false) }
        case .point:
            let point = value.pointValue
            HStack(spacing: 6) {
                NumberField(label: "X", value: point.x) { set(.point(Point2(x: $0, y: point.y)), false) }
                NumberField(label: "Y", value: point.y) { set(.point(Point2(x: point.x, y: $0)), false) }
            }
        case .size:
            let size = value.sizeValue
            HStack(spacing: 6) {
                NumberField(label: "W", value: size.width) { set(.size(Size2(width: max($0, 0), height: size.height)), false) }
                NumberField(label: "H", value: size.height) { set(.size(Size2(width: size.width, height: max($0, 0))), false) }
            }
        case .color:
            ColorPicker("", selection: Binding(get: { value.colorValue.color }, set: { set(.color(ColorValue($0)), true) }))
                .labelsHidden()
        case .bool:
            Toggle("", isOn: Binding(get: { value.boolValue }, set: { set(.bool($0), false) }))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
        case .text:
            if options.isEmpty {
                TextValueField(text: value.textValue) { set(.text($0), false) }
            } else {
                // A value that is none of the choices (an HDRI a scene's Environment names)
                // is shown as one more, so the picker never shows nothing.
                let current = value.textValue
                let shown = current.isEmpty || options.contains(current) ? options : options + [current]
                Picker(name, selection: Binding(get: { current }, set: { set(.text($0), false) })) {
                    ForEach(shown, id: \.self) { Text($0).tag($0) }
                }
                .labelsHidden()
            }
        case .array where Self.coordinates(value) != nil:
            if let xyz = Self.coordinates(value) {
                HStack(spacing: 4) {
                    ForEach(0..<3, id: \.self) { axis in
                        NumberField(label: ["X", "Y", "Z"][axis], value: xyz[axis].numberValue, width: 52) { number in
                            var next = xyz
                            next[axis] = .number(number)
                            set(.array(next), false)
                        }
                    }
                }
            }
        case .pulse, .array, .json:
            Text("Connect a cable").foregroundStyle(.secondary)
        }
    }

    static func coordinates(_ value: Value) -> [Value]? {
        guard case .array(let values) = value, values.count == 3 else { return nil }
        for component in values { guard case .number = component else { return nil } }
        return values
    }
}

/// One input of the selected view: its value, and whether its patch shows it as a port.
struct InputRow: View {
    let store: DocumentStore
    let layer: Layer
    let input: ViewInput

    /// Whether a cable currently drives this input. A cable into the whole position or
    /// size drives each of its numbers too.
    private var isDriven: Bool {
        guard let patch = store.viewNode(for: layer.id) else { return false }
        let ports = input.part == nil ? [input.id] : [input.id, input.property.rawValue]
        return ports.contains { store.document.graph.connection(into: PortRef(node: patch.id, port: $0)) != nil }
    }

    private var isShown: Bool { store.showsPort(input, of: layer.id) }

    /// A stack or grid places its children, so their x and y are not theirs to set.
    private var isPlacedByParent: Bool {
        (input.part == .x || input.part == .y) && store.isPlacedByParent(layer.id)
    }

    var body: some View {
        LabeledContent {
            if isDriven {
                DrivenValue(store: store, layerID: layer.id, input: input)
            } else if input.part != nil {
                NumberField(label: nil, value: input.value(in: layer).numberValue) {
                    store.setInput(input, of: layer.id, to: .number(input.accepting($0)))
                }
                .disabled(isPlacedByParent)
                .help(isPlacedByParent ? "The stack or grid this view is in places it." : "")
            } else {
                PropertyEditor(store: store, layer: layer, property: input.property)
            }
        } label: {
            Button {
                if isDriven {
                    store.revealPropertyPatch(input.property, of: layer.id)
                } else {
                    store.setPort(input, of: layer.id, shown: !isShown)
                }
            } label: {
                PortLabel(title: input.name, state: isDriven ? .driven : isShown ? .shown : .hidden)
            }
            .buttonStyle(.plain)
            .help(isDriven
                ? "A cable drives \(input.name). Click to show it in the graph."
                : isShown ? "Click to hide the \(input.name) port on this view's patch"
                : "Click to show \(input.name) as a port on this view's patch")
        }
        .listRowBackground(store.cableDropProperty == input ? Color.accentColor.opacity(0.25) : nil)
        .background(DropTargetReporter(store: store, input: input))
    }
}

/// Several inputs that read as one, such as Position: a field for each, one label. Clicking
/// the label shows or hides all their ports at once; each field's context menu does one.
struct InputGroupRow: View {
    let store: DocumentStore
    let layer: Layer
    let label: String
    let inputs: [ViewInput]
    let suffixes: [String]

    private func isDriven(_ input: ViewInput) -> Bool {
        guard let patch = store.viewNode(for: layer.id) else { return false }
        let ports = input.part == nil ? [input.id] : [input.id, input.property.rawValue]
        return ports.contains { store.document.graph.connection(into: PortRef(node: patch.id, port: $0)) != nil }
    }

    private func isShown(_ input: ViewInput) -> Bool { store.showsPort(input, of: layer.id) }

    /// Two boxes take the width of two ordinary ones; four share it.
    private var fieldWidth: CGFloat {
        inputs.count <= 2 ? NumberField.width : (NumberField.width * 2 + 6 - CGFloat(inputs.count - 1) * 4) / CGFloat(inputs.count)
    }

    var body: some View {
        let driven = inputs.filter(isDriven)
        let allShown = inputs.allSatisfy(isShown)
        let anyShown = inputs.contains(where: isShown)
        LabeledContent {
            HStack(spacing: inputs.count <= 2 ? 6 : 4) {
                ForEach(Array(inputs.enumerated()), id: \.element) { index, input in
                    field(input, suffix: suffixes[index])
                        .overlay {
                            if store.cableDropProperty == input {
                                RoundedRectangle(cornerRadius: 6).stroke(Color.accentColor, lineWidth: 2)
                            }
                        }
                        .background(DropTargetReporter(store: store, input: input))
                        .contextMenu {
                            if isDriven(input) {
                                Button("Show \(input.name) Cable in Graph") { store.revealPropertyPatch(input.property, of: layer.id) }
                            } else {
                                Button(isShown(input) ? "Hide \(input.name) Port" : "Show \(input.name) as Port") {
                                    store.setPort(input, of: layer.id, shown: !isShown(input))
                                }
                            }
                        }
                }
            }
        } label: {
            Button {
                if let first = driven.first {
                    store.revealPropertyPatch(first.property, of: layer.id)
                } else {
                    store.transaction(allShown ? "Hide \(label) Ports" : "Show \(label) Ports") {
                        for input in inputs { store.setPort(input, of: layer.id, shown: !allShown) }
                    }
                }
            } label: {
                PortLabel(
                    title: label,
                    state: !driven.isEmpty ? .driven : allShown ? .shown : anyShown ? .partial : .hidden
                )
            }
            .buttonStyle(.plain)
            .help(!driven.isEmpty
                ? "A cable drives \(label). Click to show it in the graph."
                : allShown ? "Click to hide the \(label) ports on this view's patch"
                : "Click to show \(label) as ports on this view's patch. Right-click a field for one port.")
        }
    }

    @ViewBuilder private func field(_ input: ViewInput, suffix: String) -> some View {
        if isDriven(input) {
            DrivenValue(
                store: store,
                layerID: layer.id,
                input: input,
                suffix: inputs.count > 2 ? nil : suffix,
                width: fieldWidth
            )
        } else if input.part != nil {
            let placed = (input.part == .x || input.part == .y) && store.isPlacedByParent(layer.id)
            // Four boxes are too narrow for a letter inside each: their names are in the help.
            NumberField(label: inputs.count > 2 ? nil : suffix, value: input.value(in: layer).numberValue, width: fieldWidth) {
                store.setInput(input, of: layer.id, to: .number(input.accepting($0)))
            }
            .disabled(placed)
            .help(placed ? "The stack or grid this view is in places it." : input.name)
        } else if input.type == .number {
            NumberField(label: inputs.count > 2 ? nil : suffix, value: input.value(in: layer).numberValue, width: fieldWidth) {
                store.setProperty(input.property, of: layer.id, to: .number($0))
            }
            .help(input.name)
        } else {
            PropertyEditor(store: store, layer: layer, property: input.property)
                .help(input.name)
        }
    }
}

/// The live value of an input that the graph controls.
struct DrivenValue: View {
    let store: DocumentStore
    let layerID: LayerID
    let input: ViewInput
    var suffix: String? = nil
    var width: CGFloat? = nil

    var body: some View {
        LiveValueText(store: store, style: .driven, suffix: suffix, width: width) { [store, layerID, input] in
            store.liveValue(input.property, of: layerID).map { input.value(from: $0).summary }
        }
    }
}

/// A value read from the running prototype, drawn again a few times a second while it runs.
/// Only this leaf reads `liveTick`, so the row it is in is not built again with every tick.
struct LiveValueText: View {
    enum Style {
        /// What a cable drives an input with: tinted pill, a dash while nothing is known.
        case driven
        /// What arrives at or leaves a port: secondary, nothing while nothing is known.
        case flowing(help: String)
        /// The same, with a dash while nothing is known.
        case measured(help: String)
    }

    let store: DocumentStore
    let style: Style
    var suffix: String? = nil
    var width: CGFloat? = nil
    let value: () -> String?

    var body: some View {
        let _ = store.liveTick
        let text = value()
        switch style {
        case .driven:
            HStack(spacing: 4) {
                Text(text ?? "–")
                    .monospacedDigit()
                    .foregroundStyle(.tint)
                    .lineLimit(1)
                if let suffix, !suffix.isEmpty {
                    Spacer(minLength: 0)
                    Text(suffix)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.tint.opacity(0.65))
                }
            }
            .padding(.horizontal, 7)
            .frame(minWidth: width ?? NumberField.width, maxWidth: width, minHeight: 22, alignment: .leading)
            .background(Color.accentColor.opacity(0.10), in: .rect(cornerRadius: 5, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(Color.accentColor.opacity(0.22), lineWidth: 0.5)
            }
            .help("Driven by the patch graph")
        case let .flowing(help):
            if let text {
                Text(text).monospacedDigit().foregroundStyle(.secondary).lineLimit(1).help(help)
            }
        case let .measured(help):
            Text(text ?? "–").monospacedDigit().foregroundStyle(.secondary).lineLimit(1).help(help)
        }
    }
}

/// The position anchor as Origami shows it: the nine points of a view's bounds, joined by
/// its edges, the one in use filled. A click picks the nearest point; the X and Y beside it
/// take any other (0.25, say), which leaves none of the nine filled.
struct AnchorPicker: View {
    let anchor: Point2
    let pick: (Point2) -> Void

    static let size = CGSize(width: 64, height: 44)
    private static let dot: CGFloat = 9
    private static let presets: [(name: String, point: Point2)] = [
        ("Top Left", Point2(x: 0, y: 0)), ("Top", Point2(x: 0.5, y: 0)), ("Top Right", Point2(x: 1, y: 0)),
        ("Left", Point2(x: 0, y: 0.5)), ("Center", Point2(x: 0.5, y: 0.5)), ("Right", Point2(x: 1, y: 0.5)),
        ("Bottom Left", Point2(x: 0, y: 1)), ("Bottom", Point2(x: 0.5, y: 1)), ("Bottom Right", Point2(x: 1, y: 1)),
    ]
    @State private var hovered: Point2?

    /// Where a point of the bounds is drawn.
    private static func spot(_ point: Point2) -> CGPoint {
        let inset = dot / 2 + 0.5
        return CGPoint(
            x: inset + (size.width - 2 * inset) * point.x,
            y: inset + (size.height - 2 * inset) * point.y
        )
    }

    private static func nearest(to location: CGPoint) -> Point2 {
        presets.map(\.point).min { a, b in
            let p = spot(a), q = spot(b)
            return hypot(p.x - location.x, p.y - location.y) < hypot(q.x - location.x, q.y - location.y)
        } ?? .zero
    }

    var body: some View {
        let chosen = anchor
        let hovered = self.hovered
        Canvas { context, _ in
            // The view's edges run between the outer points and stop at each, so an empty
            // point is a ring on whatever the row is, with nothing drawn through it.
            let ring = Self.dot / 2
            let around: [Point2] = [
                Point2(x: 0, y: 0), Point2(x: 0.5, y: 0), Point2(x: 1, y: 0), Point2(x: 1, y: 0.5),
                Point2(x: 1, y: 1), Point2(x: 0.5, y: 1), Point2(x: 0, y: 1), Point2(x: 0, y: 0.5),
            ]
            var edges = Path()
            for index in around.indices {
                let a = Self.spot(around[index]), b = Self.spot(around[(index + 1) % around.count])
                let length = hypot(b.x - a.x, b.y - a.y)
                guard length > 2 * ring else { continue }
                let unit = CGPoint(x: (b.x - a.x) / length, y: (b.y - a.y) / length)
                edges.move(to: CGPoint(x: a.x + unit.x * ring, y: a.y + unit.y * ring))
                edges.addLine(to: CGPoint(x: b.x - unit.x * ring, y: b.y - unit.y * ring))
            }
            context.stroke(edges, with: .style(.secondary), lineWidth: 1)
            for preset in Self.presets {
                let center = Self.spot(preset.point)
                let circle = Path(ellipseIn: CGRect(
                    x: center.x - ring + 0.5, y: center.y - ring + 0.5, width: Self.dot - 1, height: Self.dot - 1
                ))
                if preset.point == chosen {
                    context.fill(circle, with: .color(.accentColor))
                } else {
                    context.stroke(circle, with: .style(preset.point == hovered ? .primary : .secondary), lineWidth: 1)
                }
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .contentShape(.rect)
        .onTapGesture { location in pick(Self.nearest(to: location)) }
        .onContinuousHover { phase in
            switch phase {
            case let .active(location): self.hovered = Self.nearest(to: location)
            case .ended: self.hovered = nil
            }
        }
        .help("Which point of the view its position places, counted from the same point of what it is in")
        .accessibilityRepresentation {
            // A value none of the nine names (0.25, say) shows as Custom, so something is
            // always chosen; choosing Custom again leaves the value as it is.
            let custom = !Self.presets.contains { $0.point == anchor }
            Picker("Anchor", selection: Binding(get: { anchor }, set: { if $0 != anchor { pick($0) } })) {
                ForEach(Self.presets, id: \.name) { Text($0.name).tag($0.point) }
                if custom { Text("Custom").tag(anchor) }
            }
        }
    }
}

struct PropertyEditor: View {
    let store: DocumentStore
    let layer: Layer
    let property: LayerProperty

    private var value: Value { layer.value(property) }

    private func set(_ value: Value) {
        store.setProperty(property, of: layer.id, to: value)
    }

    var body: some View {
        switch property.type {
        case .number:
            NumberField(label: nil, value: value.numberValue) { set(.number($0)) }
        case .point where property == .anchor:
            let point = value.pointValue
            // The picker beside X over Y, so the boxes keep the width every number box has.
            HStack(spacing: 6) {
                AnchorPicker(anchor: point) { set(.point($0)) }
                VStack(spacing: 4) {
                    NumberField(label: "X", value: point.x) { set(.point(Point2(x: $0, y: point.y))) }
                    NumberField(label: "Y", value: point.y) { set(.point(Point2(x: point.x, y: $0))) }
                }
            }
        case .point:
            let point = value.pointValue
            HStack(spacing: 6) {
                NumberField(label: "X", value: point.x) { set(.point(Point2(x: $0, y: point.y))) }
                NumberField(label: "Y", value: point.y) { set(.point(Point2(x: point.x, y: $0))) }
            }
        case .size:
            let size = value.sizeValue
            HStack(spacing: 6) {
                NumberField(label: "W", value: size.width) { set(.size(Size2(width: max($0, 0), height: size.height))) }
                NumberField(label: "H", value: size.height) { set(.size(Size2(width: size.width, height: max($0, 0)))) }
            }
        case .color:
            HStack(spacing: 6) {
                ColorPicker("", selection: Binding(
                    get: { value.colorValue.color },
                    set: { newColor in
                        // The picker reports continuously; fold the stream into one undo step.
                        store.setProperty(property, of: layer.id, to: .color(ColorValue(newColor)), interactive: true)
                        store.endInteractiveSoon("Change \(property.displayName)")
                    }
                ))
                .labelsHidden()
            }
        case .bool:
            Toggle("", isOn: Binding(get: { value.boolValue }, set: { set(.bool($0)) }))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
        case .text:
            if property == .image {
                ImageField(store: store, name: layer.value(.image).textValue) { name in
                    store.setProperty(.image, of: layer.id, to: .text(name))
                }
            } else if property == .fontFamily {
                FontField(family: value.textValue) { set(.text($0)) }
            } else if property == .symbol {
                SymbolField(symbol: value.textValue) { set(.text($0)) }
            } else if property == .video {
                VideoField(store: store, layer: layer)
            } else if let symbols = optionSymbols(for: property, in: layer) {
                Picker(property.displayName, selection: Binding(get: { value.textValue }, set: { set(.text($0)) })) {
                    ForEach(property.options, id: \.self) { option in
                        Label(option, systemImage: symbols[option] ?? "questionmark")
                            .labelStyle(.iconOnly)
                            .help(option)
                            .tag(option)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            } else if !property.options.isEmpty {
                Picker(property.displayName, selection: Binding(get: { value.textValue }, set: { set(.text($0)) })) {
                    ForEach(property.options, id: \.self) { Text($0).tag($0) }
                }
                .labelsHidden()
            } else {
                TextValueField(text: value.textValue) { set(.text($0)) }
            }
        case .pulse, .array, .json:
            EmptyView()
        }
    }
}

/// A compact number box that commits on Return or when focus leaves. A label, such as X
/// or W, sits inside the box after the number, as in Xcode's and Keynote's inspectors.
struct NumberField: View {
    /// The width every number box has unless a row asks for narrower ones, so boxes line up
    /// in columns down the Inspector.
    static let width: CGFloat = 76

    let label: String?
    let value: Double
    var width: CGFloat = NumberField.width
    let commit: (Double) -> Void
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField(label ?? "Value", text: $draft)
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
            .multilineTextAlignment(.leading)
            .monospacedDigit()
            .focused($focused)
            .onSubmit(apply)
            .onChange(of: focused) { _, isFocused in
                if !isFocused { apply() }
            }
            .overlay(alignment: .trailing) {
                if let label, !label.isEmpty {
                    Text(label)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.tertiary)
                        .padding(.trailing, 6)
                        .allowsHitTesting(false)
                }
            }
            .frame(width: width)
            .onAppear { draft = Value.format(value) }
            // Changed from elsewhere (undo, a drag on the canvas): the box shows it, also
            // while it has focus, so leaving it never puts back what was undone.
            .onChange(of: value) { _, newValue in draft = Value.format(newValue) }
            // The selection moved on with a number half typed: it still counts.
            .onDisappear { if focused { apply() } }
    }

    private func apply() {
        // Focus alone must not round a precise value to its displayed digits.
        guard draft != Value.format(value) else { return }
        let cleaned = draft.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)
        if let parsed = Double(cleaned), parsed.isFinite {
            if parsed != value { commit(parsed) }
            draft = Value.format(parsed)
        } else {
            draft = Value.format(value)
        }
    }
}

struct TextValueField: View {
    let text: String
    let commit: (String) -> Void
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField("Text", text: $draft)
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
            .multilineTextAlignment(.leading)
            .focused($focused)
            .onSubmit { if draft != text { commit(draft) } }
            .onChange(of: focused) { _, isFocused in
                if !isFocused, draft != text { commit(draft) }
            }
            .onAppear { draft = text }
            .onChange(of: text) { _, newValue in draft = newValue }
            .onDisappear { if focused, draft != text { commit(draft) } }
    }
}

/// Picks an image file and stores it in the document's assets.
struct ImageField: View {
    let store: DocumentStore
    let name: String
    let set: (String) -> Void

    var body: some View {
        HStack(spacing: 6) {
            Text(name.isEmpty ? "None" : name)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
            Button("Choose…") { choose() }
            if !name.isEmpty {
                Button("Clear", systemImage: "xmark.circle.fill") {
                    set("")
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Show no picture")
            }
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url, let data = AssetImport.read(url) else { return }
        set(store.addAsset(data, named: url.lastPathComponent))
    }
}

/// Picks a movie file and stores it in the document's assets, or takes a web address typed
/// into the box.
struct VideoField: View {
    let store: DocumentStore
    let layer: Layer

    var body: some View {
        HStack(spacing: 6) {
            TextValueField(text: layer.value(.video).textValue) { store.setProperty(.video, of: layer.id, to: .text($0)) }
                .help("A movie in the document, or a web address")
            Button("Choose…") { choose() }
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = VideoFiles.types
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url, let data = AssetImport.read(url) else { return }
        store.setProperty(.video, of: layer.id, to: .text(store.addAsset(data, named: url.lastPathComponent)))
    }
}

/// Tells the store where an input's row is on screen, so a cable dragged out of the Patch
/// Editor can be dropped on it.
struct DropTargetReporter: NSViewRepresentable {
    let store: DocumentStore
    let input: ViewInput

    final class Marker: NSView {
        var property: ViewInput?
        weak var store: DocumentStore?
        /// What this marker is registered as, to take back when it leaves or changes.
        private var registered: (property: ViewInput, store: DocumentStore)?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            register()
        }

        func register() {
            guard let property, let store, window != nil else {
                unregister()
                return
            }
            if let registered, registered.property != property || registered.store !== store { unregister() }
            store.propertyDropTargets[property] = { [weak self] in
                // Only the part of the row that can be seen takes a drop: a row scrolled out of
                // the Inspector is not under the pointer, whatever its frame says.
                guard let self, self.window != nil else { return nil }
                let visible = self.visibleRect
                return visible.isEmpty ? nil : self.convert(visible, to: nil)
            }
            store.propertyDropOwners[property] = ObjectIdentifier(self)
            registered = (property, store)
        }

        /// Takes back the drop target this marker registered, unless another has since.
        func unregister() {
            guard let (property, store) = registered else { return }
            registered = nil
            guard store.propertyDropOwners[property] == ObjectIdentifier(self) else { return }
            store.propertyDropTargets[property] = nil
            store.propertyDropOwners[property] = nil
        }

        isolated deinit {
            unregister()
        }
    }

    func makeNSView(context: Context) -> Marker {
        let marker = Marker()
        marker.property = input
        marker.store = store
        return marker
    }

    func updateNSView(_ marker: Marker, context: Context) {
        marker.property = input
        marker.store = store
        marker.register()
    }

    static func dismantleNSView(_ marker: Marker, coordinator: ()) {
        marker.unregister()
    }
}

/// One input of a view an extension draws: its value, or what the graph is driving it with.
struct CustomInputRow: View {
    let store: DocumentStore
    let layer: Layer
    let port: PaperEngine.Port

    private var patch: PatchNode? { store.viewNode(for: layer.id) }
    private var portID: String { CustomViewUse.portID(port.id) }

    private var isDriven: Bool {
        guard let patch else { return false }
        return store.document.graph.connection(into: PortRef(node: patch.id, port: portID)) != nil
    }

    var body: some View {
        LabeledContent {
            if isDriven, let patch {
                let ref = PortRef(node: patch.id, port: portID)
                LiveValueText(store: store, style: .driven) { [store] in store.runtime?.inputValue(ref)?.summary }
            } else {
                ValueEditor(
                    value: layer.custom?.inputs[port.id]?.coerced(to: port.type) ?? port.defaultValue,
                    type: port.type, options: port.options, name: port.name
                ) { new, interactive in
                    store.setCustomInput(port.id, of: layer.id, to: new, interactive: interactive)
                    if interactive { store.endInteractiveSoon("Change \(port.name)") }
                }
            }
        } label: {
            Text(port.name)
        }
    }
}

/// One frame output of the selected view: where layout put it, what it is cabled to, and a
/// dot that shows or hides it as a port on the view's patch.
struct FrameOutputRow: View {
    let store: DocumentStore
    let layer: Layer
    let output: ViewOutput

    var body: some View {
        let patch = store.viewNode(for: layer.id)
        let targets = patch.map { store.cableTargets(from: PortRef(node: $0.id, port: output.id)) } ?? []
        let shown = store.showsOutput(output, of: layer.id)
        LabeledContent {
            VStack(alignment: .trailing, spacing: 2) {
                LiveValueText(store: store, style: .measured(help: "Where the running prototype laid this view out")) {
                    [store, output, id = layer.id] in store.liveFrame(output, of: id)?.summary
                }
                CableTargetList(store: store, targets: targets)
            }
        } label: {
            Button {
                if targets.isEmpty { store.setOutputPort(output, of: layer.id, shown: !shown) }
            } label: {
                PortLabel(title: output.name, state: !targets.isEmpty ? .driven : shown ? .shown : .hidden)
            }
            .buttonStyle(.plain)
            .help(!targets.isEmpty ? "A cable leaves \(output.name), so it shows on the patch."
                : shown ? "Click to hide the \(output.name) output on this view's patch"
                : "Click to show \(output.name) as an output on this view's patch")
        }
    }
}

/// The inputs each cable from an output goes to, each a link that shows that patch.
struct CableTargetList: View {
    let store: DocumentStore
    let targets: [DocumentStore.CableEnd]

    var body: some View {
        ForEach(targets, id: \.self) { target in
            CableLink(store: store, end: target, word: "to")
        }
    }
}

/// The other end of a cable, as a sentence: "from Row › Tapped" or "to Card › Height",
/// the name a link that shows that patch in the graph.
struct CableLink: View {
    let store: DocumentStore
    let end: DocumentStore.CableEnd
    /// "from" for where an input's cable comes from, "to" for where an output's goes.
    let word: String

    var body: some View {
        HStack(spacing: 4) {
            Text(word).foregroundStyle(.secondary)
            Button(end.shortName) { store.revealInGraph(end.ref.node) }
                .buttonStyle(.link)
        }
        .lineLimit(1)
        .help("\(word == "from" ? "Comes from" : "Goes to") \(end.fullName). Click to show it in the graph.")
    }
}

/// The Inspector for one selected patch that is not a view: its name, its inputs as the
/// same controls the view properties use, and its outputs with their live values and where
/// they go. Edits go through the store, so each is an undo step.
struct PatchInspector: View {
    let store: DocumentStore
    let node: PatchNode

    var body: some View {
        let definition = store.registry.definition(node.kind)
        let ports = store.visiblePorts(for: node)
        let tint = Color(nsColor: definition.map { PatchStyle.color(for: $0.category) } ?? .secondaryLabelColor)
        Form {
            Section {
                HStack(spacing: 10) {
                    InspectorHeaderBadge(
                        symbol: patchSymbol(node.kind, category: definition?.category),
                        tint: tint
                    )
                    VStack(alignment: .leading, spacing: 1) {
                        Text(definition?.name ?? store.registry.defaultTitle(for: node))
                            .font(.headline)
                            .lineLimit(1)
                        if let category = definition?.category {
                            Text(category.rawValue)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 2)
                LabeledContent("Name") {
                    TextValueField(text: store.title(for: node)) { store.renamePatch(node.id, to: $0) }
                }
                if let definition, definition.isGeneric {
                    Picker("Type", selection: Binding(
                        get: { store.registry.valueType(for: node) },
                        set: { store.setValueType($0, node: node.id) }
                    )) {
                        ForEach(definition.genericTypes, id: \.self) { Text($0.displayName).tag($0) }
                    }
                }
                if let count = store.registry.variableInputCount(for: node) {
                    LabeledContent("Inputs") {
                        Stepper("\(count.count)",
                                onIncrement: count.count < count.range.upperBound ? { store.changeInputCount(of: node.id, by: 1) } : nil,
                                onDecrement: count.count > count.range.lowerBound ? { store.changeInputCount(of: node.id, by: -1) } : nil)
                    }
                }
                if let layerID = node.layerID {
                    LabeledContent("View") {
                        Button(store.document.layer(layerID)?.name ?? "Missing View") {
                            if let patch = store.viewNode(for: layerID) { store.revealInGraph(patch.id) }
                        }
                        .buttonStyle(.link)
                    }
                }
                if node.kind == PatchKind.javascript {
                    Button("Edit Script…", systemImage: "curlybraces") { store.editingScript = node.id }
                }
            } footer: {
                if let missing = store.missingExtension(for: node) {
                    Label("This patch comes from the extension \(missing), which is not installed or is switched off.", systemImage: "puzzlepiece.extension")
                        .foregroundStyle(.orange)
                } else if let summary = definition?.summary, !summary.isEmpty {
                    Text(summary)
                }
            }
            if !ports.inputs.isEmpty {
                Section {
                    ForEach(ports.inputs) { port in
                        PatchInputRow(store: store, node: node, port: port)
                    }
                } header: {
                    InspectorSectionHeader(title: "Inputs", symbol: "arrow.right.to.line")
                }
            }
            if !ports.outputs.isEmpty {
                Section {
                    ForEach(ports.outputs) { port in
                        PatchOutputRow(store: store, node: node, port: port)
                    }
                } header: {
                    InspectorSectionHeader(title: "Outputs", symbol: "arrow.turn.down.right")
                }
            }
        }
        .formStyle(.grouped)
    }
}

/// One input of the inspected patch: its value to edit, or where its cable comes from
/// and, while the prototype runs, what arrives on it.
struct PatchInputRow: View {
    let store: DocumentStore
    let node: PatchNode
    let port: PaperEngine.Port

    var body: some View {
        let ref = PortRef(node: node.id, port: port.id)
        let source = store.cableSource(into: ref)
        LabeledContent {
            if let source {
                VStack(alignment: .trailing, spacing: 2) {
                    CableLink(store: store, end: source, word: "from")
                    LiveValueText(store: store, style: .flowing(help: "What arrives while the prototype runs")) { [store, type = port.type] in
                        PatchPortValue.shown(store.liveInputValues(of: ref), type: type)
                    }
                }
            } else {
                ValueEditor(value: store.literal(for: port, of: node), type: port.type, options: store.options(for: port, of: node), name: port.name) { new, interactive in
                    store.setLiteral(new, node: node.id, port: port.id, interactive: interactive)
                    if interactive { store.endInteractiveSoon("Change \(port.name)") }
                }
            }
        } label: {
            Text(port.name).help(port.type.displayName)
        }
        .contextMenu {
            if source != nil {
                Button("Disconnect") { store.disconnect(input: ref) }
            }
        }
    }
}

/// One output of the inspected patch: where it goes, and its value while the prototype runs.
struct PatchOutputRow: View {
    let store: DocumentStore
    let node: PatchNode
    let port: PaperEngine.Port

    var body: some View {
        let ref = PortRef(node: node.id, port: port.id)
        let targets = store.cableTargets(from: ref)
        LabeledContent {
            VStack(alignment: .trailing, spacing: 2) {
                LiveValueText(store: store, style: .flowing(help: "The value while the prototype runs")) { [store, type = port.type] in
                    PatchPortValue.shown(store.liveValues(of: ref), type: type)
                }
                if targets.isEmpty {
                    Text("Not connected").foregroundStyle(.tertiary)
                } else {
                    CableTargetList(store: store, targets: targets)
                }
            }
        } label: {
            Text(port.name).help(port.type.displayName)
        }
    }
}

/// What the Inspector shows of a port's live value.
enum PatchPortValue {
    /// The value, or nil when there is nothing worth showing: the prototype is not
    /// running, or it is a pulse, which is there for a single frame and reads "–" the rest
    /// of the time.
    static func shown(_ values: [Value], type: PortType) -> String? {
        guard type != .pulse else { return nil }
        return Value.liveSummary(values)
    }
}

extension ViewInput {
    /// What a box for this input stores when given `number`: a width or height is never
    /// less than nothing.
    func accepting(_ number: Double) -> Double {
        part == .width || part == .height ? max(number, 0) : number
    }
}
