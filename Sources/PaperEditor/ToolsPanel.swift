import AppKit
import PaperEngine
import PaperModel
import SwiftUI

/// The design tools of what is being edited, as the column beside the prototype in the
/// Viewer (`docs/tools.md`): a section per tool, a row per control. Every change goes
/// through the store, so it is undone as one step per drag and runs in the Viewer at once.
struct ToolsPanelView: View {
    let store: DocumentStore

    var body: some View {
        let loose = store.document.graph.looseControls
        Form {
            ForEach(store.tools) { tool in
                Section {
                    if tool.controls.isEmpty {
                        Text("No controls yet").foregroundStyle(.secondary)
                    }
                    ForEach(tool.controls, id: \.self) { id in
                        if let node = store.document.graph.node(id) { ControlRow(store: store, node: node) }
                    }
                } header: {
                    ToolHeader(store: store, tool: tool)
                }
            }
            if !loose.isEmpty {
                Section {
                    ForEach(loose, id: \.self) { id in
                        if let node = store.document.graph.node(id) { ControlRow(store: store, node: node) }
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
        .background(.background)
    }

    /// Whether there is anything to show.
    static func hasControls(_ store: DocumentStore) -> Bool {
        !store.tools.isEmpty || !store.document.graph.looseControls.isEmpty
    }
}

/// The panel's measures: the type of an inspector, and the size of the drawn controls.
enum PanelStyle {
    static let body = Font.system(size: 12)
    static let header = Font.system(size: 12, weight: .semibold)
    static let caption = Font.system(size: 10.5).monospacedDigit()
    /// The height of a drawn control (a pad, a curve), so every one sits the same.
    static let canvasHeight: CGFloat = 112
    static let corner: CGFloat = 6
}

/// A tool's name, and what can be done with the whole tool.
private struct ToolHeader: View {
    let store: DocumentStore
    let tool: DesignTool
    @State private var renaming = false
    @State private var name = ""

    var body: some View {
        HStack(spacing: 6) {
            Text(tool.name)
                .font(PanelStyle.header)
                .foregroundStyle(.primary)
                .lineLimit(1)
            Spacer()
            Menu {
                Button("Rename…") {
                    name = tool.name
                    renaming = true
                }
                Button("Show in Graph") {
                    if let first = tool.controls.first { store.show(first) }
                }
                .disabled(tool.controls.isEmpty)
                Button("Reset All to Design Values") { store.reset(tool: tool.id) }
                    .disabled(!tool.controls.contains { store.isChanged(control: $0) })
                Divider()
                Button("Remove and Keep Values") { store.removeTool(tool.id, keepValues: true) }
                Button("Remove and Restore Values") { store.removeTool(tool.id, keepValues: false) }
            } label: {
                Image(systemName: "ellipsis")
                    .foregroundStyle(.secondary)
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
    @State private var dragging = false

    private var label: String { store.label(ofControl: node) }
    private var ports: NodePorts { store.registry.ports(for: node) }
    private var changed: Bool { store.isChanged(control: node.id) }
    /// The control's name, marked when it gives something other than the design had.
    private var title: some View { ControlTitle(text: label, changed: changed) }

    private func value(_ port: String) -> Value {
        ports.input(port).map { store.registry.literal(for: $0, of: node) } ?? .number(0)
    }
    private func number(_ port: String) -> Double { value(port).numberValue }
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

    /// Sets all four handles at once, as one step.
    private func setCurve(_ bezier: CubicBezier) {
        store.transaction("Change \(label)") {
            for (port, n) in [("x1", bezier.x1), ("y1", bezier.y1), ("x2", bezier.x2), ("y2", bezier.y2)] {
                store.setLiteral(.number(n), node: node.id, port: port)
            }
        }
    }

    private func editing(_ began: Bool) {
        // A change still ending (a color picked a moment ago) is its own step, not this drag's.
        if began { store.beginGesture() }
        dragging = began
        if !began { store.endInteractive("Change \(label)") }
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
        // The pointer on a control lights up what it changes, in the graph and the Viewer.
        .onHover { inside in
            if inside {
                store.toolHighlight = store.reach(ofControl: node.id)
            } else if store.toolHighlight?.control == node.id {
                store.toolHighlight = nil
            }
        }
        .contextMenu {
            Button("Reset to Design Value") { store.reset(control: node.id) }
                .disabled(!changed)
            Button("Show in Graph") { store.show(node.id) }
            Button("Remove and Keep Value") { store.removeControl(node.id, keepValue: true) }
            Button("Remove and Restore Value") { store.removeControl(node.id, keepValue: false) }
        }
    }

    @ViewBuilder private var control: some View {
        switch node.kind {
        case PatchKind.slider:
            let range = ControlRange(min: number("min"), max: number("max"), step: number("step"))
            NumberSlider(
                label: label, changed: changed, value: number("value"), range: range, unit: store.unit(ofControl: node.id),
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
            Toggle(isOn: Binding(get: { value("value").boolValue }, set: { set("value", .bool($0)) })) { title }
        case PatchKind.colorControl:
            LabeledContent {
                HStack(spacing: 8) {
                    Text(value("value").colorValue.hex).font(PanelStyle.caption.monospaced()).foregroundStyle(.secondary)
                    ColorPicker("", selection: Binding(
                        get: { value("value").colorValue.color },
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
            if options.count <= 3 {
                // A few choices as segments across the column, under the name.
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
            VStack(alignment: .leading, spacing: 6) {
                LabeledContent {
                    let point = value("value").pointValue
                    Text("\(Value.format(point.x)), \(Value.format(point.y))").monospacedDigit().foregroundStyle(.secondary)
                } label: { title }
                XYPad(
                    point: value("value").pointValue, low: value("min").pointValue, high: value("max").pointValue,
                    onEditing: editing
                ) { drag("value", .point($0)) }
            }
        case PatchKind.springControl:
            VStack(alignment: .leading, spacing: 6) {
                title
                SpringCurveView(response: number("response"), damping: number("damping"))
                NumberSlider(label: "Response", value: number("response"), range: ControlRange(min: 0.05, max: 2, step: 0.01),
                             unit: .seconds, onEditing: editing, onType: { store.type($0, into: node.id, port: "response") }) {
                    drag("response", .number($0))
                }
                NumberSlider(label: "Damping", value: number("damping"), range: ControlRange(min: 0.1, max: 1.5, step: 0.01),
                             onEditing: editing, onType: { store.type($0, into: node.id, port: "damping") }) {
                    drag("damping", .number($0))
                }
            }
        case PatchKind.curve:
            VStack(alignment: .leading, spacing: 6) {
                let bezier = CubicBezier(x1: number("x1"), y1: number("y1"), x2: number("x2"), y2: number("y2"))
                LabeledContent {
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
                    .help("Choose a curve to start from")
                } label: { title }
                BezierEditor(
                    bezier: CubicBezier(x1: number("x1"), y1: number("y1"), x2: number("x2"), y2: number("y2")),
                    onEditing: editing
                ) { bezier in
                    for (port, n) in [("x1", bezier.x1), ("y1", bezier.y1), ("x2", bezier.x2), ("y2", bezier.y2)] {
                        drag(port, .number((n * 100).rounded() / 100))
                    }
                }
            }
        case PatchKind.graph:
            VStack(alignment: .leading, spacing: 6) {
                LabeledContent(label) { ControlLiveValue(store: store, ref: PortRef(node: node.id, port: "value")) }
                LiveGraphView(store: store, ref: PortRef(node: node.id, port: "value"), low: number("min"), high: number("max"))
            }
        case PatchKind.prompt:
            PromptEditor(title: title, text: value("value").textValue) { text, done in
                store.setLiteral(.text(text), node: node.id, port: "value", interactive: true)
                if done { store.endInteractive("Edit \(label)") } else { store.endInteractiveSoon("Edit \(label)") }
            }
        case PatchKind.button:
            ControlButton(label: label, running: store.runtime != nil) { store.runtime?.press(control: node.id) }
        case PatchKind.samples:
            SamplesRow(
                title: title, written: value("samples").textValue,
                samples: PatchKind.samples(value("samples").textValue), index: number("index"),
                step: { by in
                    let count = PatchKind.samples(value("samples").textValue).count
                    guard count > 0 else { return }
                    let next = ((number("index").whole + by) % count + count) % count
                    store.transaction(by > 0 ? "Next Sample" : "Previous Sample") {
                        store.setLiteral(.number(Double(next)), node: node.id, port: "index")
                    }
                },
                edit: { text in
                    store.transaction("Edit \(label)") { store.setLiteral(.text(text), node: node.id, port: "samples") }
                }
            )
        case PatchKind.monitor:
            MonitorView(store: store, title: title, ref: PortRef(node: node.id, port: "value"))
        default:
            LabeledContent(label) { Text(node.kind).foregroundStyle(.secondary) }
        }
    }
}

/// A slider with its name and value, writing values on its range's steps.
struct NumberSlider: View {
    let label: String
    var changed = false
    let value: Double
    let range: ControlRange
    var unit: ControlUnit?
    let onEditing: (Bool) -> Void
    /// A number typed into the value, in the control's own terms.
    var onType: ((Double) -> Void)?
    let onChange: (Double) -> Void

    var body: some View {
        let low = min(range.min, range.max), high = max(range.min, range.max)
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                ControlTitle(text: label, changed: changed)
                Spacer()
                if let onType {
                    ControlNumberField(value: value, unit: unit, onCommit: onType)
                } else {
                    Text(unit?.format(value) ?? Value.format(value)).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            Slider(
                value: Binding(get: { min(max(value, low), high) }, set: { onChange(range.fit($0)) }),
                in: low...(high > low ? high : low + 1),
                onEditingChanged: onEditing
            )
            .labelsHidden()
        }
    }
}

/// A control's name, with a dot when it gives something other than what the design had.
struct ControlTitle: View {
    let text: String
    let changed: Bool

    var body: some View {
        HStack(spacing: 5) {
            Text(text)
                .lineLimit(1)
                .layoutPriority(1)
            if changed {
                Circle().fill(.tint).frame(width: 6, height: 6)
                    .help("Changed from the design's value. Right-click to reset it.")
                    .accessibilityLabel("Changed")
            }
        }
    }
}

/// A number shown with its unit that can be clicked and typed into, as the Inspector's
/// fields are. Return or clicking away writes it; Escape leaves it as it was.
struct ControlNumberField: View {
    let value: Double
    let unit: ControlUnit?
    let onCommit: (Double) -> Void
    @State private var draft = ""
    /// What the field held when it was clicked into: leaving it as it was writes nothing.
    @State private var opened = ""
    @State private var cancelled = false
    @FocusState private var focused: Bool

    private var shown: String { unit?.format(value) ?? Value.format(value) }

    /// The number in full, to edit: 0.333 stays 0.333, where the display shows 0.33.
    private var exact: String {
        let scaled = value * (unit?.scale ?? 1)
        guard scaled.isFinite else { return "0" }
        let rounded = (scaled * 1e9).rounded() / 1e9
        return rounded == rounded.rounded() && abs(rounded) < 1e15 ? String(Int(rounded)) : String(rounded)
    }

    var body: some View {
        TextField("Value", text: $draft)
            .labelsHidden()
            .textFieldStyle(.plain)
            .multilineTextAlignment(.trailing)
            .monospacedDigit()
            .foregroundStyle(focused ? .primary : .secondary)
            .frame(width: 72)
            .focused($focused)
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
                // Escape leaves the value as it was.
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

/// A prompt over several lines: a system prompt, instructions. Its size in words and,
/// roughly, in tokens (a token is about four characters of English), and a larger editor.
/// Typing is one undo step a pause; leaving the field ends it.
struct PromptEditor<Title: View>: View {
    let title: Title
    let text: String
    /// The text, and whether the edit is over.
    let onChange: (String, Bool) -> Void
    @State private var draft = ""
    @State private var expanded = false
    @FocusState private var focused: Bool

    static func measure(_ text: String) -> String {
        let tokens = Int((Double(text.count) / 4).rounded(.up))
        return "~\(tokens) tokens"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                title
                Spacer()
                Text(Self.measure(draft)).font(PanelStyle.caption).foregroundStyle(.secondary)
                    .help("\(draft.split { $0.isWhitespace || $0.isNewline }.count) words; a token is about four characters")
                Button("Edit in a Larger Window", systemImage: "arrow.up.left.and.arrow.down.right") { expanded = true }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Edit in a larger window")
                    .popover(isPresented: $expanded, arrowEdge: .leading) {
                        editor(minHeight: 320)
                            .frame(width: 440)
                            .padding(12)
                    }
            }
            editor(minHeight: 84)
        }
        .onAppear { draft = text }
        .onChange(of: text) { _, now in if !focused, !expanded { draft = now } }
    }

    private func editor(minHeight: CGFloat) -> some View {
        TextEditor(text: $draft)
            .font(.system(size: 12))
            .scrollContentBackground(.hidden)
            .padding(6)
            .frame(minHeight: minHeight, maxHeight: minHeight * 1.6)
            .background(Canvas2.well())
            .focused($focused)
            .onChange(of: draft) { _, now in if now != text { onChange(now, false) } }
            .onChange(of: focused) { _, now in if !now { onChange(draft, true) } }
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

/// Inputs to try one after another: the one in use, where it is in the list, and ‹ ›.
struct SamplesRow<Title: View>: View {
    let title: Title
    /// The samples as written, rules and all, which the editor opens.
    let written: String
    let samples: [String]
    let index: Double
    let step: (Int) -> Void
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
            HStack(spacing: 6) {
                Button("Previous Sample", systemImage: "chevron.left") { step(-1) }
                Text(count == 0 ? "No samples" : samples[at])
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(Canvas2.well())
                Button("Next Sample", systemImage: "chevron.right") { step(1) }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .disabled(count < 2)
        }
    }
}

/// What passes through a Value Monitor as the prototype runs: a model's answer as it
/// streams, JSON laid out to read, with its length and a way to copy it.
struct MonitorView<Title: View>: View {
    let store: DocumentStore
    let title: Title
    let ref: PortRef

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

    @State private var feed = MonitorFeed()

    var body: some View {
        let text = feed.text
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                title
                Spacer()
                if !text.isEmpty {
                    Text("\(text.count) characters").font(PanelStyle.caption).foregroundStyle(.secondary)
                    Button("Copy", systemImage: "doc.on.doc") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Copy what it shows")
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
            .frame(height: 120)
            .background(Canvas2.well())
            .overlay {
                if text.isEmpty {
                    Text("Shows what passes as the prototype runs").font(PanelStyle.caption).foregroundStyle(.tertiary)
                }
            }
        }
        // Read every frame, not every few: the last piece of a streamed answer can arrive on
        // the frame before the prototype goes still.
        .onAppear {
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
    static func well() -> some View {
        RoundedRectangle(cornerRadius: PanelStyle.corner, style: .continuous)
            .fill(.quaternary.opacity(0.6))
            .overlay(RoundedRectangle(cornerRadius: PanelStyle.corner, style: .continuous).strokeBorder(.quaternary, lineWidth: 0.5))
    }

    /// A handle: a white dot ringed in the accent, as Apple's curve editors draw one.
    static func handle(active: Bool) -> some View {
        Circle()
            .fill(.white)
            .overlay(Circle().strokeBorder(.tint, lineWidth: 2))
            .frame(width: active ? 14 : 12, height: active ? 14 : 12)
            .shadow(color: .black.opacity(0.25), radius: 1.5, y: 0.5)
    }
}

/// A pad to drag a point in, between `low` (top left) and `high` (bottom right). The point
/// is never drawn past the edge, and the middle of each axis is marked.
struct XYPad: View {
    let point: Point2
    let low: Point2
    let high: Point2
    let onEditing: (Bool) -> Void
    let onChange: (Point2) -> Void
    @State private var active = false
    /// Resets when the drag ends or is cut off, which `onEnded` does not hear of.
    @GestureState private var held = false
    private static let inset: CGFloat = 8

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
                .stroke(Color.accentColor.opacity(0.35), lineWidth: 1)
                Canvas2.handle(active: active).position(x: x, y: y)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).updating($held) { _, state, _ in state = true }.onChanged { drag in
                if !active { active = true; onEditing(true) }
                let fx = ((drag.location.x - area.minX) / max(area.width, 1)).clampedFinite(0...1)
                let fy = ((drag.location.y - area.minY) / max(area.height, 1)).clampedFinite(0...1)
                onChange(Point2(x: Self.round(low.x + (high.x - low.x) * fx), y: Self.round(low.y + (high.y - low.y) * fy)))
            })
        }
        .frame(height: PanelStyle.canvasHeight)
        .onChange(of: held) { _, now in finish(now) }
        .onDisappear { finish(false) }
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

/// How a spring with this response and damping moves from start to target: the curve
/// `Spring.step` draws, over the time it takes to settle, so the whole width is motion.
struct SpringCurveView: View {
    let response: Double
    let damping: Double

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
        let settling = settles ? "settles in \(Value.format((seconds * 100).rounded() / 100)) s" : "still moving after 4 s"
        let peak = max(values.max() ?? 1, 1)
        ZStack(alignment: .bottomTrailing) {
            Canvas { context, size in
                let area = CGRect(origin: .zero, size: size).insetBy(dx: 8, dy: 10)
                // Room above the target for an overshoot, as much as there is.
                let top = min(peak, 1.6)
                func point(_ index: Int, _ value: Double) -> CGPoint {
                    CGPoint(
                        x: area.minX + area.width * Double(index) / Double(max(values.count - 1, 1)),
                        y: area.maxY - value.clampedFinite(-0.2...top) / top * area.height
                    )
                }
                var guides = Path()
                for level in [0.0, 1.0] {
                    guides.move(to: point(0, level))
                    guides.addLine(to: point(values.count - 1, level))
                }
                context.stroke(guides, with: .style(.quaternary), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
                var curve = Path()
                curve.addLines(values.enumerated().map { point($0.offset, $0.element) })
                context.stroke(curve, with: .style(.tint), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            }
            Text(settling)
                .font(PanelStyle.caption)
                .foregroundStyle(.secondary)
                .padding(6)
        }
        .frame(height: 72)
        .background(Canvas2.well())
        .accessibilityElement()
        .accessibilityLabel("Spring curve, \(settling)")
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
/// progress bottom to top, between faint lines at the start and the end; a handle may go
/// past them, for an overshoot.
struct BezierEditor: View {
    let bezier: CubicBezier
    let onEditing: (Bool) -> Void
    let onChange: (CubicBezier) -> Void
    @State private var held: Int?
    /// Resets when the drag ends or is cut off, which `onEnded` does not hear of.
    @GestureState private var dragging = false

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let start = Self.place(0, 0, size), end = Self.place(1, 1, size)
            let first = Self.place(bezier.x1, bezier.y1, size), second = Self.place(bezier.x2, bezier.y2, size)
            ZStack {
                Canvas2.well()
                Path { path in
                    for level in [0.0, 1.0] {
                        path.move(to: Self.place(0, level, size)); path.addLine(to: Self.place(1, level, size))
                    }
                }
                .stroke(.quaternary, style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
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
                Canvas2.handle(active: held == 0).position(first)
                Canvas2.handle(active: held == 1).position(second)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).updating($dragging) { _, state, _ in state = true }.onChanged { drag in
                let handle = held ?? (hypot(drag.startLocation.x - first.x, drag.startLocation.y - first.y)
                    <= hypot(drag.startLocation.x - second.x, drag.startLocation.y - second.y) ? 0 : 1)
                if held == nil {
                    held = handle
                    onEditing(true)
                }
                let (x, y) = Self.unplace(drag.location, size)
                var next = bezier
                if handle == 0 { next = CubicBezier(x1: x, y1: y, x2: bezier.x2, y2: bezier.y2) }
                else { next = CubicBezier(x1: bezier.x1, y1: bezier.y1, x2: x, y2: y) }
                onChange(next)
            })
        }
        .frame(height: PanelStyle.canvasHeight)
        .onChange(of: dragging) { _, now in finish(now) }
        .onDisappear { finish(false) }
        .accessibilityLabel("Timing curve")
        .accessibilityValue(CurvePreset.name(of: bezier) ?? CurvePreset.numbers(of: bezier))
    }

    private func finish(_ stillHeld: Bool) {
        guard !stillHeld, held != nil else { return }
        held = nil
        onEditing(false)
    }

    /// Progress from -0.35 to 1.35 fits top to bottom, so overshoots show; time fits across
    /// inside a margin, so the end handles are never cut.
    private static let margin: CGFloat = 10
    private static func place(_ x: Double, _ y: Double, _ size: CGSize) -> CGPoint {
        let width = size.width - 2 * margin, unit = (size.height - 2 * margin) / 1.7
        return CGPoint(x: margin + x * width, y: size.height - margin - (y + 0.35) * unit)
    }

    private static func unplace(_ point: CGPoint, _ size: CGSize) -> (Double, Double) {
        let width = size.width - 2 * margin, unit = (size.height - 2 * margin) / 1.7
        let x = ((point.x - margin) / max(width, 1)).clampedFinite(0...1)
        let y = ((size.height - margin - point.y) / max(unit, 1) - 0.35).clampedFinite(-0.35...1.35)
        return ((x * 100).rounded() / 100, (y * 100).rounded() / 100)
    }
}

/// The last few seconds of a number as the prototype runs: what a Value Graph passes on,
/// with the highest and lowest it shows.
struct LiveGraphView: View {
    let store: DocumentStore
    let ref: PortRef
    let low: Double
    let high: Double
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
                let area = CGRect(origin: .zero, size: size).insetBy(dx: 6, dy: 8)
                var path = Path()
                for (index, value) in values.enumerated() {
                    let point = CGPoint(
                        x: area.minX + area.width * Double(index) / Double(GraphSamples.capacity - 1),
                        y: area.maxY - ((value - bottom) / (top - bottom)).clampedFinite(-0.05...1.05) * area.height
                    )
                    if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
                }
                context.stroke(path, with: .style(.tint), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            }
            if values.count > 1 {
                VStack {
                    Text(Value.format(top)).frame(maxWidth: .infinity, alignment: .trailing)
                    Spacer()
                    Text(Value.format(bottom)).frame(maxWidth: .infinity, alignment: .trailing)
                }
                .font(PanelStyle.caption)
                .foregroundStyle(.tertiary)
                .padding(4)
            } else {
                Text("Plots as the prototype runs")
                    .font(PanelStyle.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(height: 64)
        .background(Canvas2.well())
        .onAppear {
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
