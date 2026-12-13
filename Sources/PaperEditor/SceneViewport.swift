import AppKit
import PaperEngine
import PaperHost
import PaperModel
import PaperRender
import simd
import SwiftUI

/// Freeze the camera and parent frame for one drag. In particular, doubling
/// the parent's scale must halve the local distance covered by the pointer.
struct SceneDrag {
    enum Mode: String, CaseIterable { case move = "Move", rotate = "Rotate", scale = "Scale", orbit = "Orbit" }
    let scene: SceneUse
    let object: SceneObject?
    let mode: Mode
    let size: Size2
    let axis: Int?

    /// An axis shorter than this on screen, per unit of its length, points nearly at the
    /// camera: it has no handle and cannot be dragged along.
    static let shortestAxis: Float = 0.08

    /// The axis whose handle is under `point`: `handles` is the origin, then X, Y and Z. A
    /// collapsed handle sits on the origin, which drags freely, so it is never grabbed.
    static func axis(at point: CGPoint, handles: [CGPoint]) -> Int? {
        guard let origin = handles.first else { return nil }
        return handles.dropFirst().enumerated().first { _, handle in
            handle != origin && hypot(handle.x - point.x, handle.y - point.y) < 13
        }?.offset
    }

    /// Project an axis at the selected pivot. The depth term matters off center,
    /// especially when dragging along Z with a nearly head-on camera.
    static func axisDirection(_ axis: SIMD4<Float>, at pivot: SIMD4<Float>) -> SIMD2<Float> {
        let depth = max(-pivot.z, 0.00001)
        return SIMD2(axis.x + pivot.x * axis.z / depth, -axis.y - pivot.y * axis.z / depth)
    }

    func changes(_ delta: CGSize) -> [String: Double] {
        let x = delta.width, y = delta.height
        if mode == .orbit {
            return ["cameraYaw": scene.number("cameraYaw") - x * 0.35,
                    "cameraPitch": min(89, max(-89, scene.number("cameraPitch") + y * 0.35))]
        }
        guard let object else { return [:] }
        switch mode {
        case .move:
            let space = SceneSpace(scene)
            guard let placement = space[object.id], placement.visible else { return [:] }
            let c = placement.world[3]
            let view = SceneMath.view(of: scene)
            let depth = -(view * c).z
            guard depth > 0 else { return [:] }
            let p = SceneMath.projection(of: scene, aspect: Float(size.width / size.height))
            let units = depth * 2 / (Float(size.height) * p[1].y)
            let pointer = SIMD2(Float(x), Float(y)) * units
            var translation = SIMD3<Float>.zero
            if let axis {
                let a = view * placement.parent[axis]
                let tangent = Self.axisDirection(a, at: view * c)
                let reach = simd_length(Self.axisDirection(view * simd_normalize(placement.parent[axis]), at: view * c))
                guard reach > Self.shortestAxis, simd_length_squared(tangent) > 1e-10 else { return [:] }
                let projection = simd_dot(pointer, tangent) / simd_length_squared(tangent)
                translation[axis] = projection / max(0.05, 1 + projection * a.z / depth)
            } else {
                let v = view.transpose * SIMD4(pointer.x, -pointer.y, 0, 0)
                let local = placement.parent.inverse * SIMD4(v.x, v.y, v.z, 0)
                translation = SIMD3(local.x, local.y, local.z)
            }
            var values: [String: Double] = [:]
            for (i, key) in ["x", "y", "z"].enumerated() where axis == nil || axis == i {
                values[key] = object.number(key) + Double(translation[i])
            }
            return values
        case .rotate:
            return ["rotationY": object.number("rotationY") + x * 0.5, "rotationX": object.number("rotationX") + y * 0.5]
        case .scale:
            let factor = exp(min(8, max(-8, (x - y) / 160)))
            var values: [String: Double] = [:]
            for key in ["scale", "scaleX", "scaleY", "scaleZ"] where key == "scale" || object.isSet(key) {
                values[key] = min(10000, max(0.0001, object.number(key) * factor))
            }
            return values
        case .orbit: return [:]
        }
    }
}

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
