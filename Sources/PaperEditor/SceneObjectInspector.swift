import PaperEngine
import PaperModel
import SwiftUI

/// Edit the same stored values as the main Inspector. Cables show the frozen
/// value used by the viewport, even if playback has advanced behind the sheet.
struct SceneObjectInspector: View {
    let store: DocumentStore
    let id: LayerID
    let scene: SceneUse
    let object: SceneObject
    let selected: Set<String>
    let locked: Set<String>

    private func driven(_ key: String) -> Bool {
        locked.contains(SceneUse.portID(object: object.id, key))
    }

    private func set(_ key: String, _ value: Value, interactive: Bool = false) {
        guard !driven(key) else { return }
        store.setSceneInput(.init(object: object.id, input: key), of: id, to: value, interactive: interactive)
        if interactive { store.endInteractiveSoon("Edit Object") }
    }

    private func reset(_ keys: [String]) {
        store.resetSceneInputs(keys, of: object.id, in: id)
    }

    var body: some View {
        let inputs = SceneObject.inputs(for: object.shape)
        Form {
            Section {
                LabeledContent("Name") {
                    TextValueField(text: object.name) { store.renameSceneObject(object.id, to: $0, in: id) }
                }
                if object.shape == .model {
                    LabeledContent("File") {
                        Text(object.modelName ?? "None").lineLimit(1).truncationMode(.middle)
                        Button("Choose…") { SceneSections.chooseModel(store: store, layer: id, replacing: object.id) }
                            .disabled(driven("model"))
                    }
                }
                if let pickable = inputs.first(where: { $0.id == "pickable" }) { field(pickable) }
            } header: {
                Label(object.shape.displayName, systemImage: SceneSections.symbol(object.shape))
            }
            transform
            if object.takesMaterial {
                Section("Material") {
                    material
                    ForEach(inputs.filter { ["surfaceFinish", "color", "roughness", "metalness"].contains($0.id) }) { field($0) }
                }
            }
            let rest = inputs.filter {
                !["visible", "pickable"].contains($0.id) && SceneSections.objectGroup($0) != "Transform"
                    && (!object.takesMaterial || !["surfaceFinish", "color", "roughness", "metalness"].contains($0.id))
            }
            if !rest.isEmpty {
                Section {
                    if object.shape == .light {
                        ForEach(rest) { field($0) }
                    } else {
                        ForEach(["Settings", "Surface", "Material", "Finish", "Textures"], id: \.self) { group in
                            let rows = rest.filter { SceneSections.objectGroup($0) == group }
                            if !rows.isEmpty {
                                DisclosureGroup(group == "Material" && object.takesMaterial ? "More Material Options" : group) {
                                    ForEach(rows) { field($0) }
                                }
                            }
                        }
                    }
                } header: {
                    if object.shape == .light { Text("Light") }
                }
            }
        }
        .formStyle(.grouped)
        .controlSize(.small)
    }

    private var transform: some View {
        Section {
            Grid(horizontalSpacing: 5, verticalSpacing: 8) {
                GridRow {
                    Color.clear.frame(width: 1, height: 1)
                    ForEach(0..<3, id: \.self) { axis in
                        Label(["X", "Y", "Z"][axis], systemImage: "circle.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle([Color.red, .green, .blue][axis])
                    }
                }
                axes("Position", ["x", "y", "z"])
                if object.shape != .light {
                    axes("Rotation", ["rotationX", "rotationY", "rotationZ"])
                    if object.shape != .group { axes("Scale", ["scaleX", "scaleY", "scaleZ"]) }
                }
            }.frame(maxWidth: .infinity)
            if object.shape != .light, let scale = SceneObject.input("scale") {
                field(scale, label: object.shape == .group ? "Scale" : "Base Scale")
            }
        } header: {
            HStack {
                Text("Transform")
                Spacer()
                Menu("Reset Transform", systemImage: "arrow.counterclockwise") {
                    Button("Reset Position") { reset(["x", "y", "z"]) }
                    if object.shape != .light {
                        Button("Reset Rotation") { reset(["rotationX", "rotationY", "rotationZ"]) }
                        Button("Reset Scale") { reset(["scale", "scaleX", "scaleY", "scaleZ"]) }
                        if object.shape != .group {
                            Button("Use Base Scale on All Axes") { reset(["scaleX", "scaleY", "scaleZ"]) }
                        }
                    }
                }
                .labelStyle(.iconOnly).menuStyle(.borderlessButton).fixedSize().help("Reset editable axes")
            }
        }
    }

    private func axes(_ title: String, _ keys: [String]) -> some View {
        GridRow {
            Text(title).gridColumnAlignment(.leading)
            ForEach(keys, id: \.self) { key in
                let value = object.number(key)
                let name = SceneObject.input(key)?.name ?? key
                if driven(key) {
                    Label(Value.format(value), systemImage: "lock.fill").lineLimit(1).minimumScaleFactor(0.75)
                        .foregroundStyle(.secondary).frame(width: 56).help("A cable drives \(name)")
                } else {
                    NumberField(label: nil, value: value, width: 56) { set(key, .number($0)) }
                        .accessibilityLabel(name).help(name)
                        .contextMenu { Button("Reset \(name)") { reset([key]) } }
                }
            }
        }
    }

    private func field(_ input: SceneInput, label: String? = nil) -> some View {
        let key = input.id
        let value = object.value(key)
        return LabeledContent(label ?? input.name) {
            if driven(key) {
                Label(value.summary, systemImage: "lock.fill")
                    .foregroundStyle(.secondary).lineLimit(1).help("A cable drives \(input.name)")
            } else {
                if ["metalness", "roughness", "edgeWear", "surfaceGrain", "fingerprints", "scratches", "subsurface"].contains(key) {
                    Slider(value: Binding(get: { value.numberValue }, set: { set(key, .number($0), interactive: true) }), in: 0...1)
                        .frame(width: 88).accessibilityLabel(input.name)
                    NumberField(label: nil, value: value.numberValue, width: 54) { set(key, .number($0)) }
                        .accessibilityLabel(input.name)
                } else if ["normalMap", "armMap", "emissionMap", "heightMap", "scatterMask"].contains(key) {
                    ImageField(store: store, name: value.textValue) { set(key, .text($0)) }
                } else {
                    ValueEditor(value: value, type: input.type, options: input.options, name: input.name) {
                        set(key, $0, interactive: $1)
                    }
                }
            }
        }
        .contextMenu {
            if !driven(key) { Button("Reset \(input.name)") { reset([key]) } }
        }
    }

    private var material: some View {
        let ball = SceneObject(id: "Preview", shape: .sphere, values: object.values.filter { SceneObject.materialKeys.contains($0.key) })
        return HStack {
            ScenePreview(store: store, scene: SceneUse(objects: [ball], values: ["cameraDistance": .number(1.9)]),
                         id: id, size: Size2(width: 56, height: 56), fill: .color(.clear))
                .frame(width: 56, height: 56)
                .clipShape(Circle())
            Menu(object.materialID.flatMap { scene.object($0)?.name } ?? "Local Material") {
                Button("Save as Shared Material") { _ = store.extractMaterial(from: object.id, in: id) }
                    .disabled(object.materialID != nil)
                if object.materialID != nil {
                    Button("Reset Material Overrides") { reset(Array(SceneObject.materialKeys)) }
                }
                ForEach(scene.objects.filter { $0.shape == .material }) { material in
                    Button("Apply " + material.name) {
                        let targets = selected
                        store.setScene(of: id, named: "Apply Material") { scene in
                            for i in scene.objects.indices where targets.contains(scene.objects[i].id) && scene.objects[i].takesMaterial {
                                scene.objects[i].materialID = material.id
                                scene.objects[i].values = scene.objects[i].values.filter { !SceneObject.materialKeys.contains($0.key) }
                            }
                        }
                    }
                }
            }.lineLimit(1)
        }
    }
}
