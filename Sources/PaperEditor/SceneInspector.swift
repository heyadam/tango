import AppKit
import PaperEngine
import PaperHost
import PaperModel
import PaperRender
import SwiftUI
import UniformTypeIdentifiers

/// The Inspector's sections for a scene view: the scene's own inputs (camera, light,
/// surroundings), then a section for each thing in it, and a way to add one.
struct SceneSections: View {
    let store: DocumentStore
    let layer: Layer
    let scene: SceneUse
    @State private var selected: String?
    @State private var filter = ""
    @State private var editing = false
    @State private var assetRevision = 0

    static func matching(_ objects: [SceneObject], filter: String) -> [SceneObject] {
        let query = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return objects }
        return objects.filter { $0.name.localizedCaseInsensitiveContains(query) || $0.shape.displayName.localizedCaseInsensitiveContains(query) }
    }

    private var matches: [SceneObject] { Self.matching(scene.objects, filter: filter) }

    private func group(_ title: String, inputs: [SceneInput], object: String? = nil) -> some View {
        DisclosureGroup(title) {
            ForEach(inputs) { input in
                SceneInputRow(store: store, layer: layer, key: SceneUse.Key(object: object, input: input.id), input: input, name: input.name)
            }
        }
    }

    static func sceneGroup(_ input: SceneInput) -> String {
        switch input.id {
        case "focusDistance", "aperture", "fieldOfView": "Camera"
        case "bloom", "bloomThreshold", "exposure", "rayTracing", "rayQuality", "saturation", "contrast", "vignette", "toneMap", "contactShade", "edgeSmoothing", "refineStill", "temporal": "Rendering"
        case "weatherTime", "rain", "snow", "windX", "windZ", "wetness", "snowCover", "mistHeight", "mistDensity": "Weather"
        case "shadowSpan", "sunShafts", "bounceLight": "Lighting"
        default: input.id.hasPrefix("camera") ? "Camera" : input.id.hasPrefix("light") ? "Lighting" : "Environment and Fog"
        }
    }

    static func objectGroup(_ input: SceneInput) -> String {
        switch input.id {
        case "x", "y", "z", "rotationX", "rotationY", "rotationZ", "scale", "scaleX", "scaleY", "scaleZ": "Transform"
        case "color", "metalness", "roughness", "clearcoat", "coatRoughness", "sheen", "anisotropy", "opacity", "ior", "transmission", "softness", "emission", "emissionColor", "lightSpill": "Material"
        case "heightMap", "relief", "scatterMask": "Surface"
        case "surfaceFinish", "surfaceGrain", "detailScale", "scratches", "fingerprints", "edgeWear", "subsurface", "scatterColor", "thickness": "Finish"
        default: SceneObject.textureInputs.contains(input) ? "Textures" : "Settings"
        }
    }

    @ViewBuilder private func objectRows(_ object: SceneObject) -> some View {
        let inputs = SceneObject.inputs(for: object.shape)
        let sections = object.shape == .light ? ["Transform", "Light"] : ["Transform", "Settings", "Surface", "Material", "Finish", "Textures"]
        ForEach(sections, id: \.self) { section in
            let rows = inputs.filter { input in
                if input.id == "visible" || input.id == "pickable" { return false }
                if object.shape == .light && section == "Light" { return Self.objectGroup(input) != "Transform" }
                return Self.objectGroup(input) == section
            }
            if !rows.isEmpty { group(section, inputs: rows, object: object.id) }
        }
    }

    // A single prop can have dozens of parts. Only build the rows for the part
    // being edited, keeping the original inline layout for small scenes.
    private var inspected: [SceneObject] {
        guard scene.objects.count > 3 else { return scene.objects }
        let list = matches
        guard let current = list.first(where: { $0.id == selected }) ?? list.first else { return [] }
        return [current]
    }

    private func relation(_ object: SceneObject, parent: Bool) -> some View {
        let excluded = parent && object.shape == .group ? scene.descendants(of: object.id) : []
        let choices = scene.objects.filter {
            $0.shape == (parent ? .group : .material) && $0.id != object.id && !excluded.contains($0.id)
        }
        return Picker(parent ? "Parent" : "Material", selection: Binding(
            get: { (parent ? object.parentID : object.materialID) ?? "" },
            set: { choice in
                store.setScene(of: layer.id, named: parent ? "Change Parent" : "Assign Material") { scene in
                    guard let i = scene.objects.firstIndex(where: { $0.id == object.id }) else { return }
                    if parent { scene.objects[i].parentID = choice.isEmpty ? nil : choice }
                    else { scene.objects[i].materialID = choice.isEmpty ? nil : choice }
                }
            }
        )) {
            Text(parent ? "Scene" : "Local").tag("")
            ForEach(choices) { Text($0.name).tag($0.id) }
        }
    }

    var body: some View {
        Section {
            Button("Edit in 3D…", systemImage: "move.3d") {
                filter = ""
                editing = true
            }
            .sheet(isPresented: $editing) {
                SceneViewport(store: store, id: layer.id, selection: $selected)
                    .presentationSizing(.fitted)
            }
            ForEach(["Camera", "Lighting", "Environment and Fog", "Weather", "Rendering"], id: \.self) { section in
                group(section, inputs: SceneUse.inputs.filter { Self.sceneGroup($0) == section })
            }
        } header: {
            InspectorSectionHeader(title: "Scene", symbol: "cube")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text("Set Shadow Span to the width around the camera target that needs shadows. Sun Shafts uses the same map.")
                if !LayerRenderer.tracesRays { Text("This device uses raster lighting without traced reflections.") }
                if let file = scene.environmentFile, let problem = SceneSections.environmentProblem(file, store: store) {
                    Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
                if SceneSections.usesPolyHaven(scene) || store.document.graph.nodes.contains(where: { $0.kind.hasPrefix("polyHaven") }) {
                    // Poly Haven's terms ask that people be told where its assets come from.
                    Link("HDRIs, models and textures powered by Poly Haven (CC0)", destination: URL(string: "https://polyhaven.com")!)
                }
            }
        }
        if scene.objects.count > 3 {
            Section {
                TextField("Filter objects", text: $filter, prompt: Text("Filter by name or shape"))
                    .labelsHidden().textFieldStyle(.roundedBorder)
                if let current = inspected.first {
                    Picker("Object", selection: Binding(get: { current.id }, set: { selected = $0 })) {
                        ForEach(matches) { object in Text(object.name).tag(object.id) }
                    }
                } else {
                    Text("No matching objects").foregroundStyle(.secondary)
                }
                if !filter.isEmpty { Button("Clear Filter") { filter = "" } }
            } header: {
                Text("Objects (\(scene.objects.count))")
            }
        }
        ForEach(inspected) { object in
            Section {
                LabeledContent("Name") {
                    TextValueField(text: object.name) { store.renameSceneObject(object.id, to: $0, in: layer.id) }
                }
                if object.shape == .model {
                    LabeledContent("File") {
                        HStack(spacing: 6) {
                            Text(object.model ?? "None").lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                            Button("Choose…") { SceneSections.chooseModel(store: store, layer: layer.id, replacing: object.id) }
                        }
                    }
                }
                if object.shape != .material, scene.objects.contains(where: { $0.shape == .group }) {
                    relation(object, parent: true)
                }
                if object.takesMaterial {
                    if scene.objects.contains(where: { $0.shape == .material }) { relation(object, parent: false) }
                    if object.materialID == nil {
                        Button("Make Shared Material") { store.extractMaterial(from: object.id, in: layer.id) }
                    } else {
                        Text("Local values override the material. Reset an input to inherit it again.")
                            .font(.caption).foregroundStyle(.secondary)
                        if object.values.keys.contains(where: SceneObject.materialKeys.contains) {
                            Button("Reset Material Overrides") {
                                store.setScene(of: layer.id, named: "Reset Material Overrides") { scene in
                                    guard let i = scene.objects.firstIndex(where: { $0.id == object.id }) else { return }
                                    scene.objects[i].values = scene.objects[i].values.filter { !SceneObject.materialKeys.contains($0.key) }
                                }
                            }
                        }
                    }
                }
                if object.shape != .material, let visible = SceneObject.input("visible") {
                    SceneInputRow(store: store, layer: layer, key: SceneUse.Key(object: object.id, input: visible.id), input: visible, name: visible.name)
                }
                if SceneObject.inputs(for: object.shape).contains(where: { $0.id == "pickable" }), let pick = SceneObject.input("pickable") {
                    SceneInputRow(store: store, layer: layer, key: .init(object: object.id, input: pick.id), input: pick, name: pick.name)
                }
                if object.shape != .material {
                    Menu("Add Scene Patch", systemImage: "point.3.connected.trianglepath.dotted") {
                        if object.shape == .group || SceneObject.inputs(for: object.shape).contains(where: { $0.id == "pickable" }) {
                            Button("Scene Pick") { store.addScenePick(object.id, in: layer.id) }
                            Button("3D Drag") { store.addScenePatch("drag3D", targeting: object.id, in: layer.id) }
                        }
                        Button("Scene Object") { store.addScenePatch("sceneObject", targeting: object.id, in: layer.id) }
                        Button("Project to Screen") { store.addScenePatch("project3D", targeting: object.id, in: layer.id) }
                        if object.shape == .ocean || object.shape == .plane {
                            Button("Surface Sample") { store.addScenePatch("surfaceSample", targeting: object.id, in: layer.id) }
                        }
                    }
                }
                objectRows(object)
                if object.shape == .group {
                    Text("Children use local coordinates. Duplicate copies the whole group. Removing the group returns its children to scene coordinates.")
                        .font(.caption).foregroundStyle(.secondary)
                } else if object.shape == .light {
                    Text("Beam Angle 360° lights all directions. Narrow it to aim a spot. Haze reveals the beam. Up to 12 active lights. Cast Shadows uses Full or Interactive rays.")
                        .font(.caption).foregroundStyle(.secondary)
                } else if object.shape == .plane {
                    Text("Height Map lifts white areas by Relief. Scatter copies the stored surface settings to a new particle object.")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("Scatter on Plane", systemImage: "circle.grid.3x3") {
                        store.scatterSceneObject(on: object.id, in: layer.id)
                    }
                } else if object.shape == .sphere || object.shape == .model {
                    Text("Height Map displaces vertices along their normals. Start with Relief around 0.05. Spheres use seamless projection. Models need UVs and enough vertices.")
                        .font(.caption).foregroundStyle(.secondary)
                } else if object.shape == .particles {
                    Text("Choose Surface for rooted copies or Billboard to face the camera. Use a white mask where copies should grow. Cable Time for sway.")
                        .font(.caption).foregroundStyle(.secondary)
                } else if object.shape == .ocean {
                    Text("Cable Time to move the waves. Scale X and Z set the water’s extent. Wind Direction is in degrees toward +Z, turning toward +X.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if object.shape != .cloud {
                    Text("Normal maps use OpenGL green-up. ARM stores occlusion, roughness and metalness in RGB. Reset a value to let the map control it.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Button("Duplicate Object", systemImage: "plus.square.on.square") {
                    store.duplicateSceneObject(object.id, in: layer.id)
                }
                Button("Remove \(object.name)", systemImage: "trash", role: .destructive) {
                    store.removeSceneObject(object.id, from: layer.id)
                }
            } header: {
                Label(object.name, systemImage: Self.symbol(object.shape))
            } footer: {
                let _ = assetRevision
                if object.shape == .model || (object.shape == .particles && object.modelName != nil),
                   let problem = SceneSections.problem(with: object, in: layer.id, store: store, waits: false) {
                    Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                } else if object.shape == .model {
                    Text("A model keeps the colors of its file until a Color, Metalness or Roughness is set here or cabled.")
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: LayerRenderer.sceneEnvironmentDidLoad)) { _ in
            assetRevision &+= 1
        }
        .onChange(of: scene.objects.map(\.id)) { old, new in
            if let added = new.last, !old.contains(added) { filter = ""; selected = added }
            if new.count <= 3 { filter = "" }
        }
        Section {
            Menu("Add to Scene", systemImage: "plus") {
                ForEach(SceneObject.Shape.builtIn, id: \.self) { shape in
                    Button(shape.displayName) { store.addSceneObject(shape, to: layer.id) }
                }
                Divider()
                Button("Model from File…") { SceneSections.chooseModel(store: store, layer: layer.id, replacing: nil) }
                // A model a cable will bring, such as a Poly Haven Model patch's.
                Button("Model for a Cable") { store.addSceneObject(.model, to: layer.id) }
            }
        }
    }

    static func symbol(_ shape: SceneObject.Shape) -> String {
        switch shape {
        case .group: "square.stack.3d.up"
        case .material: "paintpalette"
        case .light: "lightbulb"
        case .model: "shippingbox"
        case .sphere: "globe"
        case .cylinder: "cylinder"
        case .cone: "cone"
        case .capsule: "capsule"
        case .torus: "circle.circle"
        case .plane: "square.3.layers.3d.bottom.filled"
        case .particles: "sparkles"
        case .cloud: "cloud"
        case .ocean: "water.waves"
        default: "cube"
        }
    }

    /// The kinds of file a scene shows.
    static var modelTypes: [UTType] {
        LayerRenderer.modelExtensions.sorted().compactMap { UTType(filenameExtension: $0) }
    }

    /// Why a model's file shows nothing, or nil. Asked of a renderer of its own, which
    /// reads the file the Viewer's has already read, once per file: the answer is kept on the
    /// store until its assets change, since this is asked every time the Inspector is drawn.
    static func problem(with object: SceneObject, in layer: LayerID, store: DocumentStore, waits: Bool = true) -> String? {
        // A cabled Model is what the prototype brings now, not what is stored.
        var object = object
        if let patch = store.viewNode(for: layer) {
            let ref = PortRef(node: patch.id, port: SceneUse.portID(object: object.id, "model"))
            if store.document.graph.connection(into: ref) != nil {
                // Nothing is running (no Viewer): what the cable will bring is not known yet.
                guard let runtime = store.runtime else { return nil }
                guard let live = runtime.inputValue(ref)?.textValue, !live.isEmpty else {
                    return object.model == nil ? "The cable into Model brings no model yet." : nil
                }
                object.values["model"] = .text(live)
            }
        }
        guard let name = object.modelName else { return "Choose a USDZ, USD or OBJ file, or cable in a Poly Haven Model." }
        // Read first, so the Inspector is drawn again when the assets change.
        let assets = store.assets
        if let poly = PolyHaven.Name(name) {
            // Downloaded when the scene is drawn; until then, say so rather than keep an answer.
            let files = PolyHavenFiles.shared
            guard let url = files.model(poly, assets: assets, fetches: false) else {
                if files.isFetching(poly, as: .model) { return "Downloading \(poly.slug) from Poly Haven…" }
                return files.problem(poly, as: .model) ?? "\(poly.slug) is downloaded from Poly Haven when the scene is drawn."
            }
            let renderer = LayerRenderer()
            renderer.modelURL = { _ in url }
            return renderer.modelProblem(name, waits: waits)
        }
        if let known = store.modelProblems[name] { return known }
        let renderer = LayerRenderer()
        renderer.modelURL = { VideoFiles.assetURL(for: $0, assets: assets) }
        let problem = renderer.modelProblem(name, waits: waits)
        if waits || problem != nil { store.modelProblems[name] = .some(problem) }
        return problem
    }

    /// Why a scene's HDRI shows nothing yet, or nil.
    static func environmentProblem(_ name: String, store: DocumentStore) -> String? {
        let assets = store.assets
        if let poly = PolyHaven.Name(name) {
            let files = PolyHavenFiles.shared
            if files.hdri(poly, assets: assets, fetches: false) == nil {
                if files.isFetching(poly, as: .hdri) { return "Downloading \(poly.slug) from Poly Haven…" }
                return files.problem(poly, as: .hdri) ?? "\(poly.slug) is downloaded from Poly Haven when the scene is drawn; until then the scene stands in the Studio."
            }
        }
        let renderer = LayerRenderer()
        SceneAssetClient(assets: { assets }, fetches: false).attach(to: renderer)
        guard renderer.environmentURL?(name) != nil else {
            return PolyHaven.Name(name) == nil ? "There is no HDRI called “\(name)” in the document: the scene stands in the Studio." : nil
        }
        return renderer.environmentProblem(name)
    }

    /// Whether anything in the scene names a Poly Haven asset.
    static func usesPolyHaven(_ scene: SceneUse) -> Bool {
        let names = [scene.environmentFile] + scene.objects.flatMap { [$0.modelName, $0.textureName] }
        return names.contains { $0.flatMap(PolyHaven.Name.init) != nil }
    }

    /// Copies a model file into the document's assets and shows it: as a new object, or in
    /// place of the file an object had.
    @discardableResult
    static func chooseModel(store: DocumentStore, layer: LayerID, replacing object: String?) -> String? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = modelTypes
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url, let data = AssetImport.read(url) else { return nil }
        var selected = object
        store.transaction("Add Model") {
            let name = store.addAsset(data, named: url.lastPathComponent)
            if let object {
                store.setScene(of: layer, named: "Change Model") { scene in
                    guard let index = scene.objects.firstIndex(where: { $0.id == object }) else { return }
                    scene.objects[index].shape = .model
                    scene.objects[index].model = name
                    // The file chosen now is what it shows, not a model its input named before.
                    scene.objects[index].values["model"] = nil
                }
            } else {
                selected = store.addSceneObject(.model, model: name, to: layer)
            }
        }
        return selected
    }
}

/// One input of a scene or of a thing in it: its value or what a cable brings, and
/// whether the view's patch shows it as a port.
struct SceneInputRow: View {
    let store: DocumentStore
    let layer: Layer
    let key: SceneUse.Key
    let input: SceneInput
    let name: String

    private var patch: PatchNode? { store.viewNode(for: layer.id) }

    private var isDriven: Bool {
        guard let patch else { return false }
        return store.document.graph.connection(into: PortRef(node: patch.id, port: key.port)) != nil
    }

    private var isShown: Bool {
        guard let patch else { return false }
        return store.shownScenePorts(of: layer, on: patch).contains(key.port)
    }

    var body: some View {
        LabeledContent {
            if isDriven, let patch {
                let ref = PortRef(node: patch.id, port: key.port)
                LiveValueText(store: store, style: .driven) { [store] in store.runtime?.inputValue(ref)?.summary }
            } else if ["normalMap", "armMap", "emissionMap", "heightMap", "scatterMask"].contains(input.id) {
                ImageField(store: store, name: layer.scene?.value(for: key)?.textValue ?? "") { asset in
                    store.setSceneInput(key, of: layer.id, to: .text(asset))
                }
            } else {
                ValueEditor(
                    value: layer.scene?.value(for: key) ?? input.defaultValue,
                    type: input.type, options: input.options, name: name
                ) { new, interactive in
                    store.setSceneInput(key, of: layer.id, to: new, interactive: interactive)
                    if interactive { store.endInteractiveSoon("Change \(name)") }
                }
                if input.id == "texture" {
                    Button("Choose Texture…", systemImage: "photo.badge.plus") {
                        let panel = NSOpenPanel()
                        panel.allowedContentTypes = [.image]
                        guard panel.runModal() == .OK, let url = panel.url, let data = AssetImport.read(url) else { return }
                        let asset = store.addAsset(data, named: url.lastPathComponent)
                        store.setSceneInput(key, of: layer.id, to: .text(asset))
                    }
                    .labelStyle(.iconOnly)
                    .help("Choose a color texture from a file")
                }
            }
        } label: {
            Button {
                if isDriven, let patch {
                    store.revealInGraph(patch.id)
                } else {
                    store.setScenePort(key.port, of: layer.id, shown: !isShown)
                }
            } label: {
                PortLabel(title: name, state: isDriven ? .driven : isShown ? .shown : .hidden)
            }
            .buttonStyle(.plain)
            .help(isDriven
                ? "A cable drives \(name). Click to show it in the graph."
                : isShown ? "Click to hide the \(name) port on this view's patch"
                : "Click to show \(name) as a port on this view's patch")
        }
        .contextMenu {
            if !isDriven, let id = key.object, layer.scene?.object(id)?.isSet(input.id) == true {
                Button("Reset \(name)") {
                    store.setScene(of: layer.id, named: "Reset \(name)") { scene in
                        guard let index = scene.objects.firstIndex(where: { $0.id == id }) else { return }
                        scene.objects[index].values[input.id] = nil
                    }
                }
            }
        }
    }
}
