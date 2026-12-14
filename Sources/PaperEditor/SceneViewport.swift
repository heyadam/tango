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
    @State private var camera: [String: Double] = [:]
    @State private var blocked = false

    private var layer: Layer? { store.document.layer(id) }
    private var pose: SceneUse {
        var scene = layer?.scene ?? SceneUse()
        for (key, value) in frozen { scene.set(value, for: key) }
        for (key, value) in camera { scene.values[key] = .number(value) }
        return scene.applyingMaterials()
    }

    var body: some View {
        let scene = pose
        let objects = scene.objects.filter { $0.shape != .material }
        let object = objects.first { $0.id == selection } ?? objects.first
        let bounds = layer?.value(.size).sizeValue ?? .zero
        VStack(spacing: 12) {
            HStack {
                Picker("Object", selection: Binding(get: { object?.id ?? "" }, set: { selection = $0 })) {
                    if objects.isEmpty { Text("None").tag("") }
                    ForEach(objects) { Text($0.name).tag($0.id) }
                }.frame(maxWidth: 250)
                if let parent = object?.parentID {
                    Button("Parent", systemImage: "arrow.up.to.line") { selection = parent }
                        .labelStyle(.iconOnly).help("Select parent group")
                }
                Spacer()
                Picker("Tool", selection: $mode) {
                    ForEach(SceneDrag.Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
            }
            GeometryReader { proxy in
                let size = Size2(width: proxy.size.width, height: proxy.size.height)
                let points = handles(scene, object, size)
                ZStack(alignment: .topLeading) {
                    ScenePreview(store: store, scene: scene, id: id, size: size, fill: layer?.value(.fill) ?? .color(.clear))
                    if let origin = points.first {
                        if mode == .move {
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
                .background(.black).clipped().contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { event in
                    if drag == nil {
                        let axis = mode == .move ? SceneDrag.axis(at: event.startLocation, handles: points) : nil
                        drag = SceneDrag(scene: scene, object: object, mode: mode, size: size, axis: axis)
                        blocked = false
                    }
                    guard let drag, moved || hypot(event.translation.width, event.translation.height) > 2 else { return }
                    moved = true
                    let changes = drag.changes(event.translation)
                    if drag.mode == .orbit { camera.merge(changes) { _, v in v }; return }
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
                    if !moved,
                       let hit = SceneSpace(scene).pick(Point2(x: event.location.x, y: event.location.y), size: size, editing: true) {
                        selection = hit.id
                    }
                    store.endInteractive("Transform Object")
                    moved = false
                    drag = nil
                })
            }
            .aspectRatio(bounds.width > 0 && bounds.height > 0 ? bounds.width / bounds.height : 1.5, contentMode: .fit)
            HStack {
                Text(blocked ? "Cabled or unavailable axes stay fixed." : "Click to select. Drag to edit the selection. Orbit changes the preview.")
                    .foregroundStyle(.secondary).font(.callout)
                Spacer()
                Button("Reset View") { camera = [:] }.disabled(camera.isEmpty)
                Button("Use Camera") {
                    let values = camera
                    store.setScene(of: id, named: "Set Camera") { scene in
                        for (key, value) in values { scene.set(.number(value), for: .init(input: key)) }
                    }
                    camera = [:]
                }.disabled(camera.isEmpty || camera.keys.contains { locked.contains(SceneUse.portID($0)) })
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(18).frame(width: 850, height: 624)
        .onAppear {
            guard let node = store.viewNode(for: id) else { return }
            let live = store.runtime?.resolved.find(id)?.scene
            for cable in store.document.graph.connections where cable.to.node == node.id {
                if let key = SceneUse.key(port: cable.to.port) {
                    locked.insert(key.port)
                    frozen[key] = live?.value(for: key)
                }
            }
        }
        .onDisappear { if drag != nil { store.endInteractive("Transform Object") } }
    }

    private func handles(_ scene: SceneUse, _ object: SceneObject?, _ size: Size2) -> [CGPoint] {
        guard let object, let entry = SceneSpace(scene)[object.id], entry.visible else { return [] }
        let c = entry.world[3]
        guard let point = SceneMath.screenPoint(SIMD3(c.x, c.y, c.z), in: scene, size: size),
              point.x.isFinite, point.y.isFinite else { return [] }
        let origin = CGPoint(x: point.x, y: point.y)
        let view = SceneMath.view(of: scene)
        return [origin] + (0..<3).map { i in
            let v = SceneDrag.axisDirection(view * simd_normalize(entry.parent[i]), at: view * c)
            let length = hypot(v.x, v.y)
            guard length > SceneDrag.shortestAxis else { return origin }
            return CGPoint(x: origin.x + 58 * CGFloat(v.x / length), y: origin.y + 58 * CGFloat(v.y / length))
        }
    }
}

private struct ScenePreview: NSViewRepresentable {
    let store: DocumentStore
    let scene: SceneUse
    let id: LayerID
    let size: Size2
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
        renderer.render(ResolvedLayer(layer))
    }
}
