import AppKit
import PaperEngine
import PaperHost
import PaperModel
import PaperRender
import simd
import SwiftUI

/// A dedicated editing surface keeps prototype touches and editing gestures
/// separate. The sheet previews the stored pose plus a snapshot of live cables.
struct SceneViewport: View {
    let store: DocumentStore
    let id: LayerID
    @Binding var selection: String?
    @Environment(\.dismiss) private var dismiss
    @State private var mode = SceneDrag.Mode.move
    @State private var drag: SceneDrag?
    @State private var moved = false
    @State private var frozen: [SceneUse.Key: Value] = [:]
    @State private var locked: Set<String> = []
    @State private var camera: [String: Value] = [:]
    @State private var selected: Set<String> = []
    @State private var frame: SceneDrag.Frame = .parent
    @State private var snap = false
    @State private var guides = false
    @State private var blocked = false
    @State private var showInspector = true
    @State private var filter = ""

    private var layer: Layer? { store.document.layer(id) }
    private var pose: SceneUse {
        var scene = layer?.scene ?? SceneUse()
        for (key, value) in frozen { scene.set(value, for: key) }
        for (key, value) in camera { scene.values[key] = value }
        return scene.applyingMaterials()
    }

    var body: some View {
        let scene = pose
        let objects = scene.objects.filter { $0.shape != .material }
        let object = objects.first { selected.contains($0.id) }
        VStack(spacing: 0) {
            tools(scene, object)
            Divider()
            HSplitView {
                SceneBrowser(store: store, id: id, scene: scene, locked: locked, selected: $selected, filter: $filter)
                    .frame(minWidth: 185, idealWidth: 210, maxWidth: 245)
                stage(scene, object)
                if showInspector {
                    if let object {
                        SceneObjectInspector(store: store, id: id, scene: scene, object: object,
                                             selected: selected, locked: locked)
                            .id(object.id)
                            .frame(minWidth: 300, idealWidth: 310, maxWidth: 338)
                    } else {
                        ContentUnavailableView("No Selection", systemImage: "cube",
                                               description: Text("Select an object to edit its properties."))
                            .frame(minWidth: 300, idealWidth: 310, maxWidth: 338)
                    }
                }
            }
            Divider()
            footer(object)
        }
        .frame(minWidth: 940, idealWidth: 1140, maxWidth: .infinity, minHeight: 520, idealHeight: 700, maxHeight: .infinity)
        .onAppear {
            if let start = objects.first(where: { $0.id == selection }) ?? objects.first { selected = [start.id] }
            guard let node = store.viewNode(for: id) else { return }
            let live = store.runtime?.resolved.find(id)?.scene
            for cable in store.document.graph.connections where cable.to.node == node.id {
                if let key = SceneUse.key(port: cable.to.port) {
                    locked.insert(key.port)
                    frozen[key] = live?.value(for: key)
                }
            }
        }
        .onChange(of: selected) { _, ids in
            blocked = false
            selection = objects.first { ids.contains($0.id) }?.id
        }
        .onChange(of: objects.map(\.id)) { _, ids in selected.formIntersection(ids) }
        .onDisappear {
            if drag != nil { store.endInteractive("Transform Object") }
            selection = object?.id
        }
    }

    private func tools(_ scene: SceneUse, _ object: SceneObject?) -> some View {
        HStack(spacing: 12) {
            cameraMenu(scene)
            ControlGroup {
                Button("Zoom Out", systemImage: "minus.magnifyingglass") {
                    camera["cameraDistance"] = .number(Self.zoom(scene, by: 0.8))
                }.help("Zoom out")
                Button("Zoom In", systemImage: "plus.magnifyingglass") {
                    camera["cameraDistance"] = .number(Self.zoom(scene, by: 1.25))
                }.help("Zoom in")
                Button("Center on Selection", systemImage: "scope") {
                    if let object { camera.merge(Self.center(scene, on: object.id)) { _, new in new } }
                }.help("Center the camera on the selected object").disabled(object == nil)
            }
            .labelStyle(.iconOnly).fixedSize()
            Spacer(minLength: 0)
            Picker("Tool", selection: $mode) {
                Label("Move", systemImage: "arrow.up.and.down.and.arrow.left.and.right").tag(SceneDrag.Mode.move)
                Label("Rotate", systemImage: "rotate.right").tag(SceneDrag.Mode.rotate)
                Label("Scale", systemImage: "arrow.up.left.and.arrow.down.right").tag(SceneDrag.Mode.scale)
                Label("Orbit", systemImage: "rotate.3d").tag(SceneDrag.Mode.orbit)
            }
            .labelsHidden().pickerStyle(.segmented).fixedSize()
            .onChange(of: mode) { blocked = false }
            Picker("Move axes", selection: $frame) {
                ForEach(SceneDrag.Frame.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.labelsHidden().fixedSize().disabled(mode != .move).help("Coordinate system for move handles")
            Spacer(minLength: 0)
            Toggle("Snap", systemImage: "grid", isOn: $snap)
                .disabled(mode == .orbit).help("Snap to tenths or 15 degrees")
            Toggle("Guides", systemImage: "viewfinder", isOn: $guides)
                .help("Show lights, target, frame, paths and colliders")
            Toggle("Inspector", systemImage: "sidebar.right", isOn: $showInspector)
                .labelStyle(.iconOnly).help("Show or hide object properties")
        }
        .toggleStyle(.button)
        .padding(.horizontal, 16).padding(.vertical, 12)
    }

    private func stage(_ scene: SceneUse, _ object: SceneObject?) -> some View {
        let bounds = layer?.value(.size).sizeValue ?? .zero
        return viewport(scene, object)
            .aspectRatio(bounds.width > 0 && bounds.height > 0 ? bounds.width / bounds.height : 1.5, contentMode: .fit)
            .padding(24)
            .frame(minWidth: 340, maxWidth: .infinity, maxHeight: .infinity)
            .background {
                Canvas { context, size in
                    var dots = Path()
                    for x in stride(from: 8.0, to: size.width, by: 16) {
                        for y in stride(from: 8.0, to: size.height, by: 16) {
                            dots.addEllipse(in: CGRect(x: x, y: y, width: 1.5, height: 1.5))
                        }
                    }
                    context.fill(dots, with: .color(.primary.opacity(0.13)))
                }.background(.black.opacity(0.08))
            }
    }

    private func footer(_ object: SceneObject?) -> some View {
        let cameraLocked = camera.keys.contains { locked.contains(SceneUse.portID($0)) }
        return HStack(spacing: 12) {
            if let object {
                Label(selected.count > 1 ? "\(selected.count) selected" : object.name, systemImage: SceneSections.symbol(object.shape))
                    .lineLimit(1).fontWeight(.medium).truncationMode(.middle)
            }
            Group {
                if blocked {
                    Label("Cabled or unavailable axes stay fixed.", systemImage: "lock")
                } else if mode == .orbit || drag?.mode == .orbit {
                    Text("Drag to orbit the preview.")
                } else if object?.value("visible").boolValue == false {
                    Text("This object is hidden. Use the eye in the list to show it.")
                } else if object?.shape == .light && mode != .move {
                    Text("Use Move to position the light.")
                } else if let object, selected.count > 1 {
                    Text("Transforms edit \(object.name).")
                } else if object == nil {
                    Text("Click an object or add one to the scene.")
                } else {
                    Text("Drag to \(mode.rawValue.lowercased()) or use an axis handle. Option-drag to orbit.")
                }
            }.foregroundStyle(.secondary).font(.callout).lineLimit(1)
            Spacer()
            if !camera.isEmpty {
                Label(cameraLocked ? "Camera cabled" : "Camera preview", systemImage: cameraLocked ? "lock" : "camera")
                    .foregroundStyle(.secondary).font(.callout)
                Button("Reset View") { camera = [:] }
                Button("Use Camera") {
                    let values = camera
                    store.setScene(of: id, named: "Set Camera") { scene in
                        for (key, value) in values { scene.set(value, for: .init(input: key)) }
                    }
                    camera = [:]
                }.disabled(cameraLocked)
            }
            Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
    }

    private func viewport(_ scene: SceneUse, _ object: SceneObject?) -> some View {
        GeometryReader { proxy in
            let size = Size2(width: proxy.size.width, height: proxy.size.height)
            let points = handles(scene, object, size)
            ZStack(alignment: .topLeading) {
                ScenePreview(store: store, scene: scene, id: id, size: size, moving: moved, fill: layer?.value(.fill) ?? .color(.clear))
                    .background(.black).clipped()
                    .overlay(Rectangle().strokeBorder(.primary.opacity(0.12)))
                    .shadow(color: .black.opacity(0.2), radius: 8, y: 3)
                if guides { SceneGuides(scene: scene, size: size, store: store).clipped() }
                if let origin = points.first {
                    if mode == .move || (mode != .orbit && object?.shape != .light) {
                        ForEach(Array(points.dropFirst().enumerated()), id: \.offset) { index, point in
                            if point != origin {
                                let tint: Color = [.red, .green, .blue][index]
                                Path { p in p.move(to: origin); p.addLine(to: point) }.stroke(tint, lineWidth: 2)
                                Text(["X", "Y", "Z"][index]).font(.caption.bold()).foregroundStyle(.white)
                                    .frame(width: 21, height: 21).background(tint, in: Circle()).position(point)
                            }
                        }
                    }
                    Circle().stroke(.white, lineWidth: 2).frame(width: 12, height: 12).shadow(radius: 2).position(origin)
                }
            }
            .contentShape(Rectangle().inset(by: -24))
            .gesture(DragGesture(minimumDistance: 0).onChanged { event in
                if drag == nil {
                    let tool: SceneDrag.Mode = NSEvent.modifierFlags.contains(.option) ? .orbit : mode
                    let axis = tool != .orbit ? SceneDrag.axis(at: event.startLocation, handles: points) : nil
                    // Only an extended handle accepts drags outside the rendered frame.
                    guard axis != nil || CGRect(origin: .zero, size: proxy.size).contains(event.startLocation) else { return }
                    drag = SceneDrag(scene: scene, object: object, mode: tool, size: size, axis: axis, frame: frame, snap: snap)
                    blocked = false
                }
                guard let drag, moved || hypot(event.translation.width, event.translation.height) > 2 else { return }
                moved = true
                let changes = drag.changes(event.translation)
                if drag.mode == .orbit { camera.merge(changes.mapValues(Value.number)) { _, v in v }; return }
                guard let target = drag.object else { return }
                if target.shape == .light && drag.mode != .move { blocked = true; return }
                let allowed = changes.filter { !locked.contains(SceneUse.portID(object: target.id, $0.key)) }
                blocked = allowed.count != changes.count
                if !allowed.isEmpty {
                    store.setScene(of: id, interactive: true) { scene in
                        for (key, value) in allowed { scene.set(.number(value), for: .init(object: target.id, input: key)) }
                    }
                }
            }.onEnded { event in
                if drag != nil, !moved,
                   let hit = SceneSpace(scene).pick(Point2(x: event.location.x, y: event.location.y), size: size, editing: true, models: store.runtime?.sceneModels ?? [:]) {
                    filter = ""
                    if NSEvent.modifierFlags.contains(.command) {
                        if !selected.insert(hit.id).inserted { selected.remove(hit.id) }
                    } else {
                        selected = [hit.id]
                    }
                }
                store.endInteractive("Transform Object")
                moved = false
                drag = nil
            })
        }
    }

    static func zoom(_ scene: SceneUse, by factor: Double) -> Double {
        let current = scene.number("cameraDistance").clampedFinite(0.05...1000)
        return (current / factor).clampedFinite(0.05...1000)
    }

    static func center(_ scene: SceneUse, on id: String) -> [String: Value] {
        guard let entry = SceneSpace(scene)[id] else { return [:] }
        let p = entry.world[3]
        guard p.x.isFinite, p.y.isFinite, p.z.isFinite else { return [:] }
        return ["cameraTargetX": .number(Double(p.x)), "cameraTargetY": .number(Double(p.y)),
                "cameraTargetZ": .number(Double(p.z))]
    }

    private func cameraMenu(_ scene: SceneUse) -> some View {
        Menu(scene.value("cameraOrthographic").boolValue ? "Orthographic" : "Perspective", systemImage: "camera") {
            ForEach(["Front", "Side", "Top", "Perspective"], id: \.self) { view in
                Button(view) {
                    camera["cameraOrthographic"] = .bool(view != "Perspective")
                    if view != "Perspective" {
                        camera["cameraPitch"] = .number(view == "Top" ? 90 : 0)
                        camera["cameraYaw"] = .number(view == "Side" ? 90 : 0)
                    }
                }
            }
            Divider()
            Button("Save Shot") {
                let names = Set((scene.shots ?? []).map(\.name))
                var index = 1
                while names.contains("Shot \(index)") { index += 1 }
                let shot = SceneUse.Shot(name: "Shot \(index)", scene: scene)
                store.setScene(of: id, named: "Save Shot") { $0.shots = ($0.shots ?? []) + [shot] }
            }
            ForEach(scene.shots ?? []) { shot in
                Button(shot.name) { camera = shot.values }
            }
            if let shots = scene.shots {
                Menu("Delete Shot") {
                    ForEach(shots) { shot in
                        Button(shot.name) { store.setScene(of: id, named: "Delete Shot") { $0.shots?.removeAll { $0.id == shot.id } } }
                    }
                }
            }
        }.fixedSize()
    }

    /// A pivot near the frame edge can use the stage margin. The center
    /// of each handle stays at least one hit radius inside the margin.
    static func handle(from origin: CGPoint, direction: CGVector, size: Size2) -> CGPoint {
        func reach(_ p: CGFloat, _ d: CGFloat, _ extent: CGFloat) -> CGFloat {
            if d > 0 { return (extent + 11 - p) / d }
            if d < 0 { return (-11 - p) / d }
            return .infinity
        }
        let length = min(58, reach(origin.x, direction.dx, size.width), reach(origin.y, direction.dy, size.height))
        guard length > 15 else { return origin }
        return CGPoint(x: origin.x + length * direction.dx, y: origin.y + length * direction.dy)
    }

    private func handles(_ scene: SceneUse, _ object: SceneObject?, _ size: Size2) -> [CGPoint] {
        guard let object, let entry = SceneSpace(scene)[object.id], entry.visible else { return [] }
        let c = entry.world[3]
        guard let point = SceneMath.screenPoint(SIMD3(c.x, c.y, c.z), in: scene, size: size),
              point.x.isFinite, point.y.isFinite else { return [] }
        let origin = CGPoint(x: point.x, y: point.y)
        guard CGRect(origin: .zero, size: CGSize(width: size.width, height: size.height)).contains(origin) else { return [] }
        let view = SceneMath.view(of: scene)
        return [origin] + (0..<3).map { i in
            let basis = SceneDrag.basis(mode == .move ? frame : .local, entry)
            let v = SceneDrag.axisDirection(view * simd_normalize(basis[i]), at: view * c,
                                            orthographic: scene.value("cameraOrthographic").boolValue)
            let length = hypot(v.x, v.y)
            guard length > SceneDrag.shortestAxis else { return origin }
            return Self.handle(from: origin, direction: CGVector(dx: CGFloat(v.x / length), dy: CGFloat(v.y / length)), size: size)
        }
    }
}

struct ScenePreview: NSViewRepresentable {
    let store: DocumentStore
    let scene: SceneUse
    let id: LayerID
    let size: Size2
    var moving = false
    let fill: Value

    func makeCoordinator() -> LayerRenderer {
        let renderer = LayerRenderer()
        SceneAssetClient(assets: { [weak store] in store?.assets ?? [:] }, fetches: false).attach(to: renderer)
        return renderer
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.wantsLayer = true
        view.layer?.addSublayer(context.coordinator.rootLayer)
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        let renderer = context.coordinator
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        renderer.rootLayer.frame = CGRect(x: 0, y: 0, width: size.width, height: size.height)
        CATransaction.commit()
        renderer.contentsScale = view.window?.backingScaleFactor ?? 2
        var layer = Layer(id: id, kind: .view, properties: [.size: .size(size), .fill: fill])
        layer.scene = scene
        renderer.waitsForGPU = !moving
        renderer.movingPreview = moving
        renderer.render(ResolvedLayer(layer))
    }
}
