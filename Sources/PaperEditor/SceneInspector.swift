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

    var body: some View {
        Section {
            ForEach(SceneUse.inputs) { input in
                SceneInputRow(store: store, layer: layer, key: SceneUse.Key(input: input.id), input: input, name: input.name)
            }
        } header: {
            InspectorSectionHeader(title: "Scene", symbol: "cube")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text(LayerRenderer.tracesRays
                    ? "Drawn in three dimensions over the view's fill and under the views inside it. With Ray Tracing on, things cast shadows and shiny ones mirror the others."
                    : "Drawn in three dimensions over the view's fill and under the views inside it. This device traces no rays, so there are no shadows or mirrored things.")
                if let file = scene.environmentFile, let problem = SceneSections.environmentProblem(file, store: store) {
                    Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
                if SceneSections.usesPolyHaven(scene) || store.document.graph.nodes.contains(where: { $0.kind.hasPrefix("polyHaven") }) {
                    // Poly Haven's terms ask that people be told where its assets come from.
                    Link("HDRIs, models and textures powered by Poly Haven (CC0)", destination: URL(string: "https://polyhaven.com")!)
                }
            }
        }
        ForEach(scene.objects) { object in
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
                ForEach(SceneObject.inputs(for: object.shape)) { input in
                    SceneInputRow(
                        store: store, layer: layer, key: SceneUse.Key(object: object.id, input: input.id), input: input, name: input.name
                    )
                }
                Button("Remove \(object.name)", systemImage: "trash", role: .destructive) {
                    store.removeSceneObject(object.id, from: layer.id)
                }
            } header: {
                Label(object.name, systemImage: object.shape == .model ? "shippingbox" : object.shape == .particles ? "sparkles" : object.shape == .cloud ? "cloud" : "cube")
            } footer: {
                if object.shape == .model || (object.shape == .particles && object.modelName != nil),
                   let problem = SceneSections.problem(with: object, in: layer.id, store: store) {
                    Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                } else if object.shape == .model {
                    Text("A model keeps the colors of its file until a Color, Metalness or Roughness is set here or cabled.")
                }
            }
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

    /// The kinds of file a scene shows.
    static var modelTypes: [UTType] {
        LayerRenderer.modelExtensions.sorted().compactMap { UTType(filenameExtension: $0) }
    }

    /// Why a model's file shows nothing, or nil. Asked of a renderer of its own, which
    /// reads the file the Viewer's has already read, once per file: the answer is kept on the
    /// store until its assets change, since this is asked every time the Inspector is drawn.
    static func problem(with object: SceneObject, in layer: LayerID, store: DocumentStore) -> String? {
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
            return renderer.modelProblem(name)
        }
        if let known = store.modelProblems[name] { return known }
        let renderer = LayerRenderer()
        renderer.modelURL = { VideoFiles.assetURL(for: $0, assets: assets) }
        let problem = renderer.modelProblem(name)
        store.modelProblems[name] = .some(problem)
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
    static func chooseModel(store: DocumentStore, layer: LayerID, replacing object: String?) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = modelTypes
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url, let data = AssetImport.read(url) else { return }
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
                store.addSceneObject(.model, model: name, to: layer)
            }
        }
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
            } else {
                ValueEditor(
                    value: layer.scene?.value(for: key) ?? input.defaultValue,
                    type: input.type, options: input.options, name: name
                ) { new, interactive in
                    store.setSceneInput(key, of: layer.id, to: new, interactive: interactive)
                    if interactive { store.endInteractiveSoon("Change \(name)") }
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
    }
}
