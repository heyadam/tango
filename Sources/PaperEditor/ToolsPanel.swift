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
                Section("Controls") {
                    ForEach(loose, id: \.self) { id in
                        if let node = store.document.graph.node(id) { ControlRow(store: store, node: node) }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .controlSize(.small)
        .scrollContentBackground(.hidden)
        .background(.background)
    }

    /// Whether there is anything to show.
    static func hasControls(_ store: DocumentStore) -> Bool {
        !store.tools.isEmpty || !store.document.graph.looseControls.isEmpty
    }
}

/// A tool's name, and what can be done with the whole tool.
private struct ToolHeader: View {
    let store: DocumentStore
    let tool: DesignTool
    @State private var renaming = false
    @State private var name = ""

    var body: some View {
        HStack {
            Text(tool.name)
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
                Image(systemName: "ellipsis.circle")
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

    private func editing(_ began: Bool) {
        // A change still ending (a color picked a moment ago) is its own step, not this drag's.
        if began { store.beginGesture() }
        dragging = began
        if !began { store.endInteractive("Change \(label)") }
    }

    var body: some View {
        Group {
            if node.kind != PatchKind.graph, ports.inputs.contains(where: { cabled($0.id) }) {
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
                Stepper(
                    unit?.format(number("value")) ?? Value.format(number("value")),
                    value: Binding(get: { number("value") }, set: { set("value", .number(range.fit($0))) }),
                    in: min(range.min, range.max)...max(range.min, range.max), step: range.step
                )
                .monospacedDigit()
            } label: { title }
        case PatchKind.toggle:
            Toggle(isOn: Binding(get: { value("value").boolValue }, set: { set("value", .bool($0)) })) { title }
        case PatchKind.colorControl:
            ColorPicker(selection: Binding(
                get: { value("value").colorValue.color },
                set: { drag("value", .color(ColorValue($0))) }
            )) { title }
        case PatchKind.picker:
            let options = PatchKind.choices(value("options").textValue)
            let picker = Picker(selection: Binding(get: { value("value").textValue }, set: { set("value", .text($0)) })) {
                ForEach(options, id: \.self) { Text($0).tag($0) }
            } label: { title }
            if options.count <= 3 { picker.pickerStyle(.segmented) } else { picker.pickerStyle(.menu) }
        case PatchKind.textControl:
            ControlTextField(label: label, text: value("value").textValue) { set("value", .text($0)) }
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
                LabeledContent {
                    Text(CubicBezier(x1: number("x1"), y1: number("y1"), x2: number("x2"), y2: number("y2")).text)
                        .font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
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
    @FocusState private var focused: Bool

    private var shown: String { unit?.format(value) ?? Value.format(value) }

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
                if now { draft = Value.format(value * (unit?.scale ?? 1)) } else { commit() }
            }
            .onSubmit { commit() }
            .onExitCommand {
                draft = shown
                focused = false
            }
            .help("Click to type a value")
    }

    private func commit() {
        let parsed = (unit ?? ControlUnit(suffix: "", scale: 1)).parse(draft)
        if let parsed, parsed != value { onCommit(parsed) }
        draft = unit?.format(parsed ?? value) ?? Value.format(parsed ?? value)
    }
}

/// A text field that writes its text when Return is pressed or it loses focus.
private struct ControlTextField: View {
    let label: String
    let text: String
    let onCommit: (String) -> Void
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField(label, text: $draft)
            .focused($focused)
            .onSubmit { onCommit(draft) }
            .onChange(of: focused) { _, now in if !now, draft != text { onCommit(draft) } }
            .onAppear { draft = text }
            .onChange(of: text) { _, new in if !focused { draft = new } }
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
        case let .color(c): c.hex
        default: value.textValue
        }
    }
}

// MARK: Drawn controls

/// A square to drag a point in, between `low` (top left) and `high` (bottom right).
struct XYPad: View {
    let point: Point2
    let low: Point2
    let high: Point2
    let onEditing: (Bool) -> Void
    let onChange: (Point2) -> Void
    @State private var active = false
    /// Resets when the drag ends or is cut off, which `onEnded` does not hear of.
    @GestureState private var held = false

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let x = Self.fraction(point.x, low.x, high.x) * size.width
            let y = Self.fraction(point.y, low.y, high.y) * size.height
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 6).fill(.quaternary)
                Path { path in
                    path.move(to: CGPoint(x: x, y: 0)); path.addLine(to: CGPoint(x: x, y: size.height))
                    path.move(to: CGPoint(x: 0, y: y)); path.addLine(to: CGPoint(x: size.width, y: y))
                }
                .stroke(.tertiary, lineWidth: 1)
                Circle().fill(.tint).frame(width: 12, height: 12).position(x: x, y: y)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).updating($held) { _, state, _ in state = true }.onChanged { drag in
                if !active { active = true; onEditing(true) }
                let fx = (drag.location.x / max(size.width, 1)).clampedFinite(0...1)
                let fy = (drag.location.y / max(size.height, 1)).clampedFinite(0...1)
                onChange(Point2(x: Self.round(low.x + (high.x - low.x) * fx), y: Self.round(low.y + (high.y - low.y) * fy)))
            })
        }
        .aspectRatio(1.6, contentMode: .fit)
        .onChange(of: held) { _, now in finish(now) }
        .onDisappear { finish(false) }
    }

    private func finish(_ stillHeld: Bool) {
        guard !stillHeld, active else { return }
        active = false
        onEditing(false)
    }

    private static func fraction(_ v: Double, _ a: Double, _ b: Double) -> Double { b == a ? 0.5 : ((v - a) / (b - a)).clampedFinite(0...1) }
    private static func round(_ v: Double) -> Double { (v * 1000).rounded() / 1000 }
}

/// How a spring with this response and damping moves from 0 to 1: the curve
/// `Spring.step` draws, over a little more than its response.
struct SpringCurveView: View {
    let response: Double
    let damping: Double

    var body: some View {
        Canvas { context, size in
            let seconds = max(min(response, 2), 0.05) * 2.5
            let steps = 120
            var position = 0.0, velocity = 0.0
            var points: [CGPoint] = [CGPoint(x: 0, y: size.height * 0.8)]
            for step in 1...steps {
                (position, velocity) = Spring.step(
                    position: position, velocity: velocity, target: 1, response: response, dampingRatio: damping, dt: seconds / Double(steps)
                )
                let y = size.height * 0.8 - position.clampedFinite(-0.2...1.6) * size.height * 0.6
                points.append(CGPoint(x: size.width * Double(step) / Double(steps), y: y))
            }
            var target = Path()
            target.move(to: CGPoint(x: 0, y: size.height * 0.2))
            target.addLine(to: CGPoint(x: size.width, y: size.height * 0.2))
            context.stroke(target, with: .style(.tertiary), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            var curve = Path()
            curve.addLines(points)
            context.stroke(curve, with: .style(.tint), lineWidth: 2)
        }
        .frame(height: 64)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
    }
}

/// A cubic Bézier timing curve with its two handles to drag. Time runs left to right,
/// progress bottom to top; a handle may go past the top or bottom, for an overshoot.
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
            // Progress from -0.5 to 1.5 fits in the square, so overshoots show.
            let inset = size.height * 0.25
            let unit = size.height - 2 * inset
            let start = Self.place(0, 0, size), end = Self.place(1, 1, size)
            let first = Self.place(bezier.x1, bezier.y1, size), second = Self.place(bezier.x2, bezier.y2, size)
            ZStack {
                RoundedRectangle(cornerRadius: 6).fill(.quaternary.opacity(0.5))
                Path { path in
                    path.move(to: start); path.addLine(to: first)
                    path.move(to: end); path.addLine(to: second)
                }
                .stroke(.secondary, lineWidth: 1)
                Path { path in
                    path.move(to: start)
                    path.addCurve(to: end, control1: first, control2: second)
                }
                .stroke(.tint, lineWidth: 2)
                ForEach([first, second].indices, id: \.self) { index in
                    Circle().fill(.background).stroke(.tint, lineWidth: 2).frame(width: 12, height: 12)
                        .position([first, second][index])
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).updating($dragging) { _, state, _ in state = true }.onChanged { drag in
                let handle = held ?? (hypot(drag.startLocation.x - first.x, drag.startLocation.y - first.y)
                    <= hypot(drag.startLocation.x - second.x, drag.startLocation.y - second.y) ? 0 : 1)
                if held == nil {
                    held = handle
                    onEditing(true)
                }
                let x = (drag.location.x / max(size.width, 1)).clampedFinite(0...1)
                let y = ((size.height - inset - drag.location.y) / max(unit, 1)).clampedFinite(-0.5...1.5)
                var next = bezier
                if handle == 0 { next = CubicBezier(x1: x, y1: y, x2: bezier.x2, y2: bezier.y2) }
                else { next = CubicBezier(x1: bezier.x1, y1: bezier.y1, x2: x, y2: y) }
                onChange(next)
            })
        }
        .aspectRatio(1.6, contentMode: .fit)
        .onChange(of: dragging) { _, now in finish(now) }
        .onDisappear { finish(false) }
    }

    private func finish(_ stillHeld: Bool) {
        guard !stillHeld, held != nil else { return }
        held = nil
        onEditing(false)
    }

    private static func place(_ x: Double, _ y: Double, _ size: CGSize) -> CGPoint {
        let inset = size.height * 0.25
        return CGPoint(x: x * size.width, y: size.height - inset - y * (size.height - 2 * inset))
    }
}

/// The last few seconds of a number as the prototype runs: what a Value Graph passes on.
struct LiveGraphView: View {
    let store: DocumentStore
    let ref: PortRef
    let low: Double
    let high: Double
    @State private var samples = GraphSamples()

    var body: some View {
        _ = samples.revision
        let values = samples.values
        return Canvas { context, size in
            guard values.count > 1 else { return }
            let fits = low == 0 && high == 0
            let bottom = fits ? (values.min() ?? 0) : min(low, high)
            var top = fits ? (values.max() ?? 1) : max(low, high)
            if top - bottom < 1e-9 { top = bottom + 1 }
            var path = Path()
            for (index, value) in values.enumerated() {
                let point = CGPoint(
                    x: size.width * Double(index) / Double(GraphSamples.capacity - 1),
                    y: size.height - ((value - bottom) / (top - bottom)).clampedFinite(-0.1...1.1) * size.height
                )
                if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
            context.stroke(path, with: .style(.tint), lineWidth: 1.5)
        }
        .frame(height: 56)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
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

    public static func bitmap(of store: DocumentStore, appearance: NSAppearance) -> NSBitmapImageRep? {
        let tools = NSHostingView(rootView: ToolsPanelView(store: store))
        tools.appearance = appearance
        tools.frame = CGRect(x: 0, y: 0, width: ViewerRowView.toolsWidth, height: 1200)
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
        let height = min(max(tools.fittingSize.height, 200), 1200)
        window.setContentSize(NSSize(width: ViewerRowView.toolsWidth, height: height))
        settle(0.3)
        tools.layoutSubtreeIfNeeded()
        guard let bitmap = tools.bitmapImageRepForCachingDisplay(in: tools.bounds) else { return nil }
        appearance.performAsCurrentDrawingAppearance { tools.cacheDisplay(in: tools.bounds, to: bitmap) }
        return bitmap
    }
}
