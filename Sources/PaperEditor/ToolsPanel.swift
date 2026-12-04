import AppKit
import PaperEngine
import PaperModel
import SwiftUI

/// The design tools of what is being edited, shown beside a single prototype or along the
/// bottom of each prototype in a variation deck (`docs/tools.md`): a collapsible section per
/// tool, a row per control. Every change goes through the store, so it is undone as one step
/// per drag and runs in the Viewer at once.
struct ToolsPanelView: View {
    let store: DocumentStore
    /// Compact density for bottom trays inside variation deck cells.
    var compact = false
    @State private var collapsed: Set<UUID> = []
    @State private var looseCollapsed = false

    var body: some View {
        if compact { tray } else { form }
    }

    /// The column beside a single prototype: a grouped form, as an inspector is.
    private var form: some View {
        let loose = store.document.graph.looseControls
        return Form {
            ForEach(store.tools) { tool in
                Section(isExpanded: expansion(of: tool.id)) {
                    if tool.controls.isEmpty {
                        Text("No controls yet").foregroundStyle(.secondary)
                    }
                    ForEach(tool.controls, id: \.self) { id in
                        if let node = store.document.graph.node(id) {
                            ControlRow(store: store, node: node, compact: compact)
                        }
                    }
                } header: {
                    ToolHeader(store: store, tool: tool)
                }
            }
            if !loose.isEmpty {
                Section(isExpanded: Binding(get: { !looseCollapsed }, set: { looseCollapsed = !$0 })) {
                    ForEach(loose, id: \.self) { id in
                        if let node = store.document.graph.node(id) {
                            ControlRow(store: store, node: node, compact: compact)
                        }
                    }
                } header: {
                    Text("Controls").font(PanelStyle.header).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .controlSize(.small)
        // One size for every name and value, as an inspector has: the Form's own rows and
        // the drawn ones alike.
        .font(PanelStyle.body)
        .scrollContentBackground(.hidden)
        .background(.regularMaterial)
        .background(.background.opacity(0.65))
    }


    /// A tray under one prototype of a row: the same sections and rows, in tight margins that
    /// fit a phone's width, scrolling inside the tray and fading where they pass its edges.
    private var tray: some View {
        let loose = store.document.graph.looseControls
        return ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(store.tools) { tool in
                    DisclosureGroup(isExpanded: expansion(of: tool.id)) {
                        group(tool.controls, empty: "No controls yet")
                    } label: {
                        ToolHeader(store: store, tool: tool)
                    }
                }
                if !loose.isEmpty {
                    DisclosureGroup(isExpanded: Binding(get: { !looseCollapsed }, set: { looseCollapsed = !$0 })) {
                        group(loose, empty: nil)
                    } label: {
                        Text("Controls").font(PanelStyle.header).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }
        .scrollEdgeEffectStyle(.soft, for: .vertical)
        .controlSize(.small)
        .font(PanelStyle.body)
        .background(.regularMaterial)
        .background(.background.opacity(0.65))
    }

    /// One tool's rows in the tray, in a rounded well as a form's section is.
    private func group(_ controls: [NodeID], empty: String?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if controls.isEmpty, let empty {
                Text(empty).foregroundStyle(.secondary).padding(.vertical, 6)
            }
            ForEach(Array(controls.enumerated()), id: \.element) { index, id in
                if let node = store.document.graph.node(id) {
                    if index > 0 { Divider() }
                    ControlRow(store: store, node: node, compact: true)
                        .padding(.vertical, 6)
                }
            }
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.fill.quaternary, in: RoundedRectangle(cornerRadius: PanelStyle.corner + 1, style: .continuous))
        .padding(.top, 4)
    }

    /// Whether a tool's section is open, as the standard disclosure of a `Section` reads it.
    private func expansion(of id: UUID) -> Binding<Bool> {
        Binding(
            get: { !collapsed.contains(id) },
            set: { open in if open { collapsed.remove(id) } else { collapsed.insert(id) } }
        )
    }

    /// Whether this store's document has any controls to show.
    static func hasControls(_ store: DocumentStore) -> Bool {
        !store.tools.isEmpty || !store.document.graph.looseControls.isEmpty
    }

    /// Whether this document or any variation slot in its Viewer deck has controls to show.
    static func hasAnyControls(_ store: DocumentStore) -> Bool {
        hasControls(store) || store.viewerDeck.slots.contains { hasControls($0.store) }
    }
}

/// The panel's measures: the type of an inspector, and the size of the drawn controls.
enum PanelStyle {
    static let body = Font.system(size: 12)
    static let sublabel = Font.system(size: 11)
    static let header = Font.system(size: 12, weight: .semibold)
    static let caption = Font.system(size: 10.5).monospacedDigit()
    /// The height of a drawn control (a pad, a curve), so every one sits the same.
    static let canvasHeight: CGFloat = 112
    static let compactCanvasHeight: CGFloat = 86
    static let corner: CGFloat = 7
}

/// A tool's header: name, 1-click Reset when tuned, and tool menu. The section opens and
/// closes with the standard disclosure (`Section(isExpanded:)`).
private struct ToolHeader: View {
    let store: DocumentStore
    let tool: DesignTool
    @State private var renaming = false
    @State private var name = ""

    private var changedCount: Int {
        tool.controls.reduce(0) { $0 + (store.isChanged(control: $1) ? 1 : 0) }
    }

    var body: some View {
        HStack(spacing: 6) {
            Text(tool.name)
                .font(PanelStyle.header)
                .foregroundStyle(.primary)
                .lineLimit(1)

            Spacer(minLength: 4)

            if changedCount > 0 {
                Button {
                    store.reset(tool: tool.id)
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "arrow.uturn.backward")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text("\(changedCount)")
                            .font(PanelStyle.caption.weight(.medium))
                    }
                    .foregroundStyle(.tint)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.12), in: Capsule())
                }
                .buttonStyle(.plain)
                .help("Reset \(changedCount) changed \(changedCount == 1 ? "control" : "controls") to design values")
            }

            Menu {
                Button("Rename…") {
                    name = tool.name
                    renaming = true
                }
                Button("Show in Graph") {
                    if let first = tool.controls.first { store.revealInGraph(first) }
                }
                .disabled(tool.controls.isEmpty)
                Button("Reset All to Design Values") { store.reset(tool: tool.id) }
                    .disabled(changedCount == 0)
                Divider()
                Button("Remove and Keep Values") { store.removeTool(tool.id, keepValues: true) }
                Button("Remove and Restore Values") { store.removeTool(tool.id, keepValues: false) }
            } label: {
                Image(systemName: "ellipsis")
                    .foregroundStyle(.secondary)
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Rename, reset or remove this tool")
        }
        .alert("Rename Tool", isPresented: $renaming) {
            TextField("Name", text: $name)
            Button("Rename") { store.renameTool(tool.id, to: name) }
            Button("Cancel", role: .cancel) {}
        }
    }
}

/// One control: the standard control for its kind, or what arrives on its cable when its
/// own value is fed from elsewhere.
struct ControlRow: View {
    let store: DocumentStore
    let node: PatchNode
    var compact = false
    @State private var dragging = false
    @State private var hovered = false
    @State private var editingRange = false

    private var label: String { store.label(ofControl: node) }
    private var ports: NodePorts { store.registry.ports(for: node) }
    private var changed: Bool { store.isChanged(control: node.id) }
    private var hasEditableRange: Bool { node.kind == PatchKind.slider || node.kind == PatchKind.stepper }

    /// The control's name, with a 1-click reset indicator when tuned away from the design value.
    private var title: some View {
        ControlTitle(text: label, changed: changed, hovered: hovered) {
            store.reset(control: node.id)
        }
    }

    private func value(_ port: String) -> Value {
        ports.input(port).map { store.registry.literal(for: $0, of: node) } ?? .number(0)
    }
    private func number(_ port: String) -> Double { value(port).numberValue }
    private func originalNumber(_ port: String) -> Double? {
        store.original(ofControl: node.id)?[port]?.numberValue
    }
    private func cabled(_ port: String) -> Bool {
        store.document.graph.connections.contains { $0.to == PortRef(node: node.id, port: port) }
    }

    /// Writes a value as a drag step: one undo step when the drag ends.
    private func drag(_ port: String, _ value: Value) {
        store.setLiteral(value, node: node.id, port: port, interactive: true)
        if !dragging { store.endInteractiveSoon("Change \(label)") }
    }

    private func set(_ port: String, _ value: Value) {
        store.setLiteral(value, node: node.id, port: port)
    }

    /// Sets all four Bézier handles at once, as one step.
    private func setCurve(_ bezier: CubicBezier) {
        store.transaction("Change \(label)") {
            for (port, n) in [("x1", bezier.x1), ("y1", bezier.y1), ("x2", bezier.x2), ("y2", bezier.y2)] {
                store.setLiteral(.number(n), node: node.id, port: port)
            }
        }
    }

    /// Sets both spring parameters at once, as one step.
    private func setSpring(response: Double, damping: Double) {
        store.transaction("Change \(label)") {
            store.setLiteral(.number(response), node: node.id, port: "response")
            store.setLiteral(.number(damping), node: node.id, port: "damping")
        }
    }

    private func editing(_ began: Bool) {
        // A change still ending (a color picked a moment ago) is its own step, not this drag's.
        if began { store.beginGesture() }
        dragging = began
        if began {
            // Clear the highlight overlay while dragging so the user can visually judge the change cleanly.
            if store.toolHighlight?.control == node.id { store.toolHighlight = nil }
        } else {
            store.endInteractive("Change \(label)")
            if hovered { store.toolHighlight = store.reach(ofControl: node.id) }
        }
    }

    var body: some View {
        Group {
            if !PatchKind.watchers.contains(node.kind), ports.inputs.contains(where: { cabled($0.id) }) {
                LabeledContent(label) { ControlLiveValue(store: store, ref: PortRef(node: node.id, port: ports.outputs.first?.id ?? "value")) }
                    .help("This control's value comes from a cable")
            } else {
                control
            }
        }
        // A row taken away mid-drag (an undo, the assistant) ends its drag.
        .onDisappear {
            if dragging { editing(false) }
            if store.toolHighlight?.control == node.id { store.toolHighlight = nil }
        }
        // The pointer on a control lights up what it changes, in the graph and the Viewer
        // (suppressed during an active drag so the blue outline does not obscure visual tuning).
        .onHover { inside in
            hovered = inside
            if inside {
                if !dragging { store.toolHighlight = store.reach(ofControl: node.id) }
            } else if store.toolHighlight?.control == node.id {
                store.toolHighlight = nil
            }
        }
        .popover(isPresented: $editingRange, arrowEdge: .leading) {
            RangeEditorPopover(
                title: label,
                range: ControlRange(min: number("min"), max: number("max"), step: number("step")),
                unit: store.unit(ofControl: node.id),
                onApply: { low, high, step in
                    store.setRange(min: low, max: high, step: step, of: node.id)
                    editingRange = false
                },
                onCancel: { editingRange = false }
            )
        }
        .contextMenu {
            Button("Reset to Design Value") { store.reset(control: node.id) }
                .disabled(!changed)
            if hasEditableRange {
                Button("Edit Range…") { editingRange = true }
            }
            Button("Show in Graph") { store.revealInGraph(node.id) }
            Divider()
            Button("Remove and Keep Value") { store.removeControl(node.id, keepValue: true) }
            Button("Remove and Restore Value") { store.removeControl(node.id, keepValue: false) }
        }
    }

    @ViewBuilder private var control: some View {
        switch node.kind {
        case PatchKind.slider:
            let range = ControlRange(min: number("min"), max: number("max"), step: number("step"))
            NumberSlider(
                label: label, changed: changed, hovered: hovered, value: number("value"),
                original: originalNumber("value"), range: range, unit: store.unit(ofControl: node.id),
                onReset: { store.reset(control: node.id) },
                onEditing: editing, onType: { store.type($0, into: node.id) }
            ) { drag("value", .number($0)) }
        case PatchKind.stepper:
            let range = ControlRange(min: number("min"), max: number("max"), step: max(number("step"), 0.0001))
            let unit = store.unit(ofControl: node.id)
            LabeledContent {
                HStack(spacing: 4) {
                    ControlNumberField(value: number("value"), unit: unit) { store.type($0, into: node.id) }
                    Stepper(
                        "",
                        value: Binding(get: { number("value") }, set: { set("value", .number(range.fit($0))) }),
                        in: min(range.min, range.max)...max(range.min, range.max), step: range.step
                    )
                    .labelsHidden()
                }
            } label: { title }
        case PatchKind.toggle:
            // The name (and its reset button) sits outside the switch, so a click on reset
            // does not also flip it.
            LabeledContent {
                Toggle("", isOn: Binding(get: { value("value").boolValue }, set: { set("value", .bool($0)) }))
                    .labelsHidden()
            } label: { title }
        case PatchKind.colorControl:
            let current = value("value").colorValue
            LabeledContent {
                HStack(spacing: 6) {
                    ControlHexField(color: current) { parsed in
                        store.transaction("Change \(label)") { set("value", .color(parsed)) }
                    }
                    ColorPicker("", selection: Binding(
                        get: { current.color },
                        set: { drag("value", .color(ColorValue($0))) }
                    ))
                    .labelsHidden()
                }
            } label: { title }
        case PatchKind.picker:
            let options = PatchKind.choices(value("options").textValue)
            let picker = Picker(selection: Binding(get: { value("value").textValue }, set: { set("value", .text($0)) })) {
                ForEach(options, id: \.self) { Text($0).tag($0) }
            } label: { title }
            if ControlPickerLayout.usesSegmented(options: options) {
                VStack(alignment: .leading, spacing: 6) {
                    title
                    picker.labelsHidden().pickerStyle(.segmented).frame(maxWidth: .infinity)
                }
            } else {
                picker.pickerStyle(.menu)
            }
        case PatchKind.textControl:
            ControlTextField(title: title, text: value("value").textValue) { set("value", .text($0)) }
        case PatchKind.pad:
            let point = value("value").pointValue
            let low = value("min").pointValue
            let high = value("max").pointValue
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 4) {
                    title
                    Spacer(minLength: 4)
                    HStack(spacing: 3) {
                        HStack(spacing: 1) {
                            Text("X").font(PanelStyle.caption).foregroundStyle(.tertiary).fixedSize()
                            ControlNumberField(value: point.x, unit: nil, width: 42) { nx in
                                store.transaction("Change \(label)") { set("value", .point(Point2(x: nx, y: point.y))) }
                            }
                        }
                        HStack(spacing: 1) {
                            Text("Y").font(PanelStyle.caption).foregroundStyle(.tertiary).fixedSize()
                            ControlNumberField(value: point.y, unit: nil, width: 42) { ny in
                                store.transaction("Change \(label)") { set("value", .point(Point2(x: point.x, y: ny))) }
                            }
                        }
                    }
                    .fixedSize()
                }
                XYPad(
                    point: point, low: low, high: high, compact: compact,
                    onReset: {
                        if store.original(ofControl: node.id) != nil {
                            store.reset(control: node.id)
                        } else {
                            let mid = Point2(x: (low.x + high.x) / 2, y: (low.y + high.y) / 2)
                            store.transaction("Center \(label)") { set("value", .point(mid)) }
                        }
                    },
                    onEditing: editing
                ) { drag("value", .point($0)) }
            }
        case PatchKind.springControl:
            let response = number("response"), damping = number("damping")
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    title
                    Spacer(minLength: 4)
                    Menu {
                        ForEach(SpringPreset.all, id: \.name) { preset in
                            Button {
                                setSpring(response: preset.response, damping: preset.damping)
                            } label: {
                                Text("\(preset.name)  (\(Value.format(preset.response)) s, \(Value.format(preset.damping)))")
                            }
                        }
                    } label: {
                        Text(SpringPreset.name(response: response, damping: damping) ?? "Custom")
                            .font(PanelStyle.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("Choose a spring preset")
                }
                SpringCurveView(
                    response: response, damping: damping, compact: compact,
                    onEditing: editing,
                    onChange: { r, d in
                        drag("response", .number(r))
                        drag("damping", .number(d))
                    }
                )
                VStack(alignment: .leading, spacing: 4) {
                    NumberSlider(
                        label: "Response", secondary: true,
                        value: response, original: originalNumber("response"),
                        range: ControlRange(min: 0.05, max: 2, step: 0.01),
                        unit: .seconds, onEditing: editing,
                        onType: { store.type($0, into: node.id, port: "response") }
                    ) { drag("response", .number($0)) }
                    NumberSlider(
                        label: "Damping", secondary: true,
                        value: damping, original: originalNumber("damping"),
                        range: ControlRange(min: 0.1, max: 1.5, step: 0.01),
                        onEditing: editing,
                        onType: { store.type($0, into: node.id, port: "damping") }
                    ) { drag("damping", .number($0)) }
                }
                .padding(.top, 2)
            }
        case PatchKind.curve:
            VStack(alignment: .leading, spacing: 6) {
                let bezier = CubicBezier(x1: number("x1"), y1: number("y1"), x2: number("x2"), y2: number("y2"))
                HStack(spacing: 6) {
                    title
                    Spacer(minLength: 4)
                    Menu {
                        ForEach(CurvePreset.all, id: \.name) { preset in
                            Button(preset.name) { setCurve(preset.bezier) }
                        }
                    } label: {
                        Text(CurvePreset.name(of: bezier) ?? CurvePreset.numbers(of: bezier))
                            .font(PanelStyle.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("Choose a timing curve preset")
                }
                BezierEditor(
                    bezier: bezier, compact: compact,
                    onEditing: editing
                ) { next in
                    for (port, n) in [("x1", next.x1), ("y1", next.y1), ("x2", next.x2), ("y2", next.y2)] {
                        drag(port, .number((n * 100).rounded() / 100))
                    }
                }
            }
        case PatchKind.graph:
            VStack(alignment: .leading, spacing: 6) {
                LabeledContent(label) { ControlLiveValue(store: store, ref: PortRef(node: node.id, port: "value")) }
                LiveGraphView(store: store, ref: PortRef(node: node.id, port: "value"), low: number("min"), high: number("max"), compact: compact)
            }
        case PatchKind.prompt:
            PromptEditor(label: label, title: title, text: value("value").textValue, compact: compact) { text, done in
                store.setLiteral(.text(text), node: node.id, port: "value", interactive: true)
                if done { store.endInteractive("Edit \(label)") } else { store.endInteractiveSoon("Edit \(label)") }
            }
        case PatchKind.button:
            ControlButton(label: label, running: store.runtime != nil) { store.runtime?.press(control: node.id) }
        case PatchKind.samples:
            SamplesRow(
                title: title, written: value("samples").textValue,
                samples: PatchKind.samples(value("samples").textValue), index: number("index"),
                select: { target in
                    let count = PatchKind.samples(value("samples").textValue).count
                    guard count > 0 else { return }
                    let clamped = ((target % count) + count) % count
                    store.transaction("Select Sample") {
                        store.setLiteral(.number(Double(clamped)), node: node.id, port: "index")
                    }
                },
                edit: { text in
                    store.transaction("Edit \(label)") { store.setLiteral(.text(text), node: node.id, port: "samples") }
                }
            )
        case PatchKind.monitor:
            MonitorView(store: store, label: label, title: title, ref: PortRef(node: node.id, port: "value"), compact: compact)
        default:
            LabeledContent(label) { Text(node.kind).foregroundStyle(.secondary) }
        }
    }
}

/// Decides when a Picker's choices fit cleanly as segments versus a pop-up menu.
enum ControlPickerLayout {
    static func usesSegmented(options: [String]) -> Bool {
        guard options.count >= 2, options.count <= 3 else { return false }
        let total = options.reduce(0) { $0 + $1.count }
        return total <= 24 && options.allSatisfy { $0.count <= 10 }
    }
}

/// A slider with its name, editable value pill, and optional original-value tick marker.
struct NumberSlider: View {
    let label: String
    var changed = false
    var hovered = false
    var secondary = false
    let value: Double
    var original: Double? = nil
    let range: ControlRange
    var unit: ControlUnit?
    var onReset: (() -> Void)? = nil
    let onEditing: (Bool) -> Void
    /// A number typed into the value, in the control's own terms.
    var onType: ((Double) -> Void)?
    let onChange: (Double) -> Void

    var body: some View {
        let low = min(range.min, range.max), high = max(range.min, range.max)
        let span = high > low ? high - low : 1
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                ControlTitle(text: label, changed: changed, hovered: hovered, secondary: secondary, onReset: onReset)
                Spacer(minLength: 4)
                if let onType {
                    ControlNumberField(value: value, unit: unit, onCommit: onType)
                } else {
                    Text(unit?.format(value) ?? Value.format(value))
                        .font(secondary ? PanelStyle.sublabel.monospacedDigit() : PanelStyle.body.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            Slider(
                value: Binding(get: { min(max(value, low), high) }, set: { onChange(range.fit($0)) }),
                in: low...(high > low ? high : low + 1),
                onEditingChanged: onEditing
            )
            .labelsHidden()
            .overlay(alignment: .bottomLeading) {
                if let original, abs(original - value) > 1e-9, original >= low, original <= high {
                    GeometryReader { geometry in
                        let inset: CGFloat = 9
                        let usable = max(geometry.size.width - inset * 2, 1)
                        let fraction = ((original - low) / span).clampedFinite(0...1)
                        Capsule()
                            .fill(Color.accentColor.opacity(0.6))
                            .frame(width: 2, height: 4)
                            .position(x: inset + usable * fraction, y: geometry.size.height - 1)
                    }
                    .allowsHitTesting(false)
                }
            }
        }
    }
}

/// A control's name, with an interactive changed indicator: a crisp accent dot at rest that
/// becomes a 1-click Reset button on hover (or directly clickable at any time).
struct ControlTitle: View {
    let text: String
    let changed: Bool
    var hovered = false
    var secondary = false
    var onReset: (() -> Void)? = nil
    @State private var badgeHovered = false

    var body: some View {
        HStack(spacing: 5) {
            Text(text)
                .font(secondary ? PanelStyle.sublabel : PanelStyle.body)
                .foregroundStyle(secondary ? .secondary : .primary)
                .lineLimit(1)
                .layoutPriority(1)
            if changed {
                if let onReset {
                    Button(action: onReset) {
                        Group {
                            if hovered || badgeHovered {
                                Image(systemName: "arrow.uturn.backward")
                                    .font(.system(size: 8.5, weight: .bold))
                                    .foregroundStyle(.tint)
                                    .frame(width: 14, height: 14)
                                    .background(Color.accentColor.opacity(badgeHovered ? 0.22 : 0.13), in: Circle())
                            } else {
                                Circle()
                                    .fill(.tint)
                                    .frame(width: 6, height: 6)
                                    .frame(width: 14, height: 14)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .onHover { badgeHovered = $0 }
                    .help("Changed from design value — click to reset")
                    .accessibilityLabel("Reset \(text) to design value")
                } else {
                    Circle().fill(.tint).frame(width: 6, height: 6)
                        .help("Changed from the design's value")
                        .accessibilityLabel("Changed")
                }
            }
        }
    }
}

/// A number shown with its unit that invites clicking and typing via a subtle hover pill and
/// focus border. Return or clicking away commits; Escape cancels.
struct ControlNumberField: View {
    let value: Double
    let unit: ControlUnit?
    var width: CGFloat = 72
    let onCommit: (Double) -> Void
    @State private var draft = ""
    /// What the field held when it was clicked into: leaving it as it was writes nothing.
    @State private var opened = ""
    @State private var cancelled = false
    @State private var hovered = false
    @FocusState private var focused: Bool

    private var shown: String { unit?.format(value) ?? Value.format(value) }

    /// The number in full, to edit: 0.333 stays 0.333, where the display shows 0.33.
    private var exact: String {
        let scaled = value * (unit?.scale ?? 1)
        guard scaled.isFinite else { return "0" }
        let rounded = (scaled * 1e9).rounded() / 1e9
        return rounded == rounded.rounded() && abs(rounded) < 1e15 ? String(rounded.whole) : String(rounded)
    }

    var body: some View {
        TextField("Value", text: $draft)
            .labelsHidden()
            .textFieldStyle(.plain)
            .multilineTextAlignment(.trailing)
            .monospacedDigit()
            .foregroundStyle(focused ? .primary : hovered ? .primary : .secondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .frame(width: width)
            .background {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(focused
                        ? Color(nsColor: .textBackgroundColor)
                        : hovered ? Color.primary.opacity(0.06) : .clear)
                    .overlay {
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .strokeBorder(focused
                                ? Color.accentColor.opacity(0.75)
                                : hovered ? Color.primary.opacity(0.10) : .clear, lineWidth: 1)
                    }
            }
            .focused($focused)
            .onHover { hovered = $0 }
            .onAppear { draft = shown }
            .onChange(of: shown) { _, now in if !focused { draft = now } }
            .onChange(of: focused) { _, now in
                if now {
                    draft = exact
                    opened = draft
                    cancelled = false
                } else {
                    commit()
                }
            }
            .onSubmit { commit() }
            .onExitCommand {
                cancelled = true
                draft = shown
                focused = false
            }
            .help("Click to type a value")
    }

    private func commit() {
        defer { cancelled = false }
        guard !cancelled, draft != opened else {
            draft = shown
            return
        }
        let parsed = (unit ?? ControlUnit(suffix: "", scale: 1)).parse(draft)
        if let parsed, parsed != value { onCommit(parsed) }
        draft = unit?.format(parsed ?? value) ?? Value.format(parsed ?? value)
    }
}

/// Editable `#RRGGBB` / `#RRGGBBAA` readout beside a Color Well.
private struct ControlHexField: View {
    let color: ColorValue
    let onCommit: (ColorValue) -> Void
    @State private var draft = ""
    @State private var hovered = false
    @FocusState private var focused: Bool

    var body: some View {
        TextField("#RRGGBB", text: $draft)
            .labelsHidden()
            .textFieldStyle(.plain)
            .font(PanelStyle.caption.monospaced())
            .multilineTextAlignment(.trailing)
            .foregroundStyle(focused || hovered ? .primary : .secondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .frame(width: 78)
            .background {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(focused
                        ? Color(nsColor: .textBackgroundColor)
                        : hovered ? Color.primary.opacity(0.06) : .clear)
                    .overlay {
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .strokeBorder(focused
                                ? Color.accentColor.opacity(0.75)
                                : hovered ? Color.primary.opacity(0.10) : .clear, lineWidth: 1)
                    }
            }
            .focused($focused)
            .onHover { hovered = $0 }
            .onAppear { draft = color.hex }
            .onChange(of: color.hex) { _, now in if !focused { draft = now } }
            .onChange(of: focused) { _, now in if !now { commit() } }
            .onSubmit { commit() }
            .onExitCommand {
                draft = color.hex
                focused = false
            }
            .help("Click to edit hex color")
    }

    private func commit() {
        if let parsed = ColorValue(hex: draft), parsed != color {
            onCommit(parsed)
            draft = parsed.hex
        } else {
            draft = color.hex
        }
    }
}

/// Compact popover for editing a slider or stepper's Min, Max, and Step directly from the Viewer.
private struct RangeEditorPopover: View {
    let title: String
    let range: ControlRange
    let unit: ControlUnit?
    let onApply: (Double, Double, Double) -> Void
    let onCancel: () -> Void
    @State private var minText = ""
    @State private var maxText = ""
    @State private var stepText = ""

    private var scale: Double { unit?.scale ?? 1 }
    /// The number at full precision, not the two places `Value.format` shows: Apply writes
    /// every field back, so one the person did not touch must read back as it was.
    private func display(_ value: Double) -> String {
        let scaled = value * scale
        guard scaled.isFinite else { return "0" }
        let rounded = (scaled * 1e9).rounded() / 1e9
        return rounded == rounded.rounded() && abs(rounded) < 1e15 ? String(rounded.whole) : String(rounded)
    }
    private func parse(_ text: String, fallback: Double) -> Double {
        (unit ?? ControlUnit(suffix: "", scale: 1)).parse(text) ?? fallback
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("\(title) Range")
                .font(PanelStyle.header)
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
                GridRow {
                    Text("Min").font(PanelStyle.sublabel).foregroundStyle(.secondary)
                    TextField("Min", text: $minText).textFieldStyle(.roundedBorder).monospacedDigit().frame(width: 96)
                }
                GridRow {
                    Text("Max").font(PanelStyle.sublabel).foregroundStyle(.secondary)
                    TextField("Max", text: $maxText).textFieldStyle(.roundedBorder).monospacedDigit().frame(width: 96)
                }
                GridRow {
                    Text("Step").font(PanelStyle.sublabel).foregroundStyle(.secondary)
                    TextField("0 = smooth", text: $stepText).textFieldStyle(.roundedBorder).monospacedDigit().frame(width: 96)
                }
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel)
                Button("Apply") {
                    onApply(
                        parse(minText, fallback: range.min),
                        parse(maxText, fallback: range.max),
                        parse(stepText, fallback: range.step)
                    )
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .controlSize(.small)
        .padding(12)
        .onAppear {
            minText = display(range.min)
            maxText = display(range.max)
            stepText = display(range.step)
        }
    }
}

/// A text field that writes its text when Return is pressed or it loses focus: its name
/// on the left, a field that looks like one on the right.
private struct ControlTextField<Title: View>: View {
    let title: Title
    let text: String
    let onCommit: (String) -> Void
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        LabeledContent {
            TextField("Text", text: $draft)
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: 150)
                .focused($focused)
                .onSubmit { onCommit(draft) }
                .onChange(of: focused) { _, now in if !now, draft != text { onCommit(draft) } }
                .onAppear { draft = text }
                .onChange(of: text) { _, new in if !focused { draft = new } }
        } label: { title }
    }
}

// MARK: Controls for designs with AI

/// A small copy button that flashes a green checkmark for a moment after copying.
private struct CopyFeedbackButton: View {
    let text: String
    var help = "Copy"
    @State private var copied = false

    var body: some View {
        Button(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            copied = true
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1.2))
                copied = false
            }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .foregroundStyle(copied ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary))
        .help(copied ? "Copied" : help)
    }
}

/// A prompt over several lines: a system prompt, instructions. Its size in words and,
/// roughly, in tokens (a token is about four characters of English), and a larger editor.
/// Typing is one undo step a pause; leaving the field ends it.
struct PromptEditor<Title: View>: View {
    let label: String
    let title: Title
    let text: String
    var compact = false
    /// The text, and whether the edit is over.
    let onChange: (String, Bool) -> Void
    @State private var draft = ""
    @State private var expanded = false
    @FocusState private var focused: Bool

    static func measure(_ text: String) -> String {
        let tokens = (Double(text.count) / 4).rounded(.up).whole
        return "~\(tokens) tok"
    }

    private var wordCount: Int {
        draft.split { $0.isWhitespace || $0.isNewline }.count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                title
                Spacer()
                Text(Self.measure(draft)).font(PanelStyle.caption).foregroundStyle(.secondary)
                    .help("\(wordCount) words; a token is about four characters")
                Button("Edit in a Larger Window", systemImage: "arrow.up.left.and.arrow.down.right") { expanded = true }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help("Edit in a larger window")
                    .popover(isPresented: $expanded, arrowEdge: .leading) {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                Text(label).font(PanelStyle.header)
                                Spacer()
                                Text("\(wordCount) words · \(Self.measure(draft))")
                                    .font(PanelStyle.caption)
                                    .foregroundStyle(.secondary)
                                if !draft.isEmpty {
                                    CopyFeedbackButton(text: draft, help: "Copy prompt")
                                }
                            }
                            editor(minHeight: 300, maxHeight: 420)
                            HStack {
                                Spacer()
                                Button("Done") { expanded = false }
                                    .keyboardShortcut(.defaultAction)
                            }
                        }
                        .frame(width: 440)
                        .padding(12)
                    }
            }
            editor(minHeight: compact ? 64 : 84, maxHeight: compact ? 104 : 136)
        }
        .onAppear { draft = text }
        .onChange(of: text) { _, now in if !focused, !expanded { draft = now } }
    }

    private func editor(minHeight: CGFloat, maxHeight: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            TextEditor(text: $draft)
                .font(.system(size: 12))
                .scrollContentBackground(.hidden)
                .padding(6)
                .focused($focused)
                .onChange(of: draft) { _, now in if now != text { onChange(now, false) } }
                .onChange(of: focused) { _, now in if !now { onChange(draft, true) } }
            if draft.isEmpty {
                Text("Enter prompt…")
                    .font(.system(size: 12))
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 8)
                    .allowsHitTesting(false)
            }
        }
        .frame(minHeight: minHeight, maxHeight: maxHeight)
        .background(Canvas2.well(focused: focused))
    }
}

/// A button across the column that fires its control's pulse in the running prototype.
struct ControlButton: View {
    let label: String
    let running: Bool
    let press: () -> Void

    var body: some View {
        Button(action: press) {
            Text(label).frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .controlSize(.regular)
        .disabled(!running)
        .help(running ? "Press it in the running prototype" : "Open the Viewer to press it")
    }
}

/// Inputs to try one after another: clickable picker to jump directly to any sample,
/// previous/next arrows, and an inline editor popover.
struct SamplesRow<Title: View>: View {
    let title: Title
    /// The samples as written, rules and all, which the editor opens.
    let written: String
    let samples: [String]
    let index: Double
    let select: (Int) -> Void
    let edit: (String) -> Void
    @State private var editing = false
    @State private var draft = ""

    var body: some View {
        let count = samples.count
        let at = count == 0 ? 0 : ((index.whole % count) + count) % count
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                title
                Spacer()
                Text(count == 0 ? "None" : "\(at + 1) of \(count)").font(PanelStyle.caption).foregroundStyle(.secondary)
                Button("Edit Samples", systemImage: "list.bullet") {
                    draft = written
                    editing = true
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help("Edit the samples: one a line, or separated by lines of ---")
                .popover(isPresented: $editing, arrowEdge: .leading) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("One sample a line, or separated by lines of ---").font(PanelStyle.caption).foregroundStyle(.secondary)
                        TextEditor(text: $draft)
                            .font(.system(size: 12))
                            .scrollContentBackground(.hidden)
                            .padding(6)
                            .frame(width: 400, height: 240)
                            .background(Canvas2.well())
                        HStack {
                            Spacer()
                            Button("Cancel", role: .cancel) { editing = false }
                            Button("Save") {
                                edit(draft)
                                editing = false
                            }
                            .keyboardShortcut(.defaultAction)
                        }
                    }
                    .padding(12)
                }
            }
            HStack(spacing: 4) {
                Button("Previous Sample", systemImage: "chevron.left") { select(at - 1) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .disabled(count < 2)
                if count > 1 {
                    Menu {
                        ForEach(Array(samples.enumerated()), id: \.offset) { offset, sample in
                            Button {
                                select(offset)
                            } label: {
                                let preview = sample.replacingOccurrences(of: "\n", with: " ")
                                if offset == at {
                                    Label("\(offset + 1). \(preview)", systemImage: "checkmark")
                                } else {
                                    Text("\(offset + 1). \(preview)")
                                }
                            }
                        }
                    } label: {
                        Text(samples[at])
                            .font(PanelStyle.body)
                            .lineLimit(3)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(Canvas2.well())
                    .help("Click to jump to any sample")
                } else {
                    sampleBox(text: count == 0 ? "No samples" : samples[0], muted: count == 0)
                }
                Button("Next Sample", systemImage: "chevron.right") { select(at + 1) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .disabled(count < 2)
            }
        }
    }

    private func sampleBox(text: String, muted: Bool) -> some View {
        Text(text)
            .font(PanelStyle.body)
            .foregroundStyle(muted ? .tertiary : .primary)
            .lineLimit(3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(Canvas2.well())
    }
}

/// What passes through a Value Monitor as the prototype runs: a model's answer as it
/// streams, JSON laid out to read, with length, copy confirmation, and an expand popover.
struct MonitorView<Title: View>: View {
    let store: DocumentStore
    var label = "Value Monitor"
    let title: Title
    let ref: PortRef
    var compact = false

    static func text(of value: Value) -> String {
        switch value {
        case .object, .array:
            let plain = AssistantToolbox.plain(value)
            guard JSONSerialization.isValidJSONObject(plain),
                  let data = try? JSONSerialization.data(withJSONObject: plain, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            else { return value.textValue }
            return String(decoding: data, as: UTF8.self)
        default:
            return ControlLiveValue.format(value)
        }
    }

    private static func formatCount(_ count: Int) -> String {
        if count >= 1000 {
            let k = (Double(count) / 100).rounded() / 10
            return "\(Value.format(k))k chars"
        }
        return "\(count) \(count == 1 ? "char" : "chars")"
    }

    @State private var feed = MonitorFeed()
    @State private var expanded = false

    var body: some View {
        let text = feed.text
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                title
                Spacer()
                if !text.isEmpty {
                    Text(Self.formatCount(text.count)).font(PanelStyle.caption).foregroundStyle(.secondary)
                    CopyFeedbackButton(text: text, help: "Copy what it shows")
                    Button("Inspect in a Larger Window", systemImage: "arrow.up.left.and.arrow.down.right") { expanded = true }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                        .help("Inspect in a larger window")
                        .popover(isPresented: $expanded, arrowEdge: .leading) {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(spacing: 8) {
                                    Text(label).font(PanelStyle.header)
                                    Spacer()
                                    Text(Self.formatCount(text.count))
                                        .font(PanelStyle.caption)
                                        .foregroundStyle(.secondary)
                                    CopyFeedbackButton(text: text, help: "Copy what it shows")
                                }
                                ScrollView {
                                    Text(text)
                                        .font(.system(size: 11.5, design: .monospaced))
                                        .textSelection(.enabled)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(10)
                                }
                                .frame(width: 460, height: 320)
                                .background(Canvas2.well())
                                HStack {
                                    Spacer()
                                    Button("Done") { expanded = false }
                                        .keyboardShortcut(.defaultAction)
                                }
                            }
                            .padding(12)
                        }
                }
            }
            ScrollView {
                Text(text)
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            }
            // A streaming answer stays in sight as it grows.
            .defaultScrollAnchor(.bottom)
            .frame(height: compact ? 88 : 120)
            .background(Canvas2.well())
            .overlay {
                if text.isEmpty {
                    Text("Shows what passes as the prototype runs").font(PanelStyle.caption).foregroundStyle(.tertiary)
                }
            }
        }
        // Read every frame, not every few: the last piece of a streamed answer can arrive on
        // the frame before the prototype goes still.
        .onAppear { [store] in
            let feed = feed, ref = ref
            feed.show(store.runtime?.outputValue(ref))
            store.addFrameObserver(feed) { [weak store] in feed.show(store?.runtime?.outputValue(ref)) }
        }
        .onDisappear { store.removeFrameObserver(feed) }
    }
}

/// What a Value Monitor shows, changed only when what passes changes.
@Observable final class MonitorFeed {
    private(set) var text = ""
    /// A pulse shows for a moment after it passes, not for the one frame it lasts.
    @ObservationIgnored private var pulseShown: Date?

    func show(_ value: Value?) {
        var next = value.map { MonitorView<EmptyView>.text(of: $0) } ?? ""
        if case .pulse(true) = value { pulseShown = Date() }
        if case .pulse = value, let pulseShown, Date().timeIntervalSince(pulseShown) < 0.4 { next = "Pulse" }
        if next != text { text = next }
    }
}

/// What arrives on a port as the prototype runs, refreshed a few times a second.
struct ControlLiveValue: View {
    let store: DocumentStore
    let ref: PortRef

    var body: some View {
        _ = store.liveTick
        let value = store.runtime?.outputValue(ref)
        return Text(value.map(Self.format) ?? "–")
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .lineLimit(1)
    }

    static func format(_ value: Value) -> String {
        switch value {
        case let .number(n): Value.format(n)
        case let .bool(b): b ? "On" : "Off"
        case let .point(p): "\(Value.format(p.x)), \(Value.format(p.y))"
        case let .size(s): "\(Value.format(s.width)) × \(Value.format(s.height))"
        case let .pulse(p): p ? "Pulse" : "–"
        case let .color(c): c.hex
        default: value.textValue
        }
    }
}

// MARK: Drawn controls

/// The well a drawn control sits in, its faint guides, and its handles: one look for all.
private enum Canvas2 {
    static func well(focused: Bool = false) -> some View {
        RoundedRectangle(cornerRadius: PanelStyle.corner, style: .continuous)
            .fill(.quaternary.opacity(0.55))
            .overlay(
                RoundedRectangle(cornerRadius: PanelStyle.corner, style: .continuous)
                    .strokeBorder(focused ? AnyShapeStyle(Color.accentColor.opacity(0.75)) : AnyShapeStyle(.quaternary), lineWidth: focused ? 1 : 0.5)
            )
    }

    /// A handle: a white dot ringed in the accent, as Apple's curve editors draw one.
    static func handle(active: Bool) -> some View {
        Circle()
            .fill(.white)
            .overlay(Circle().strokeBorder(.tint, lineWidth: 2))
            .frame(width: active ? 14 : 11, height: active ? 14 : 11)
            .shadow(color: .black.opacity(0.25), radius: 1.5, y: 0.5)
    }

    /// Tiny translucent pill badge inside a drawn well (settling time, live drag coords, scale limits).
    static func badge(_ text: String) -> some View {
        Text(text)
            .font(PanelStyle.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(.ultraThinMaterial, in: Capsule())
    }
}

/// A pad to drag a point in, between `low` (top left) and `high` (bottom right). The point
/// is never drawn past the edge, the middle of each axis is marked, and double-click resets.
struct XYPad: View {
    let point: Point2
    let low: Point2
    let high: Point2
    var compact = false
    var onReset: (() -> Void)? = nil
    let onEditing: (Bool) -> Void
    let onChange: (Point2) -> Void
    @State private var active = false
    /// Resets when the drag ends or is cut off, which `onEnded` does not hear of.
    @GestureState private var held = false
    private static let inset: CGFloat = 10

    var body: some View {
        GeometryReader { geometry in
            let area = CGRect(origin: .zero, size: geometry.size).insetBy(dx: Self.inset, dy: Self.inset)
            let x = area.minX + Self.fraction(point.x, low.x, high.x) * area.width
            let y = area.minY + Self.fraction(point.y, low.y, high.y) * area.height
            ZStack(alignment: .topLeading) {
                Canvas2.well()
                // The middle of each axis, and where the point is on each.
                Path { path in
                    path.move(to: CGPoint(x: area.midX, y: area.minY)); path.addLine(to: CGPoint(x: area.midX, y: area.maxY))
                    path.move(to: CGPoint(x: area.minX, y: area.midY)); path.addLine(to: CGPoint(x: area.maxX, y: area.midY))
                }
                .stroke(.quaternary, style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
                Path { path in
                    path.move(to: CGPoint(x: x, y: area.minY)); path.addLine(to: CGPoint(x: x, y: area.maxY))
                    path.move(to: CGPoint(x: area.minX, y: y)); path.addLine(to: CGPoint(x: area.maxX, y: y))
                }
                .stroke(Color.accentColor.opacity(active ? 0.55 : 0.3), lineWidth: 1)
                Canvas2.handle(active: active).position(x: x, y: y)
                if active {
                    Canvas2.badge("\(Value.format(point.x)), \(Value.format(point.y))")
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                        .padding(6)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            // The drag waits for the pointer to move, so the clicks of a double-click reset the
            // point instead of each moving it.
            .gesture(DragGesture(minimumDistance: 1).updating($held) { _, state, _ in state = true }.onChanged { drag in
                if !active { active = true; onEditing(true) }
                let fx = ((drag.location.x - area.minX) / max(area.width, 1)).clampedFinite(0...1)
                let fy = ((drag.location.y - area.minY) / max(area.height, 1)).clampedFinite(0...1)
                onChange(Point2(x: Self.round(low.x + (high.x - low.x) * fx), y: Self.round(low.y + (high.y - low.y) * fy)))
            })
            .simultaneousGesture(TapGesture(count: 2).onEnded { onReset?() })
        }
        .frame(height: compact ? PanelStyle.compactCanvasHeight : PanelStyle.canvasHeight)
        .onChange(of: held) { _, now in finish(now) }
        .onDisappear { finish(false) }
        .help("Drag to move point; double-click to reset")
        .accessibilityLabel("Point")
        .accessibilityValue("\(Value.format(point.x)), \(Value.format(point.y))")
    }

    private func finish(_ stillHeld: Bool) {
        guard !stillHeld, active else { return }
        active = false
        onEditing(false)
    }

    private static func fraction(_ v: Double, _ a: Double, _ b: Double) -> Double { b == a ? 0.5 : ((v - a) / (b - a)).clampedFinite(0...1) }
    private static func round(_ v: Double) -> Double { (v * 1000).rounded() / 1000 }
}

/// Named spring feelings to start from, matching Apple's SwiftUI spring vocabulary.
enum SpringPreset {
    static let all: [(name: String, response: Double, damping: Double)] = [
        ("Snappy", 0.3, 0.85),
        ("Smooth", 0.5, 1.0),
        ("Bouncy", 0.4, 0.55),
        ("Gentle", 0.75, 0.9),
        ("Stiff", 0.22, 0.95),
    ]

    /// The preset matching `(response, damping)` closely, or nil.
    static func name(response: Double, damping: Double) -> String? {
        all.first { abs($0.response - response) < 0.025 && abs($0.damping - damping) < 0.025 }?.name
    }
}

/// How a spring with this response and damping moves from start to target: the curve
/// `Spring.step` draws over its settling time. Drag directly inside the well to tune
/// Response (horizontal) and Damping (vertical: higher = bouncier).
struct SpringCurveView: View {
    let response: Double
    let damping: Double
    var compact = false
    var onEditing: ((Bool) -> Void)? = nil
    var onChange: ((Double, Double) -> Void)? = nil

    @State private var active = false
    @State private var hovered = false
    @GestureState private var held = false

    static let responseRange: ClosedRange<Double> = 0.05...2.0
    static let dampingRange: ClosedRange<Double> = 0.1...1.5
    private static let insetX: CGFloat = 10
    private static let insetY: CGFloat = 10

    /// Maps `(response, damping)` to a normalized point inside `[0, 1]^2` (top = lower damping / more bounce).
    static func handleFraction(response: Double, damping: Double) -> CGPoint {
        let fx = ((response - responseRange.lowerBound) / (responseRange.upperBound - responseRange.lowerBound)).clampedFinite(0...1)
        let fy = ((damping - dampingRange.lowerBound) / (dampingRange.upperBound - dampingRange.lowerBound)).clampedFinite(0...1)
        return CGPoint(x: fx, y: fy)
    }

    /// Maps a normalized drag fraction back to rounded `(response, damping)`.
    static func parameters(forFraction point: CGPoint) -> (response: Double, damping: Double) {
        let r = responseRange.lowerBound + Double(point.x).clampedFinite(0...1) * (responseRange.upperBound - responseRange.lowerBound)
        let d = dampingRange.lowerBound + Double(point.y).clampedFinite(0...1) * (dampingRange.upperBound - dampingRange.lowerBound)
        return ((r * 100).rounded() / 100, (d * 100).rounded() / 100)
    }

    /// The spring's path from 0 to 1, a sample a frame, until it settles (four seconds at most).
    static func path(response: Double, damping: Double) -> (values: [Double], seconds: Double, settles: Bool) {
        var position = 0.0, velocity = 0.0
        var values = [0.0]
        let dt = 1.0 / 120
        // Settled to the eye: within 1% of the target, and staying there.
        var settledAt: Int?
        for index in 1...480 {
            (position, velocity) = Spring.step(position: position, velocity: velocity, target: 1, response: response, dampingRatio: damping, dt: dt)
            values.append(position)
            if abs(position - 1) < 0.01, abs(velocity) < 0.1 {
                if settledAt == nil { settledAt = index }
            } else {
                settledAt = nil
            }
            // A little of the rest is shown after it, so the end reads as still.
            if let settledAt, index >= settledAt + max(settledAt / 6, 6) { break }
        }
        return (values, Double(settledAt ?? values.count - 1) * dt, settledAt != nil)
    }

    var body: some View {
        let (values, seconds, settles) = Self.path(response: response, damping: damping)
        let settling = settles ? "\(Value.format((seconds * 100).rounded() / 100)) s" : ">4 s"
        let accessibilitySettling = settles ? "settles in \(settling)" : "still moving after 4 s"
        let peak = max(values.max() ?? 1, 1)
        let interactive = onChange != nil

        GeometryReader { geometry in
            let area = CGRect(origin: .zero, size: geometry.size).insetBy(dx: Self.insetX, dy: Self.insetY)
            let frac = Self.handleFraction(response: response, damping: damping)
            let handlePos = CGPoint(x: area.minX + frac.x * area.width, y: area.minY + frac.y * area.height)

            ZStack(alignment: .bottomTrailing) {
                Canvas { context, size in
                    let plot = CGRect(origin: .zero, size: size).insetBy(dx: Self.insetX, dy: Self.insetY)
                    // Room above the target for an overshoot, as much as there is.
                    let top = min(max(peak, 1.05), 1.65)
                    func point(_ index: Int, _ value: Double) -> CGPoint {
                        CGPoint(
                            x: plot.minX + plot.width * Double(index) / Double(max(values.count - 1, 1)),
                            y: plot.maxY - value.clampedFinite(-0.2...top) / top * plot.height
                        )
                    }
                    var guides = Path()
                    for level in [0.0, 1.0] {
                        guides.move(to: point(0, level))
                        guides.addLine(to: point(values.count - 1, level))
                    }
                    context.stroke(guides, with: .style(.quaternary), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))

                    let pts = values.enumerated().map { point($0.offset, $0.element) }
                    if pts.count > 1 {
                        var fill = Path()
                        fill.move(to: CGPoint(x: pts[0].x, y: point(0, 0).y))
                        fill.addLines(pts)
                        fill.addLine(to: CGPoint(x: pts[pts.count - 1].x, y: point(0, 0).y))
                        fill.closeSubpath()
                        context.fill(
                            fill,
                            with: .linearGradient(
                                Gradient(colors: [Color.accentColor.opacity(0.18), Color.accentColor.opacity(0.0)]),
                                startPoint: CGPoint(x: plot.midX, y: plot.minY),
                                endPoint: CGPoint(x: plot.midX, y: plot.maxY)
                            )
                        )
                    }

                    var curve = Path()
                    curve.addLines(pts)
                    context.stroke(curve, with: .style(.tint), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                }

                if interactive && (hovered || active) {
                    Path { path in
                        path.move(to: CGPoint(x: handlePos.x, y: area.minY))
                        path.addLine(to: CGPoint(x: handlePos.x, y: area.maxY))
                        path.move(to: CGPoint(x: area.minX, y: handlePos.y))
                        path.addLine(to: CGPoint(x: area.maxX, y: handlePos.y))
                    }
                    .stroke(Color.accentColor.opacity(0.28), style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                    .allowsHitTesting(false)
                }

                if interactive {
                    Canvas2.handle(active: active)
                        .opacity(active || hovered ? 1 : 0.72)
                        .position(handlePos)
                        .allowsHitTesting(false)
                }

                Canvas2.badge(active ? "\(Value.format(response)) s · \(Value.format(damping))" : settling)
                    .padding(6)
                    .allowsHitTesting(false)
            }
            .background(Canvas2.well())
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
            .gesture(DragGesture(minimumDistance: 0).updating($held) { _, state, _ in state = true }.onChanged { drag in
                guard let onChange else { return }
                if !active { active = true; onEditing?(true) }
                let fx = ((drag.location.x - area.minX) / max(area.width, 1)).clampedFinite(0...1)
                let fy = ((drag.location.y - area.minY) / max(area.height, 1)).clampedFinite(0...1)
                let (r, d) = Self.parameters(forFraction: CGPoint(x: fx, y: fy))
                onChange(r, d)
            })
        }
        .frame(height: compact ? 64 : 80)
        .onChange(of: held) { _, now in finish(now) }
        .onDisappear { finish(false) }
        .help(interactive ? "Drag horizontally for Response, vertically for Damping" : "Spring response curve")
        .accessibilityElement()
        .accessibilityLabel("Spring curve, \(accessibilitySettling)")
    }

    private func finish(_ stillHeld: Bool) {
        guard !stillHeld, active else { return }
        active = false
        onEditing?(false)
    }
}

/// Timing curves to start from, by name: the Easing patch's own and a few more.
enum CurvePreset {
    static let all: [(name: String, bezier: CubicBezier)] = EasingCurve.allCases.map { ($0.rawValue, $0.bezier) } + [
        ("Gentle", CubicBezier(x1: 0.25, y1: 0.1, x2: 0.25, y2: 1)),
        ("Snappy", CubicBezier(x1: 0.2, y1: 0.9, x2: 0.3, y2: 1)),
        ("Overshoot", CubicBezier(x1: 0.34, y1: 1.56, x2: 0.64, y2: 1)),
        ("Anticipate", CubicBezier(x1: 0.36, y1: -0.3, x2: 0.66, y2: 1)),
    ]

    /// The preset this curve is, to within a hair.
    static func name(of bezier: CubicBezier) -> String? {
        all.first { preset in
            zip([preset.bezier.x1, preset.bezier.y1, preset.bezier.x2, preset.bezier.y2], [bezier.x1, bezier.y1, bezier.x2, bezier.y2])
                .allSatisfy { abs($0 - $1) < 0.006 }
        }?.name
    }

    /// Its four numbers, short.
    static func numbers(of bezier: CubicBezier) -> String {
        [bezier.x1, bezier.y1, bezier.x2, bezier.y2].map { Value.format(($0 * 100).rounded() / 100) }.joined(separator: ", ")
    }
}

/// A cubic Bézier timing curve with its two handles to drag. Time runs left to right,
/// progress bottom to top, between faint lines at the start and the end; the vertical
/// domain spans `-0.5...1.65` (expanding if needed) so Overshoot and Anticipate handles
/// always stay neatly inside the well.
struct BezierEditor: View {
    let bezier: CubicBezier
    var compact = false
    let onEditing: (Bool) -> Void
    let onChange: (CubicBezier) -> Void
    @State private var held: Int?
    /// Resets when the drag ends or is cut off, which `onEnded` does not hear of.
    @GestureState private var dragging = false
    /// The vertical range a drag began in, kept until it ends so the mapping holds still
    /// under the pointer.
    @State private var dragRange: ClosedRange<Double>?

    static let minY: Double = -0.5
    static let maxY: Double = 1.65
    private static let margin: CGFloat = 12

    /// Effective vertical range for drawing so even extreme custom handles never clip outside the well.
    static func yRange(for bezier: CubicBezier) -> ClosedRange<Double> {
        let low = min(minY, bezier.y1, bezier.y2)
        let high = max(maxY, bezier.y1, bezier.y2)
        return low...high
    }

    static func place(_ x: Double, _ y: Double, in size: CGSize, yRange: ClosedRange<Double>) -> CGPoint {
        let width = max(size.width - 2 * margin, 1)
        let height = max(size.height - 2 * margin, 1)
        let span = max(yRange.upperBound - yRange.lowerBound, 0.01)
        let fy = (y - yRange.lowerBound) / span
        return CGPoint(x: margin + x.clampedFinite(0...1) * width, y: size.height - margin - fy * height)
    }

    static func unplace(_ point: CGPoint, in size: CGSize, yRange: ClosedRange<Double>) -> (Double, Double) {
        let width = max(size.width - 2 * margin, 1)
        let height = max(size.height - 2 * margin, 1)
        let span = max(yRange.upperBound - yRange.lowerBound, 0.01)
        let x = ((point.x - margin) / width).clampedFinite(0...1)
        let fy = (size.height - margin - point.y) / height
        let y = (yRange.lowerBound + fy * span).clampedFinite(yRange)
        return ((x * 100).rounded() / 100, (y * 100).rounded() / 100)
    }

    var body: some View {
        let range = dragRange ?? Self.yRange(for: bezier)
        GeometryReader { geometry in
            let size = geometry.size
            let start = Self.place(0, 0, in: size, yRange: range)
            let end = Self.place(1, 1, in: size, yRange: range)
            let first = Self.place(bezier.x1, bezier.y1, in: size, yRange: range)
            let second = Self.place(bezier.x2, bezier.y2, in: size, yRange: range)
            let baselineY = start.y

            ZStack {
                Canvas2.well()
                Path { path in
                    for level in [0.0, 1.0] {
                        path.move(to: Self.place(0, level, in: size, yRange: range))
                        path.addLine(to: Self.place(1, level, in: size, yRange: range))
                    }
                }
                .stroke(.quaternary, style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
                Path { path in
                    path.move(to: start)
                    path.addCurve(to: end, control1: first, control2: second)
                    path.addLine(to: CGPoint(x: end.x, y: baselineY))
                    path.closeSubpath()
                }
                .fill(LinearGradient(
                    colors: [Color.accentColor.opacity(0.16), Color.accentColor.opacity(0.0)],
                    startPoint: .top, endPoint: .bottom
                ))
                Path { path in
                    path.move(to: start); path.addLine(to: first)
                    path.move(to: end); path.addLine(to: second)
                }
                .stroke(Color.accentColor.opacity(0.45), lineWidth: 1)
                Path { path in
                    path.move(to: start)
                    path.addCurve(to: end, control1: first, control2: second)
                }
                .stroke(.tint, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                Circle().fill(.tint).frame(width: 5, height: 5).position(start)
                Circle().fill(.tint).frame(width: 5, height: 5).position(end)
                Canvas2.handle(active: held == 0).position(first)
                Canvas2.handle(active: held == 1).position(second)
                if let held {
                    let hx = held == 0 ? bezier.x1 : bezier.x2
                    let hy = held == 0 ? bezier.y1 : bezier.y2
                    Canvas2.badge("P\(held + 1)  \(Value.format(hx)), \(Value.format(hy))")
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                        .padding(6)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).updating($dragging) { _, state, _ in state = true }.onChanged { drag in
                let handle = held ?? (hypot(drag.startLocation.x - first.x, drag.startLocation.y - first.y)
                    <= hypot(drag.startLocation.x - second.x, drag.startLocation.y - second.y) ? 0 : 1)
                if held == nil {
                    dragRange = range
                    held = handle
                    onEditing(true)
                }
                let (x, y) = Self.unplace(drag.location, in: size, yRange: range)
                let next = handle == 0
                    ? CubicBezier(x1: x, y1: y, x2: bezier.x2, y2: bezier.y2)
                    : CubicBezier(x1: bezier.x1, y1: bezier.y1, x2: x, y2: y)
                onChange(next)
            })
        }
        .frame(height: compact ? PanelStyle.compactCanvasHeight : PanelStyle.canvasHeight)
        .onChange(of: dragging) { _, now in finish(now) }
        .onDisappear { finish(false) }
        .accessibilityLabel("Timing curve")
        .accessibilityValue(CurvePreset.name(of: bezier) ?? CurvePreset.numbers(of: bezier))
    }

    private func finish(_ stillHeld: Bool) {
        guard !stillHeld, held != nil else { return }
        held = nil
        dragRange = nil
        onEditing(false)
    }
}

/// The last few seconds of a number as the prototype runs: oscilloscope-style right-aligned
/// scrolling trace with subtle area fill, leading-edge dot, and non-colliding scale pills.
struct LiveGraphView: View {
    let store: DocumentStore
    let ref: PortRef
    let low: Double
    let high: Double
    var compact = false
    @State private var samples = GraphSamples()

    var body: some View {
        _ = samples.revision
        let values = samples.values
        let fits = low == 0 && high == 0
        let bottom = fits ? (values.min() ?? 0) : min(low, high)
        let top = { (t: Double) in t - bottom < 1e-9 ? bottom + 1 : t }(fits ? (values.max() ?? 1) : max(low, high))
        return ZStack {
            Canvas { context, size in
                guard values.count > 1 else { return }
                let area = CGRect(origin: .zero, size: size).insetBy(dx: 8, dy: 8)
                var mid = Path()
                mid.move(to: CGPoint(x: area.minX, y: area.midY))
                mid.addLine(to: CGPoint(x: area.maxX, y: area.midY))
                context.stroke(mid, with: .style(.quaternary), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
                let step = area.width / Double(GraphSamples.capacity - 1)
                let startX = area.maxX - step * Double(values.count - 1)
                var points: [CGPoint] = []
                points.reserveCapacity(values.count)
                for (index, value) in values.enumerated() {
                    let x = startX + step * Double(index)
                    let y = area.maxY - ((value - bottom) / (top - bottom)).clampedFinite(-0.05...1.05) * area.height
                    points.append(CGPoint(x: x, y: y))
                }

                var fill = Path()
                fill.move(to: CGPoint(x: points[0].x, y: area.maxY))
                fill.addLines(points)
                fill.addLine(to: CGPoint(x: points[points.count - 1].x, y: area.maxY))
                fill.closeSubpath()
                context.fill(
                    fill,
                    with: .linearGradient(
                        Gradient(colors: [Color.accentColor.opacity(0.20), Color.accentColor.opacity(0.0)]),
                        startPoint: CGPoint(x: area.midX, y: area.minY),
                        endPoint: CGPoint(x: area.midX, y: area.maxY)
                    )
                )

                var line = Path()
                line.addLines(points)
                context.stroke(line, with: .style(.tint), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))

                if let last = points.last {
                    let halo = CGRect(x: last.x - 5, y: last.y - 5, width: 10, height: 10)
                    context.fill(Path(ellipseIn: halo), with: .color(Color.accentColor.opacity(0.22)))
                    let dot = CGRect(x: last.x - 2.5, y: last.y - 2.5, width: 5, height: 5)
                    context.fill(Path(ellipseIn: dot), with: .style(.tint))
                }
            }
            if values.count > 1 {
                VStack(alignment: .leading) {
                    Canvas2.badge(Value.format(top))
                    Spacer()
                    Canvas2.badge(Value.format(bottom))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(5)
                .allowsHitTesting(false)
            } else {
                Text("Plots as the prototype runs")
                    .font(PanelStyle.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(height: compact ? 54 : 68)
        .background(Canvas2.well())
        .onAppear { [store] in
            let samples = samples, ref = ref
            store.addFrameObserver(samples) { [weak store] in
                guard let value = store?.runtime?.outputValue(ref) else { return }
                samples.add(value.numberValue)
            }
        }
        .onDisappear { store.removeFrameObserver(samples) }
    }
}

/// A ring of the last values a graph shows, about four seconds at 60 frames a second.
@Observable final class GraphSamples {
    static let capacity = 240
    @ObservationIgnored private(set) var values: [Double] = []
    /// Moves every few samples, so the graph is drawn at a calm rate.
    private(set) var revision = 0
    @ObservationIgnored private var added = 0

    func add(_ value: Double) {
        values.append(value.isFinite ? value : 0)
        if values.count > Self.capacity { values.removeFirst(values.count - Self.capacity) }
        added &+= 1
        if added % 2 == 0 { revision &+= 1 }
    }
}

/// The design tools drawn as the Viewer's column shows them, off screen: for
/// `papertool editor --tools`.
public enum ToolsPicture {
    /// Whether `store`'s document has any controls to draw.
    public static func hasControls(_ store: DocumentStore) -> Bool { ToolsPanelView.hasControls(store) }

    /// `height` draws that much of the column; without it, about as tall as the controls.
    public static func bitmap(of store: DocumentStore, appearance: NSAppearance, height: CGFloat? = nil) -> NSBitmapImageRep? {
        let tools = NSHostingView(rootView: ToolsPanelView(store: store))
        tools.appearance = appearance
        tools.frame = CGRect(x: 0, y: 0, width: ViewerRowView.toolsWidth, height: 3000)
        let window = NSWindow(contentRect: tools.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = appearance
        window.contentView = tools
        window.setFrameOrigin(CGPoint(x: -10000, y: -10000))
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        func settle(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
        settle(0.3)
        tools.layoutSubtreeIfNeeded()
        // As tall as the controls, so the picture has no empty space under them.
        let height = height ?? min(max(tools.fittingSize.height, 200), 3000)
        window.setContentSize(NSSize(width: ViewerRowView.toolsWidth, height: height))
        settle(0.3)
        tools.layoutSubtreeIfNeeded()
        guard let bitmap = tools.bitmapImageRepForCachingDisplay(in: tools.bounds) else { return nil }
        appearance.performAsCurrentDrawingAppearance { tools.cacheDisplay(in: tools.bounds, to: bitmap) }
        return bitmap
    }
}
