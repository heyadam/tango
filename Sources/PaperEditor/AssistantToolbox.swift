import AppKit
import Foundation
import PaperEngine
import PaperGallery
import PaperModel
import PaperRender

/// What a tool hands back to the assistant, and what the chat shows about it.
public struct AssistantToolResult {
    /// The answer the model reads.
    public var text: String
    /// Images the model looks at, in order (JPEG for prototype views, PNG for comparisons).
    public var images: [Data]
    var pendingDiagnostic: (@MainActor () async -> AssistantToolResult)?
    var pendingShots: [@MainActor () -> Data?] = []
    var previewOnly = false
    var review: SceneReview.Capture?
    private var heroMetrics: SceneDiagnostics.Metrics?

    mutating func finishReview(sheet: Data?) {
        guard let review else { return }
        self.review = nil
        guard !images.isEmpty else { return }
        if let heroMetrics { review.notes += review.state.assess(heroMetrics, scene: review.scene) }
        if let key = review.key, let sheet {
            images = [sheet]
            review.notes += "\nContact sheet in reading order · hero, alternate angle (+32°), center crop of hero."
            if let yaw = review.yaw { review.notes += " Hero yaw \(Value.format(yaw))°." }
            review.state.cached = (key, sheet, review.notes)
        }
        text += review.notes
    }

    /// Each shot owns a snapshot. Yield between renders without holding a
    /// transaction or the chat’s temporary refs across a suspension.
    mutating func finishShots() async {
        if let pendingDiagnostic {
            self = await pendingDiagnostic()
            return
        }
        for render in pendingShots {
            await Task.yield()
            guard !Task.isCancelled, let jpeg = render() else {
                images.removeAll()
                text += "\nPreview unavailable."
                if !previewOnly { isError = true }
                break
            }
            appendShot(jpeg)
        }
        pendingShots.removeAll()
        let sheet = review?.key != nil && images.count == 2
            ? await SceneReview.compose(hero: images[0], alternate: images[1]) : nil
        finishReview(sheet: sheet)
    }
    mutating func appendShot(_ image: Data) {
        images.append(image)
        if let metrics = SceneDiagnostics.metrics(image) {
            if images.count == 1, review != nil { heroMetrics = metrics }
            let note = "\nShot \(images.count) · " + metrics.summary
            if let review { review.notes += note } else { text += note }
        }
    }
    public var image: Data? { images.first }
    public var isError = false
    /// One line for the chat, such as "Added 3 layers and 5 patches".
    public var summary: String

    public init(text: String, image: Data? = nil, images: [Data] = [], isError: Bool = false, summary: String) {
        self.text = text
        self.images = image.map { [$0] } ?? images
        self.isError = isError
        self.summary = summary
    }

    /// Detects the MIME type from image magic bytes (PNG vs JPEG).
    public static func mediaType(for data: Data) -> String {
        if data.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "image/png" }
        return "image/jpeg"
    }
}

/// The assistant's hands: reading the open document and editing it through the same
/// commands the interface uses. No process or network here, so tests can drive it directly.
public struct AssistantToolbox {
    public let store: DocumentStore
    /// The undo menu's name for one batch of edits.
    public let editName: String
    var preparation: ScenePreparation?
    var sceneReview: SceneReview?
    var sceneImportFolder = Self.sceneInbox

    public init(store: DocumentStore, editName: String = "Agent Edit") {
        self.store = store
        self.editName = editName
    }

    public func call(_ name: String, input: [String: Any]) -> AssistantToolResult {
        // A drag or a color being picked is not an undo step yet. Close it first, so the
        // person's change and this one stay separate and in order.
        if ["edit_document", "undo", "redo", "mark_baseline", "get_changes"].contains(name) { store.finishInteractive() }
        switch name {
        case "inspect_prototype": return inspectPrototype(input)
        case let diagnostic where Self.diagnosticNames.contains(diagnostic):
            do {
                let id = try input["scene"].map { try layerID($0, Batch()) }
                return try sceneDiagnostic(diagnostic, input: input, sceneID: id)
            } catch {
                return AssistantToolResult(text: "\(error)", isError: true, summary: "Could not inspect scene")
            }
        case "get_document":
            if let target = input["scene"] {
                do {
                    let id = try layerID(target, Batch())
                    return try inspectScene(id, input)
                } catch {
                    return AssistantToolResult(text: "\(error)", isError: true, summary: "Could not inspect scene")
                }
            }
            return AssistantToolResult(text: Self.json(describe(fullScenes: input["full_scenes"] as? Bool == true)), summary: "Read the document")
        case "edit_document":
            let result = edit(input["operations"] as? [[String: Any]] ?? [])
            if let preview = input["preview"], !result.isError {
                return attachingPreview(preview, to: result)
            }
            return result
        case "view_prototype":
            return view(input)
        case "interact_prototype":
            return interact(input)
        case "undo", "redo":
            return step(back: name == "undo")
        case "mark_baseline":
            return markBaseline(input)
        case "get_changes":
            return changes(input)
        case "compare_prototype":
            return compare(input)
        default:
            return AssistantToolResult(text: "Unknown tool \(name)", isError: true, summary: "Unknown tool")
        }
    }

    // MARK: Describing

    static let shortIDLength = 8
    static func short(_ id: UUID) -> String { String(id.uuidString.lowercased().prefix(shortIDLength)) }

    static func json(_ object: Any) -> String {
        // Writing something JSON cannot hold (an infinity, say) is not an error that can be
        // caught: it ends the app. So ask first.
        guard JSONSerialization.isValidJSONObject(object) else { return "{}" }
        let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
        return data.flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    static func plain(_ value: Value) -> Any {
        switch value {
        // JSON has no way to write these, and writing them is not an error that can be caught.
        case let .number(n) where !n.isFinite: return NSNull()
        // As a decimal, 0.7 is written "0.7"; as a double it comes out 0.69999999999999996.
        case let .number(n): return n == n.rounded() && abs(n) < 1e15 ? Int(n) : NSDecimalNumber(string: "\(n)")
        case let .bool(b): return b
        case let .pulse(p): return p
        case let .text(t): return t
        case let .color(c): return c.hex
        case let .point(p): return ["x": plain(.number(p.x)), "y": plain(.number(p.y))]
        case let .size(s): return ["width": plain(.number(s.width)), "height": plain(.number(s.height))]
        case let .array(items): return items.map(plain)
        case let .object(fields): return fields.mapValues(plain)
        }
    }

    /// A position or size number as JSON can write it: null when it is not finite.
    static func coordinate(_ n: Double) -> Any { n.isFinite ? n : NSNull() }

    /// The document being edited (or the inside of the component being edited) as compact JSON.
    public func describe(fullScenes: Bool = false) -> [String: Any] {
        let document = store.document
        let registry = store.registry
        var out: [String: Any] = [:]
        if let scope = store.scope, let component = store.fullDocument.component(scope) {
            out["editing"] = "inside component \"\(component.name)\""
        } else {
            out["editing"] = "document"
        }
        // A view is a patch, so in cables it is named by its own id, like any patch.
        let viewOf = Dictionary(
            document.graph.nodes.filter { $0.kind == PatchKind.view }.compactMap { node in node.layerID.map { (node.id, $0) } },
            uniquingKeysWith: { first, _ in first }
        )
        // A published port is known by its name.
        func end(_ ref: PortRef) -> String {
            let published = document.graph.node(ref.node)?.published?.first { $0.id == ref.port }
            return "\(Self.short(viewOf[ref.node] ?? ref.node)).\(published?.name ?? ref.port)"
        }
        // The level of the graph the person is looking at, when it is not the screen's.
        if let open = store.openView { out["open_view"] = Self.short(open) }
        if let sketch = store.fullDocument.sketch { out["sketch_of"] = sketch.source ?? "code" }
        // What the screen is sized for, so an agent knows when the person drags it to any size.
        let size = store.fullDocument.screen.value(.size).sizeValue
        let dimensions = "\(Value.format(size.width)) × \(Value.format(size.height))"
        out["device"] = switch ViewerMode(store.fullDocument) {
        case .resizable: "Resizable, now \(dimensions): the person drags the screen to any size"
        case .device(let template): "\(template.name), \(dimensions)"
        case .custom: "Custom, \(dimensions)"
        }
        out["views"] = describe(document.screen, in: document, fullScenes: fullScenes)
        out["patches"] = document.graph.patches.map { node -> [String: Any] in
            var patch: [String: Any] = [
                "id": Self.short(node.id), "kind": node.kind, "title": store.title(for: node),
            ]
            if let layer = node.layerID { patch["view"] = Self.short(layer) }
            if let home = node.home { patch["inside"] = Self.short(home) }
            if registry.definition(node.kind)?.isGeneric == true { patch["type"] = registry.valueType(for: node).rawValue }
            if !node.inputs.isEmpty { patch["inputs"] = node.inputs.mapValues(Self.plain) }
            if let count = registry.variableInputCount(for: node) { patch["input_count"] = count.count }
            if node.kind == PatchKind.javascript {
                let ports = registry.ports(for: node)
                patch["in"] = ports.inputs.map { "\($0.id) (\($0.name)): \($0.type.rawValue)" }
                patch["out"] = ports.outputs.map { "\($0.id) (\($0.name)): \($0.type.rawValue)" }
            }
            if let script = node.script { patch["script"] = script }
            if let source = node.source { patch["source"] = source }
            // A patch whose extension is missing or switched off is there and does nothing.
            if let missing = store.missingExtension(for: node) { patch["needs_extension"] = missing }
            return patch
        }
        // The ways between screens: each is a Navigate (or Navigate Back) patch.
        let flows = store.flows
        if !flows.isEmpty {
            out["flows"] = flows.map { flow -> [String: Any] in
                var entry: [String: Any] = ["patch": Self.short(flow.id)]
                if let source = flow.source { entry["from"] = Self.short(source) }
                if let target = flow.target {
                    entry["to"] = Self.short(target)
                    entry["style"] = flow.style.rawValue
                } else {
                    entry["back"] = true
                }
                return entry
            }
        }
        out["cables"] = document.graph.connections.map { "\(end($0.from)) -> \(end($0.to))" }
        if !document.graph.comments.isEmpty { out["comments"] = document.graph.comments.map(\.text) }
        let tools = describeTools(end: end)
        if !tools.isEmpty { out["design_tools"] = tools }
        out["selected_views"] = store.selectedLayers.map(Self.short).sorted()
        out["selected_patches"] = document.graph.patches.filter { store.selectedNodes.contains($0.id) }.map { Self.short($0.id) }.sorted()
        return out
    }

    func describe(_ layer: Layer, in document: PaperModel.Document, fullScenes: Bool = true) -> [String: Any] {
        var out: [String: Any] = ["id": Self.short(layer.id), "name": layer.name, "kind": layer.type.rawValue]
        // One of the prototype's screens: it fills the device, and one shows at a time.
        if layer.isPage { out["screen"] = true }
        if let source = layer.source { out["source"] = source }
        // Position and size are four numbers; what makes a view a stack or a scroll view is
        // already in its kind.
        var properties: [String: Any] = [:]
        for (property, value) in layer.properties {
            switch property {
            case .position:
                // A NaN here would make the whole answer unwritable: it would come out as "{}".
                properties["x"] = Self.coordinate(value.pointValue.x)
                properties["y"] = Self.coordinate(value.pointValue.y)
            case .size:
                properties["width"] = Self.coordinate(value.sizeValue.width)
                properties["height"] = Self.coordinate(value.sizeValue.height)
            case .layout where layer.kind != .screen: break
            case .scrolls, .contentOffset: break
            default: properties[property.rawValue] = Self.plain(value)
            }
        }
        if !properties.isEmpty { out["properties"] = properties }
        if let ports = document.graph.viewNode(layer: layer.id)?.shownPorts { out["ports"] = ports }
        if layer.arrangement == .scrollView { out["out"] = PatchRegistry.scrollOutputs.map { "\($0.id): \($0.type.rawValue)" } }
        if let use = layer.component, let definition = store.fullDocument.component(use.id) {
            out["component"] = definition.name
            var inputs: [String: Any] = [:]
            for port in definition.inputs { inputs[port.name] = Self.plain(use.inputs[port.id] ?? port.defaultValue) }
            out["inputs"] = inputs
            if !definition.outputs.isEmpty { out["out"] = definition.outputs.map { "\($0.name): \($0.type.rawValue)" } }
        }
        if let custom = layer.custom {
            // What to ask `add_view` for to make another, and its inputs by the names `connect` takes.
            out["kind"] = custom.kind
            if let view = store.registry.view(custom.kind) {
                out["extension_view"] = view.name
                out["in"] = view.inputs.map { "\($0.id): \($0.type.rawValue)" }
                if !view.inputs.isEmpty {
                    out["inputs"] = Dictionary(uniqueKeysWithValues: view.inputs.map {
                        ($0.id, Self.plain(custom.inputs[$0.id]?.coerced(to: $0.type) ?? $0.defaultValue))
                    })
                }
            }
            if let patch = document.graph.viewNode(layer: layer.id), let missing = store.missingExtension(for: patch) {
                out["needs_extension"] = missing
            }
        }
        if let scene = layer.scene, !fullScenes, scene.objects.count > 32 {
            out["scene"] = sceneOutline(scene, range: 0..<32)
        } else if let scene = layer.scene {
            // The scene's own inputs, and every object with what is set on it. In `connect`
            // an input goes by its name: "Camera Yaw", "<object> Rotation Y".
            out["scene"] = [
                "inputs": Dictionary(uniqueKeysWithValues: SceneUse.inputs.map { ($0.id, Self.plain(scene.value($0.id))) }),
                "objects": scene.objects.map { object -> [String: Any] in
                    var described: [String: Any] = ["name": object.name, "shape": object.shape.rawValue]
                    described["id"] = object.id
                    if let id = object.parentID { described["parent"] = scene.object(id)?.name }
                    if let id = object.materialID { described["material"] = scene.object(id)?.name }
                    for input in SceneObject.inputs(for: object.shape) {
                        if object.materialID != nil, SceneObject.materialKeys.contains(input.id), !object.isSet(input.id) { continue }
                        described[input.id] = Self.plain(object.value(input.id))
                    }
                    if let model = object.modelName { described["model"] = model }
                    if object.shape == .model, let problem = SceneSections.problem(with: object, in: layer.id, store: store) { described["shape_error"] = problem }
                    return described
                },
            ] as [String: Any]
            out["in"] = SceneUse.inputs.map { "\($0.name): \($0.type.rawValue)" }
                + scene.objects.flatMap { object in SceneObject.inputs(for: object.shape).map { "\(object.name) \($0.name): \($0.type.rawValue)" } }
        }
        if let shader = layer.shader {
            out["shader"] = shader.source
            let uniforms = ShaderSource.uniforms(of: shader)
            // The code itself is an input too; with a cable into it, the code that arrives is drawn.
            if let arriving = shader.arriving { out["shader_arriving"] = arriving }
            out["in"] = ["code: text"] + uniforms.map { "\($0.name): \($0.kind.portType.rawValue)" }
            if !uniforms.isEmpty {
                out["inputs"] = Dictionary(uniqueKeysWithValues: uniforms.map {
                    ($0.name, Self.plain(ShaderSource.value(of: $0, stored: shader.inputs)))
                })
            }
            if let problem = ShaderCompiler.error(in: shader.source) { out["shader_error"] = problem }
        }
        if let published = document.graph.viewNode(layer: layer.id)?.published, !published.isEmpty {
            out["published"] = published.map { port -> [String: Any] in
                let inner = document.graph.node(port.inner.node)
                return [
                    "name": port.name, "type": port.type.rawValue, "direction": port.isOutput ? "output" : "input",
                    "of": Self.short(inner?.kind == PatchKind.view ? inner?.layerID ?? port.inner.node : port.inner.node),
                    // A port published again from further in is known by its name there.
                    "port": document.graph.published(port.inner, output: port.isOutput)?.name ?? port.inner.port,
                ]
            }
        }
        if !layer.children.isEmpty { out["children"] = layer.children.map { describe($0, in: document, fullScenes: fullScenes) } }
        return out
    }

    /// Attaches a rendered prototype preview directly onto an `edit_document` result when
    /// the caller passed `preview: true` or `preview: {tap?, view?, seconds?, screen?, frames?}`,
    /// eliminating a separate `view_prototype` round-trip.
    public func attachingPreview(_ preview: Any, to result: AssistantToolResult) -> AssistantToolResult {
        let options: [String: Any]
        if let flag = preview as? Bool {
            guard flag else { return result }
            options = [:]
        } else if let dict = preview as? [String: Any] {
            options = dict
        } else {
            return result
        }
        let looked = view(options)
        guard !looked.isError, !looked.images.isEmpty || !looked.pendingShots.isEmpty else {
            var edited = result
            edited.text += "\nPreview unavailable. " + looked.text
            return edited
        }
        var combined = result
        combined.images += looked.images
        combined.pendingShots = looked.pendingShots
        combined.review = looked.review
        combined.previewOnly = true
        combined.text += "\n\nPreview: " + looked.text
        return combined
    }

    // MARK: Looking

    private func view(_ input: [String: Any]) -> AssistantToolResult {
        if input["shots"] != nil || input["review"] != nil {
            do {
                return try sceneShots(layerID(input["scene"], Batch()), input, start: startScreen(input))
            } catch {
                return AssistantToolResult(text: "\(error)", isError: true, summary: "Could not render scene")
            }
        }
        var tap: Point2?
        if let at = input["tap"] as? [String: Any], let x = Self.number(at["x"]), let y = Self.number(at["y"]) {
            tap = Point2(x: x, y: y)
        }
        let targetView: LayerID?
        if let named = input["view"] {
            do { targetView = try layerID(named, Batch()) } catch {
                return AssistantToolResult(text: "\(error)", isError: true, summary: "Could not look at the prototype")
            }
        } else {
            targetView = nil
        }
        let seconds = Self.number(input["seconds"]) ?? 0
        let wantFrames = input["frames"] as? Bool == true
        // Drawn at another size, to check the layout follows it; the document keeps its own.
        var resized: Size2?
        if let asked = input["size"] {
            guard let at = asked as? [String: Any], let width = Self.number(at["width"]), let height = Self.number(at["height"]),
                  width.isFinite, height.isFinite, (1...3000).contains(width), (1...3000).contains(height) else {
                // Drawn one pixel a point on the main actor: larger would stall the app for a
                // picture the model is shown smaller anyway.
                return AssistantToolResult(text: "`size` needs a width and a height, each from 1 to 3000 points.", isError: true, summary: "Could not look at the prototype")
            }
            resized = Size2(width: width.rounded(), height: height.rounded())
        }
        let start: LayerID?
        do { start = try startScreen(input) } catch {
            return AssistantToolResult(text: "\(error)", isError: true, summary: "Could not look at the prototype")
        }
        // `live: true` captures the exact current frame of the designer's running Viewer
        // (including their scroll position, open sheets, loaded photos, and tuned tools).
        if input["live"] as? Bool == true, tap == nil, targetView == nil, seconds == 0, start == nil, resized == nil,
           let viewer = store.runningViewers.last,
           let cgImage = viewer.normalPicture(scale: 1),
           let image = ViewerSnapshot.jpeg(from: NSBitmapImageRep(cgImage: cgImage)) {
            let size = viewer.host.screenSize
            var text = "Live Viewer frame, \(Value.format(size.width)) × \(Value.format(size.height)) points (current interactive state). One pixel is one point."
            if wantFrames {
                text += "\nFrames: " + Self.json(ViewerSnapshot.frames(in: viewer.host.runtime.resolved))
            }
            return AssistantToolResult(text: text, image: image, summary: "Looked at the live Viewer")
        }
        var document = store.runtimeDocument
        if let resized { document.screen.set(.size, .size(resized)) }
        // The person's Viewer shows the document's size: a look at another size is not replayed there.
        let replays = resized == nil
        let image: Data?
        var resolvedFrames: [[String: Any]]?
        var tappedDescription = ""
        if let targetView {
            let run = ViewerSnapshot.runDynamic(
                of: document, assets: store.assets, registry: store.runtimeRegistry,
                steps: [.tapView(targetView), .concrete(.wait(seconds)), .concrete(.look)],
                startScreen: start
            )
            if !run.missingViews.isEmpty {
                let name = store.document.layer(targetView)?.name ?? "that view"
                return AssistantToolResult(text: "Could not tap \"\(name)\": it is not visible on the current screen.", isError: true, summary: "Could not tap \(name)")
            }
            image = run.bitmaps.first.flatMap { ViewerSnapshot.jpeg(from: $0) }
            resolvedFrames = run.frames
            if replays { store.replayInViewer(run.resolvedSteps, from: start) }
            if let firstTap = run.resolvedSteps.first, case let .tap(pt) = firstTap {
                let name = store.document.layer(targetView)?.name ?? "view"
                tappedDescription = ", tapped \"\(name)\" at \(Value.format(pt.x)), \(Value.format(pt.y))"
            }
        } else if wantFrames {
            var steps: [ViewerSnapshot.DynamicStep] = []
            if let tap { steps.append(.concrete(.tap(tap))) }
            steps += [.concrete(.wait(seconds)), .concrete(.look)]
            let run = ViewerSnapshot.runDynamic(
                of: document, assets: store.assets, registry: store.runtimeRegistry,
                steps: steps, startScreen: start
            )
            image = run.bitmaps.first.flatMap { ViewerSnapshot.jpeg(from: $0) }
            resolvedFrames = run.frames
            if let tap, replays { store.replayInViewer([.tap(tap), .wait(seconds), .look], from: start) }
        } else {
            image = ViewerSnapshot.jpeg(of: document, assets: store.assets, registry: store.runtimeRegistry, tap: tap, seconds: seconds, startScreen: start)
            if let tap, replays { store.replayInViewer([.tap(tap), .wait(seconds), .look], from: start) }
        }
        guard let image else {
            return AssistantToolResult(text: "Could not draw the prototype.", isError: true, summary: "Could not look at the prototype")
        }
        let size = document.screen.value(.size).sizeValue
        var text = "The prototype, \(Value.format(size.width)) × \(Value.format(size.height)) points"
            + (resized == nil ? "" : " (drawn at this size to check its layout; the document keeps its own)")
            + ", started fresh"
            + (start.flatMap { store.document.layer($0)?.name }.map { " on the screen \($0)" } ?? "")
        if !tappedDescription.isEmpty {
            text += tappedDescription
        } else if let tap {
            text += ", tapped at \(Value.format(tap.x)), \(Value.format(tap.y))"
        }
        if seconds > 0 { text += ", \(Value.format(seconds)) s later" }
        text += ". One pixel is one point."
        if let resolvedFrames { text += "\nFrames: " + Self.json(resolvedFrames) }
        return AssistantToolResult(
            text: text, image: image,
            summary: (tap == nil && targetView == nil) ? "Looked at the prototype" : "Tapped the prototype and looked"
        )
    }

    static func point(_ any: Any?) -> Point2? {
        guard let at = any as? [String: Any], let x = number(at["x"]), let y = number(at["y"]) else { return nil }
        return Point2(x: x, y: y)
    }

    /// Several touches in a row on a fresh prototype, with a picture wherever one is asked for.
    /// Supports both explicit `{x, y}` coordinates and semantic `view` targeting resolved against
    /// the live layout at the moment each step executes.
    private func interact(_ input: [String: Any]) -> AssistantToolResult {
        func bad(_ message: String) -> AssistantToolResult {
            AssistantToolResult(text: message, isError: true, summary: "Could not use the prototype")
        }
        guard let list = input["steps"] as? [[String: Any]], !list.isEmpty else { return bad("No steps given.") }
        let parsed: Interaction
        do { parsed = try interactionSteps(list) }
        catch let problem as Problem { return bad(problem.message) }
        catch { return bad("\(error)") }
        let (steps, usesDynamic, description) = parsed
        var told = description
        let wantFrames = input["frames"] as? Bool == true
        let start: LayerID?
        do { start = try startScreen(input) } catch { return bad("\(error)") }
        let document = store.runtimeDocument
        let pictures: [Data]
        var resolvedFrames: [[String: Any]]?
        if usesDynamic || wantFrames {
            let run = ViewerSnapshot.runDynamic(
                of: document, assets: store.assets, registry: store.runtimeRegistry,
                steps: steps, startScreen: start
            )
            if !run.missingViews.isEmpty {
                let names = run.missingViews.map { store.document.layer($0)?.name ?? Self.short($0) }.joined(separator: ", ")
                told.append("could not find visible view(s): \(names)")
            }
            pictures = run.bitmaps.compactMap { ViewerSnapshot.jpeg(from: $0) }
            if wantFrames { resolvedFrames = run.frames }
            store.replayInViewer(run.resolvedSteps, from: start)
        } else {
            let concrete = steps.compactMap { step -> ViewerSnapshot.Step? in
                if case let .concrete(inner) = step { return inner }
                return nil
            }
            pictures = ViewerSnapshot.bitmaps(of: document, assets: store.assets, registry: store.runtimeRegistry, steps: concrete, startScreen: start)
                .compactMap { ViewerSnapshot.jpeg(from: $0) }
            store.replayInViewer(concrete, from: start)
        }
        guard !pictures.isEmpty else { return bad("Could not draw the prototype.") }
        let size = document.screen.value(.size).sizeValue
        let onScreen = start.flatMap { store.document.layer($0)?.name }.map { " on the screen \($0)" } ?? ""
        var text = "The prototype, \(Value.format(size.width)) × \(Value.format(size.height)) points, started fresh\(onScreen): "
            + told.joined(separator: "; ") + ". One pixel is one point. At most 30 s are run. Network requests and AI calls are not sent, so a Network Request or AI patch (Generate Text, Generate Image, Speak, Transcribe) stays loading; they run only in the person's Viewer, with their own API keys. Nor is a WebSocket opened, so it stays connecting."
        if let resolvedFrames { text += "\nFrames: " + Self.json(resolvedFrames) }
        return AssistantToolResult(text: text, images: pictures, summary: "Used the prototype and looked")
    }

    typealias Interaction = (steps: [ViewerSnapshot.DynamicStep], usesDynamic: Bool, told: [String])

    func interactionSteps(_ list: [[String: Any]]) throws -> Interaction {
        var steps: [ViewerSnapshot.DynamicStep] = []
        var usesDynamic = false
        var told: [String] = []
        /// Which fingers the steps so far have left down.
        var down: Set<Int> = []
        let lookup = Batch()
        var lookCount = 0
        for (index, step) in list.enumerated() {
            var finger = 1
            if let named = step["finger"] {
                guard let number = Self.number(named), number == 1 || number == 2 else {
                    throw Problem("Step \(index): finger must be 1 or 2.")
                }
                finger = number.whole
            }
            let which = finger == 1 ? "finger" : "second finger"
            switch step["do"] as? String {
            case "tap":
                if let viewKey = step["view"] {
                    do {
                        let id = try layerID(viewKey, lookup)
                        usesDynamic = true
                        steps.append(.tapView(id))
                        told.append("tapped \"\(store.document.layer(id)?.name ?? "\(viewKey)")\"")
                    } catch { throw Problem("Step \(index): \(error)") }
                } else {
                    guard let at = Self.point(step["at"] ?? step) else { throw Problem("Step \(index): tap needs `at` {x, y} or `view`.") }
                    steps.append(.concrete(.tap(at)))
                    told.append("tapped at \(Value.format(at.x)), \(Value.format(at.y))")
                }
            case "drag":
                let seconds = Self.number(step["seconds"]) ?? 0.3
                if let viewKey = step["view"] ?? step["from_view"] {
                    do {
                        let fromID = try layerID(viewKey, lookup)
                        let toID: LayerID? = try step["to_view"].map { try layerID($0, lookup) }
                        let by = Self.point(step["by"]) ?? .zero
                        guard toID != nil || by != .zero else {
                            throw Problem("Step \(index): drag with `view` needs `by` {x, y} or `to_view`.")
                        }
                        usesDynamic = true
                        steps.append(.dragView(from: fromID, to: toID, by: by, seconds: seconds))
                        let fromName = store.document.layer(fromID)?.name ?? "\(viewKey)"
                        if let toID {
                            told.append("dragged \"\(fromName)\" to \"\(store.document.layer(toID)?.name ?? "view")\"")
                        } else {
                            told.append("dragged \"\(fromName)\" by \(Value.format(by.x)), \(Value.format(by.y))")
                        }
                    } catch { throw Problem("Step \(index): \(error)") }
                } else {
                    guard let from = Self.point(step["from"]), let to = Self.point(step["to"]) else {
                        throw Problem("Step \(index): drag needs from and to (each {x, y}), or `view` with `by` / `to_view`.")
                    }
                    steps.append(.concrete(.drag(from: from, to: to, seconds: seconds)))
                    told.append("dragged from \(Value.format(from.x)), \(Value.format(from.y)) to \(Value.format(to.x)), \(Value.format(to.y))")
                }
            case "down":
                if let viewKey = step["view"] {
                    do {
                        let id = try layerID(viewKey, lookup)
                        usesDynamic = true
                        steps.append(.downView(id, finger: finger))
                        down.insert(finger)
                        told.append("\(which) down on \"\(store.document.layer(id)?.name ?? "\(viewKey)")\"")
                    } catch { throw Problem("Step \(index): \(error)") }
                } else {
                    guard let at = Self.point(step["at"] ?? step) else { throw Problem("Step \(index): down needs at {x, y} or `view`.") }
                    steps.append(.concrete(.down(at, finger: finger)))
                    down.insert(finger)
                    told.append("\(which) down at \(Value.format(at.x)), \(Value.format(at.y))")
                }
            case "move":
                guard let to = Self.point(step["to"]) else { throw Problem("Step \(index): move needs to {x, y}.") }
                guard down.contains(finger) else {
                    throw Problem("Step \(index): move needs a finger that is down. Use {do:\"down\", at} first.")
                }
                let seconds = Self.number(step["seconds"]) ?? 0.3
                steps.append(.concrete(.move(to: to, seconds: seconds, finger: finger)))
                told.append("moved the \(which) to \(Value.format(to.x)), \(Value.format(to.y))")
            case "up":
                steps.append(.concrete(.up(finger: finger)))
                down.remove(finger)
                told.append("\(which) lifted")
            case "wait":
                let seconds = Self.number(step["seconds"]) ?? 1
                steps.append(.concrete(.wait(seconds)))
                told.append("waited \(Value.format(seconds)) s")
            case "type":
                let text = step["text"] as? String ?? ""
                steps.append(.concrete(.type(text)))
                told.append("typed \"\(text)\"")
            case "press":
                switch step["key"] as? String {
                case "return": steps.append(.concrete(.submit))
                case "delete": steps.append(.concrete(.deleteBackward))
                default: throw Problem("Step \(index): press needs key \"return\" or \"delete\".")
                }
                told.append("pressed \(step["key"] as? String ?? "")")
            case "pinch":
                let scale = Self.number(step["scale"]) ?? 1
                let rotation = Self.number(step["rotation"]) ?? 0
                let pan = step["pan"].map { Self.point($0) } ?? Point2.zero
                guard let pan else { throw Problem("Step \(index): pan needs x and y.") }
                let seconds = Self.number(step["seconds"]) ?? 0.4
                if let viewKey = step["view"] {
                    do {
                        let id = try layerID(viewKey, lookup)
                        usesDynamic = true
                        steps.append(.pinchView(id, scale: scale, rotation: rotation, seconds: seconds, pan: pan))
                        down = []
                        told.append("pinched \"\(store.document.layer(id)?.name ?? "\(viewKey)")\" to \(Value.format(scale))×")
                    } catch { throw Problem("Step \(index): \(error)") }
                } else {
                    guard let at = Self.point(step["at"]) else { throw Problem("Step \(index): pinch needs at {x, y} or `view`.") }
                    steps.append(.concrete(.pinch(at: at, scale: scale, rotation: rotation, seconds: seconds, pan: pan)))
                    down = []
                    told.append("two fingers at \(Value.format(at.x)), \(Value.format(at.y)) spread to \(Value.format(scale)) times as far apart, turned \(Value.format(rotation))°"
                        + (pan == .zero ? "" : ", carried \(Value.format(pan.x)), \(Value.format(pan.y))"))
                }
            case "hover":
                if let viewKey = step["view"] {
                    do {
                        let id = try layerID(viewKey, lookup)
                        usesDynamic = true
                        steps.append(.hoverView(id))
                        told.append("hovered \"\(store.document.layer(id)?.name ?? "\(viewKey)")\"")
                    } catch { throw Problem("Step \(index): \(error)") }
                } else {
                    let at = Self.point(step["at"])
                    steps.append(.concrete(.hover(at)))
                    told.append(at.map { "hovered at \(Value.format($0.x)), \(Value.format($0.y))" } ?? "stopped hovering")
                }
            case "look":
                lookCount += 1
                steps.append(.concrete(.look))
                told.append("picture \(lookCount)")
            default:
                throw Problem("Step \(index): `do` must be tap, drag, down, move, up, wait, type, press, pinch, hover or look.")
            }
        }
        if steps.last != .concrete(.look) {
            lookCount += 1
            steps.append(.concrete(.look))
            told.append("picture \(lookCount)")
        }
        return (steps, usesDynamic, told)
    }

    // MARK: Undoing

    private func step(back: Bool) -> AssistantToolResult {
        guard store.transactionHolders == 0 else {
            let verb = back ? "undo" : "redo"
            let text = "Cannot \(verb) while another edit transaction is in progress."
            return AssistantToolResult(text: text, isError: true, summary: text)
        }
        guard let manager = store.undoManager, back ? manager.canUndo : manager.canRedo else {
            let text = back ? "Nothing to undo." : "Nothing to redo."
            return AssistantToolResult(text: text, isError: true, summary: text)
        }
        let name = back ? manager.undoActionName : manager.redoActionName
        if back { manager.undo() } else { manager.redo() }
        let text = (back ? "Undid" : "Redid") + (name.isEmpty ? " the last change" : " \(name)")
        return AssistantToolResult(text: text + ".", summary: text)
    }

    // MARK: Editing

    nonisolated struct Problem: Error, CustomStringConvertible {
        var description: String { message }
        let message: String
        init(_ message: String) { self.message = message }
    }

    /// What a batch has made so far, so later operations can name earlier ones.
    fileprivate final class Batch {
        var layers: [String: LayerID] = [:]
        var nodes: [String: NodeID] = [:]
        var tools: [String: UUID] = [:]
        var created: [String: String] = [:]
        var placed: Set<NodeID> = []
        /// Patches whose level was given with `inside`.
        var homed: Set<NodeID> = []
        var comments: [(text: String, nodes: Set<NodeID>)] = []
        /// Tidies asked for, done at the end, once the batch's patches are in their levels
        /// and laid out: the step that asked, the level given with `inside` (nil when none
        /// was, `.some(nil)` for the screen's), and the patches (nil for the whole level).
        var tidies: [(index: Int, inside: LayerID??, patches: [NodeID]?)] = []
        /// The step being performed.
        var index = 0
        var newLayers: Set<LayerID> = []
        /// The screen this batch last added or put something on through a command that
        /// places it (a screen, a component, a template, a group, a touch patch): where a view
        /// given no parent goes next. The person's selection is never moved to say so.
        var screen: LayerID?
    }

    /// A batch being applied one operation at a time, as the model writes it, so the person
    /// watches the prototype being built. `edit` is the same thing done all at once.
    /// Everything between `beginEdit` and `finishEdit` is one undo step; the caller keeps a
    /// store transaction open across it (`store.beginTransaction`).
    public final class LiveEdit {
        fileprivate let batch = Batch()
        fileprivate var errors: [[String: Any]] = []
        fileprivate let before: Document
        fileprivate let existingNodes: Set<NodeID>
        /// The document (as the store edits it) before the first operation.
        public var startingPoint: Document { before }
        /// The whole document and its files before the first operation, to go back to.
        public let startingSnapshot: DocumentStore.Snapshot
        /// The operations applied so far, in order, as they were given.
        var defersSceneWork = false
        public fileprivate(set) var operations: [[String: Any]] = []

        fileprivate init(before: Document, snapshot: DocumentStore.Snapshot) {
            self.before = before
            startingSnapshot = snapshot
            existingNodes = Set(before.graph.nodes.map(\.id))
        }
    }

    public func beginEdit() -> LiveEdit {
        store.finishInteractive()
        return LiveEdit(before: store.document, snapshot: store.snapshot)
    }

    /// Applies the next operation of a batch.
    public func apply(_ operation: [String: Any], to live: LiveEdit) {
        let index = live.operations.count
        live.operations.append(operation)
        // An operation that fails part way leaves nothing behind, so "failed" means
        // the document is as it was and the same step can simply be tried again.
        // The whole document and its files: a step inside a component can adopt library
        // components, and one from an extension's shelf copies pictures into the assets.
        let before = store.snapshot
        let screen = live.batch.screen
        live.batch.index = index
        do {
            try perform(operation, live.batch)
            // Code cabled into a shader view declares inputs of its own; settleArrivingShaderCode
            // already returns immediately in O(cables) when no shader code port is cabled, so
            // running it after every op catches script/type/component/template/duplicate edits too.
            store.settleArrivingShaderCode()
        } catch let problem as Problem {
            store.restore(before)
            live.batch.screen = screen
            live.errors.append(["index": index, "op": operation["op"] as? String ?? "?", "error": problem.message])
        } catch {
            store.restore(before)
            live.batch.screen = screen
            live.errors.append(["index": index, "error": "\(error)"])
        }
    }

    /// The name a person knows a view or patch by, for a ref or id the model wrote; nil when
    /// it names nothing that is there.
    public func name(for key: String, in live: LiveEdit? = nil) -> String? {
        let layers = store.document.screen.flattened
        let nodes = store.document.graph.nodes
        func layer(_ id: LayerID?) -> String? { id.flatMap { id in layers.first { $0.id == id }?.name } }
        func node(_ id: NodeID?) -> String? {
            id.flatMap { id in nodes.first { $0.id == id }.map { store.title(for: $0) } }
        }
        if let name = layer(live?.batch.layers[key]) ?? node(live?.batch.nodes[key])
            ?? layer(store.agentRefs.layers[key]) ?? node(store.agentRefs.nodes[key]) { return name }
        guard key.count >= Self.shortIDLength else { return nil }
        let prefix = key.lowercased()
        if let match = layers.first(where: { $0.id.uuidString.lowercased().hasPrefix(prefix) }) { return match.name }
        return nodes.first { $0.id.uuidString.lowercased().hasPrefix(prefix) }.map { store.title(for: $0) }
    }

    private func edit(_ operations: [[String: Any]]) -> AssistantToolResult {
        guard !operations.isEmpty else {
            return AssistantToolResult(text: "No operations given.", isError: true, summary: "Nothing to change")
        }
        var result: AssistantToolResult!
        store.transaction(editName) {
            let live = beginEdit()
            for operation in operations { apply(operation, to: live) }
            result = finishEdit(live)
        }
        return result
    }

    /// Lays out what a batch added and says what it did, as the answer to the model.
    public func finishEdit(_ live: LiveEdit) -> AssistantToolResult {
        let batch = live.batch, before = live.before, existingNodes = live.existingNodes
        var errors = live.errors
        let operations = live.operations
        // Refs outlive the batch, so the next one can name what this one made.
        store.agentRefs.layers.merge(batch.layers) { $1 }
        store.agentRefs.nodes.merge(batch.nodes) { $1 }
        store.agentRefs.tools.merge(batch.tools) { $1 }
        guard !operations.isEmpty else {
            return AssistantToolResult(text: "No operations given.", isError: true, summary: "Nothing to change")
        }
        do {
            // A new view's patch already has a place under the patch of the view before
            // it. One that a cable reaches is laid out with the rest, so the cable is short.
            let graph = store.document.graph
            let cabled = Set(graph.connections.flatMap { [$0.from.node, $0.to.node] })
            let added = Set(graph.nodes.filter { $0.kind != PatchKind.view || cabled.contains($0.id) }.map(\.id))
                .subtracting(existingNodes)
            // A new patch is kept in the level of the views it works on, unless it was told where.
            let unhomed = Set(graph.patches.filter { $0.layerID == nil }.map(\.id)).subtracting(existingNodes).subtracting(batch.homed)
            if !unhomed.isEmpty { store.apply("Place Patches") { $0.settleHomes(only: unhomed) } }
            store.arrangeAdded(added.subtracting(batch.placed), keeping: batch.placed)
            for comment in batch.comments {
                store.addComment(at: store.freePatchPosition(), text: comment.text, around: comment.nodes)
            }
        }
        // A tidy goes last: after the new patches have their levels and places, so it takes
        // them in and nothing places them again after it; and after the batch's comments are
        // drawn, so it keeps each comment's patches together, as it does the older ones', and
        // fits every box round its patches again.
        var tidied: [String] = []
        for request in batch.tidies {
            do {
                tidied.append(try tidy(request))
            } catch let problem as Problem {
                errors.append(["index": request.index, "op": "tidy_patches", "error": problem.message])
            } catch {
                errors.append(["index": request.index, "op": "tidy_patches", "error": "\(error)"])
            }
        }

        let after = store.document
        let addedNodes = after.graph.nodes.filter { !existingNodes.contains($0.id) && $0.kind != PatchKind.view }.map(\.id)
        let oldLayers = Set(before.screen.flattened.map(\.id))
        let addedLayers = after.screen.flattened.filter { !oldLayers.contains($0.id) }.map(\.id)
        let newViews = Set(addedLayers).intersection(batch.newLayers).compactMap { store.viewNode(for: $0)?.id }
        // Only what the person can see is selected: Delete must never reach into a level
        // of the graph that is not on screen.
        store.selectedNodes = Set(addedNodes).union(newViews).intersection(store.levelGraph.nodes.map(\.id))
        if !addedNodes.isEmpty { store.requestFitPatches() }

        let cables = after.graph.connections.count - before.graph.connections.count
        var parts: [String] = []
        func count(_ n: Int, _ one: String, _ many: String) { if n > 0 { parts.append("\(n) \(n == 1 ? one : many)") } }
        count(addedLayers.count, "view", "views")
        count(addedNodes.count, "patch", "patches")
        count(max(cables, 0), "cable", "cables")
        var summary = parts.isEmpty
            ? (after == before ? "Changed nothing" : "Edited the document")
            : "Added " + ListFormatter.localizedString(byJoining: parts)
        if !tidied.isEmpty {
            let what = ListFormatter.localizedString(byJoining: tidied)
            summary = parts.isEmpty ? "Tidied " + what : summary + " and tidied " + what
        }
        if !errors.isEmpty { summary += " (\(errors.count) of \(operations.count) steps failed)" }

        var answer: [String: Any] = ["applied": operations.count - errors.count, "created": batch.created]
        if !errors.isEmpty { answer["errors"] = errors }
        if !tidied.isEmpty { answer["tidied"] = tidied }
        let warnings = staticWarnings(after: after, addedLayers: Set(addedLayers), addedNodes: Set(addedNodes))
        if !warnings.isEmpty { answer["warnings"] = warnings }
        return AssistantToolResult(
            text: Self.json(answer), isError: errors.count == operations.count, summary: summary
        )
    }

    /// Does a `tidy_patches` step and says what it tidied. The level and the patches are
    /// looked at again here: the batch may have homed, moved or deleted them since.
    private func tidy(_ request: (index: Int, inside: LayerID??, patches: [NodeID]?)) throws -> String {
        let levels = store.patchLevels
        if case .some(.some(let id)) = request.inside, !levels.contains(id) {
            throw Problem("The view to tidy inside was deleted.")
        }
        func place(_ level: LayerID?) -> String {
            level.flatMap { store.document.layer($0)?.name }.map { "inside \($0)" } ?? "in the screen's level"
        }
        guard let given = request.patches else {
            let level = request.inside ?? nil
            guard store.tidyPatches(inLevel: level) != nil else {
                throw Problem("Nothing \(place(level)) could move: every patch there is in a comment that also holds patches that stay.")
            }
            return "the patches \(place(level))"
        }
        var levelOf: [NodeID: LayerID?] = [:]
        for level in levels {
            for node in store.document.levelGraph(of: level).nodes { levelOf[node.id] = level }
        }
        let present = given.filter { levelOf[$0] != nil }
        guard present.count >= 2 else { throw Problem("Fewer than two of those patches are left to tidy.") }
        let found = Set(present.compactMap { levelOf[$0] })
        guard found.count == 1, let level = found.first else {
            throw Problem("Those patches are in different levels. Tidy each level's patches in a step of its own.")
        }
        if let inside = request.inside, inside != level { throw Problem("Those patches are not \(place(inside)).") }
        guard store.tidyPatches(inLevel: level, only: Set(present)) != nil else {
            throw Problem("None of those patches could move: each is in a comment that also holds patches that are not being tidied. Tidy the comment's patches together.")
        }
        return "\(present.count) patches \(place(level))"
    }

    /// Lightweight, zero-round-trip post-edit checks for common mistakes (unknown Lucide/Material
    /// icons with closest catalog matches, unknown font families, off-screen/zero-sized views,
    /// and newly added patches left unconnected).
    private func staticWarnings(after: Document, addedLayers: Set<LayerID>, addedNodes: Set<NodeID>) -> [String] {
        var warnings: [String] = []
        let screenSize = after.screen.value(.size).sizeValue
        let cabledNodes = Set(after.graph.connections.flatMap { [$0.from.node, $0.to.node] })
        let allLayers = after.screen.flattened

        func suggest(_ query: String, from pool: [String], tags: ((String) -> String)? = nil) -> [String] {
            let needle = query.lowercased().replacingOccurrences(of: "_", with: "-").replacingOccurrences(of: " ", with: "-")
            let words = needle.split(separator: "-").map(String.init).filter { $0.count >= 2 }
            var scored: [(String, Int)] = []
            for candidate in pool {
                let lower = candidate.lowercased()
                let normalized = lower.replacingOccurrences(of: "_", with: "-")
                var score = 0
                if normalized == needle { score += 100 }
                else if normalized.hasPrefix(needle) || needle.hasPrefix(normalized) { score += 50 }
                else if normalized.contains(needle) { score += 35 }
                for word in words {
                    if normalized.contains(word) { score += 15 }
                    else if let extra = tags?(candidate).lowercased(), extra.contains(word) { score += 8 }
                }
                if score > 0 { scored.append((candidate, score)) }
            }
            return scored.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.count < $1.0.count }.prefix(3).map(\.0)
        }

        for layer in allLayers where addedLayers.contains(layer.id) {
            if layer.kind == .symbol, let raw = layer.properties[.symbol]?.textValue, !raw.isEmpty,
               let icon = IconName(raw), !icon.isKnown {
                let matches: [String]
                if icon.set == .lucide {
                    matches = suggest(icon.name, from: LucideIcons.names, tags: { LucideIcons.tags[$0] ?? "" })
                        .map { "lucide:\($0)" }
                } else {
                    matches = suggest(icon.name, from: MaterialSymbols.icons.map(\.name))
                        .map { "\(icon.set.rawValue):\($0)" }
                }
                let hint = matches.isEmpty ? "" : " Closest: \(matches.joined(separator: ", "))."
                warnings.append("View \"\(layer.name)\" uses unknown icon \"\(raw)\".\(hint)")
            }
            if (layer.kind == .text || layer.kind == .textField),
               let family = layer.properties[.fontFamily]?.textValue, !family.isEmpty,
               !FontBook.isSystemDesign(family),
               !FontBook.systemFamilies.contains(where: { $0.caseInsensitiveCompare(family) == .orderedSame }),
               GoogleFonts.family(family) == nil {
                let pool = FontBook.systemFamilies + GoogleFonts.families.prefix(200).map(\.name)
                let matches = suggest(family, from: pool)
                let hint = matches.isEmpty ? "" : " Closest: \(matches.joined(separator: ", "))."
                warnings.append("View \"\(layer.name)\" uses unknown fontFamily \"\(family)\".\(hint)")
            }
            // Off-screen / zero-size check for direct children of a free-layout screen.
            if let parent = after.screen.parent(of: layer.id),
               parent.id == after.screen.id || parent.isPage,
               parent.arrangement == .view, !layer.isPage,
               layer.value(.visible).boolValue {
                let pos = layer.value(.position).pointValue
                let size = layer.value(.size).sizeValue
                let wMode = layer.value(.widthMode).textValue
                let hMode = layer.value(.heightMode).textValue
                if (wMode == "Fixed" && size.width <= 0) || (hMode == "Fixed" && size.height <= 0) {
                    warnings.append("View \"\(layer.name)\" has zero fixed size (\(Value.format(size.width)) × \(Value.format(size.height))).")
                } else if screenSize.width > 0, screenSize.height > 0,
                          // Where it is drawn: its anchor counts from the same point of the screen.
                          case let frame = ResolvedLayer(layer).frame(in: screenSize),
                          frame.minX >= screenSize.width || frame.minY >= screenSize.height || frame.maxX <= 0 || frame.maxY <= 0 {
                    warnings.append("View \"\(layer.name)\" is placed outside the screen (\(Value.format(pos.x)), \(Value.format(pos.y))).")
                }
            }
            if warnings.count >= 8 { break }
        }

        for node in after.graph.patches where addedNodes.contains(node.id)
            && !PatchKind.controls.contains(node.kind)
            && !cabledNodes.contains(node.id)
            && !["broadcast", "receive", "navigateBack"].contains(node.kind) {
            if warnings.count >= 10 { break }
            warnings.append("Patch \"\(store.title(for: node))\" (\(node.kind)) has no cables connected to or from it.")
        }
        return warnings
    }

    // MARK: Finding things

    /// A number an agent wrote. Infinity and "not a number" are refused: a layer cannot be
    /// drawn or saved with them. Sizes beyond `limit` are refused for the same reason.
    static func number(_ any: Any?) -> Double? {
        var read: Double?
        if let number = any as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() { read = number.doubleValue }
        if let text = any as? String { read = Double(text) }
        guard let read, read.isFinite, abs(read) <= limit else { return nil }
        return read
    }

    /// The largest number an agent may put in a document. Far beyond any real design.
    static let limit = 1e6

    /// A whole number an agent wrote, such as a position in a list.
    static func whole(_ any: Any?) -> Int? {
        number(any).map { Int($0.rounded()) }
    }

    private func text(_ operation: [String: Any], _ key: String) throws -> String {
        guard let value = operation[key] as? String, !value.isEmpty else { throw Problem("Missing \"\(key)\".") }
        return value
    }

    /// A name an agent gives something: text with something in it besides spaces.
    private func givenName(_ operation: [String: Any], _ key: String = "name") throws -> String {
        let value = try text(operation, key)
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw Problem("\"\(key)\" cannot be blank.")
        }
        return value
    }

    /// A whole number that may be left out, but is an error when given as something else:
    /// a typo should not quietly do what leaving it out does.
    private func optionalWhole(_ operation: [String: Any], _ key: String) throws -> Int? {
        guard let raw = operation[key], !(raw is NSNull) else { return nil }
        guard let value = Self.whole(raw) else {
            throw Problem("\"\(key)\" must be a whole number between -\(Int(Self.limit)) and \(Int(Self.limit)).")
        }
        return value
    }

    /// A position that may be left out, but is an error when it is not two numbers.
    private func optionalPosition(_ operation: [String: Any], _ key: String = "position") throws -> Point2? {
        guard let raw = operation[key], !(raw is NSNull) else { return nil }
        guard let fields = raw as? [String: Any], let x = Self.number(fields["x"]), let y = Self.number(fields["y"]) else {
            throw Problem("\"\(key)\" must be {\"x\": number, \"y\": number}.")
        }
        return Point2(x: x, y: y)
    }

    /// Where a view goes when an operation names no parent: in the root, or with screens
    /// the screen this batch last added or placed something on, else the screen the person
    /// has selected (or holds what is selected), else the first. Something meant to show
    /// over every screen names "device" as its parent.
    private func defaultParent(_ batch: Batch) -> LayerID {
        let screens = store.screens
        guard let first = screens.first else { return store.document.screen.id }
        if let screen = batch.screen, screens.contains(where: { $0.id == screen }) { return screen }
        return store.selectedLayers.lazy.compactMap { self.store.screen(holding: $0)?.id }.first ?? first.id
    }

    /// Notes the screen a view this batch placed is on, for the views after it given no parent.
    private func focus(on layer: LayerID, _ batch: Batch) {
        if let screen = store.screen(holding: layer)?.id { batch.screen = screen }
    }

    /// The screen a look at the prototype starts on, from `screen` in its input.
    func startScreen(_ input: [String: Any]) throws -> LayerID? {
        guard let named = input["screen"] else { return nil }
        let id = try layerID(named, Batch())
        guard store.isScreen(id) else { throw Problem("\"screen\" must be one of the prototype's screens.") }
        return id
    }

    private func layerID(_ any: Any?, _ batch: Batch) throws -> LayerID {
        guard let key = any as? String, !key.isEmpty else { throw Problem("Missing view.") }
        // The root: with screens, the device, whose views show over every screen.
        if key == "screen" || key == "device" { return store.document.screen.id }
        let all = store.document.screen.flattened
        // A ref can outlive its layer when the same batch deletes it.
        if let id = batch.layers[key] {
            guard all.contains(where: { $0.id == id }) else { throw Problem("The view \"\(key)\" was deleted.") }
            return id
        }
        // A ref from an earlier batch, while what it named is still there.
        if let id = store.agentRefs.layers[key], all.contains(where: { $0.id == id }) { return id }
        // A name first: a layer called "Add" or "A" is not the start of some other layer's id.
        let byName = all.filter { $0.name == key }
        if byName.count == 1 { return byName[0].id }
        if key.count >= Self.shortIDLength {
            let byID = all.filter { $0.id.uuidString.lowercased().hasPrefix(key.lowercased()) }
            if byID.count == 1 { return byID[0].id }
        }
        if byName.count > 1 { throw Problem("More than one view is called \"\(key)\". Use an id from get_document.") }
        throw Problem("No view \"\(key)\". Use an id from get_document, a ref, or \"screen\".")
    }

    func inspectionNode(_ key: String) throws -> PatchNode {
        let id = try nodeID(key, Batch())
        guard let node = store.document.graph.node(id) else { throw Problem("Missing patch.") }
        return node
    }

    private func nodeID(_ any: Any?, _ batch: Batch) throws -> NodeID {
        guard let key = any as? String, !key.isEmpty else { throw Problem("Missing patch.") }
        let all = store.document.graph.nodes
        // A ref can outlive its patch when the same batch deletes it, as with views.
        if let id = batch.nodes[key] {
            guard all.contains(where: { $0.id == id }) else { throw Problem("The patch \"\(key)\" was deleted.") }
            return id
        }
        if let id = store.agentRefs.nodes[key], all.contains(where: { $0.id == id }) { return id }
        // A name first: a patch called "Add" or "A" is not the start of some other patch's id.
        let byTitle = all.filter { store.title(for: $0) == key }
        if byTitle.count == 1 { return byTitle[0].id }
        if key.count >= Self.shortIDLength {
            let byID = all.filter { $0.id.uuidString.lowercased().hasPrefix(key.lowercased()) }
            if byID.count == 1 { return byID[0].id }
        }
        // A view is a patch too, and is named the way views are.
        if let layer = try? layerID(key, batch), let view = store.viewNode(for: layer) { return view.id }
        throw Problem("No patch or view \"\(key)\". Use an id from get_document or a ref.")
    }

    func inspectionPorts(_ node: PatchNode) -> NodePorts {
        NodePorts(inputs: inputs(of: node), outputs: outputs(of: node))
    }

    /// The inputs a cable may go into. For a view: the properties its kind has, x, y, width
    /// and height, and a component instance's own inputs.
    private func inputs(of node: PatchNode) -> [PaperEngine.Port] {
        let all = store.registry.ports(for: node).inputs
        guard node.kind == PatchKind.view, let layer = node.layerID.flatMap({ store.document.layer($0) }) else { return all }
        let held = LayerProperty.properties(for: layer.kind)
        var allowed = Set(layer.inputs.map(\.id))
        if held.contains(.position) { allowed.insert("position") }
        if held.contains(.size) { allowed.insert("size") }
        return all.filter { allowed.contains($0.id) || ViewInput(id: $0.id) == nil }
    }

    /// The outputs a cable can leave a patch from: what it shows, and for a view also its
    /// frame outputs (x, y, width, height), which a cable then shows. They come last, so a
    /// component's own output called Width is found by that name before the frame's.
    private func outputs(of node: PatchNode) -> [PaperEngine.Port] {
        let shown = store.visiblePorts(for: node).outputs
        guard node.kind == PatchKind.view else { return shown }
        return shown.filter { !ViewOutput.ids.contains($0.id) } + PatchRegistry.frameOutputs
    }

    private func node(_ id: NodeID) throws -> PatchNode {
        guard let node = store.document.graph.node(id) else { throw Problem("That patch no longer exists.") }
        return node
    }

    private func port(_ key: String, in ports: [PaperEngine.Port], of node: PatchNode, _ what: String) throws -> PaperEngine.Port {
        let wanted = key.lowercased()
        if let match = ports.first(where: { $0.id.lowercased() == wanted }) ?? ports.first(where: { $0.name.lowercased() == wanted })
            // A scene's input may be written without its spaces: "cameraYaw".
            ?? ports.first(where: { SceneUse.key(port: $0.id) != nil && $0.name.lowercased().filter { !$0.isWhitespace } == wanted.filter { !$0.isWhitespace } })
            // A shader's input goes by the name its source gives it.
            ?? ports.first(where: { ShaderUse.inputName(port: $0.id)?.lowercased() == wanted })
            // As does an input of a view an extension draws.
            ?? ports.first(where: { CustomViewUse.inputName(port: $0.id)?.lowercased() == wanted }) {
            return match
        }
        let known = ports.map { "\($0.id): \($0.type.rawValue)" }.joined(separator: ", ")
        throw Problem("\(store.title(for: node)) has no \(what) \"\(key)\". Its \(what)s: \(known.isEmpty ? "none" : known).")
    }

    /// An input of a view by id or name: one of x, y, width and height, or a property. Any
    /// property the view's stored kind can hold is accepted, so setting `layout` on a view
    /// is allowed; the message lists what the view shows now.
    private func input(_ key: String, for layer: Layer) throws -> ViewInput {
        let properties = LayerProperty.properties(for: layer.kind)
        var allowed = properties.map(ViewInput.init)
        if properties.contains(.position) { allowed += [ViewInput(.x), ViewInput(.y)] }
        if properties.contains(.size) { allowed += [ViewInput(.width), ViewInput(.height)] }
        let wanted = key.lowercased()
        guard let match = allowed.first(where: { $0.id.lowercased() == wanted })
            ?? allowed.first(where: { $0.name.lowercased() == wanted })
        else {
            // A published port is set where it comes from.
            if let port = store.viewNode(for: layer.id)?.published?.first(where: { !$0.isOutput && $0.name.lowercased() == wanted }),
               case let real = store.document.graph.resolved(port.inner, output: false),
               let inner = store.document.graph.node(real.node) {
                throw Problem("\"\(port.name)\" is published from inside \(layer.name) and holds no value: it stands for \"\(real.port)\" of \(store.title(for: inner)). Set it there, or connect a cable to it on \(layer.name).")
            }
            throw Problem("A \(layer.type.rawValue) has no property \"\(key)\". It has: \(layer.inputs.map(\.id).joined(separator: ", ")).")
        }
        return match
    }

    /// Whether every number in a value is one a document can hold: finite and within `limit`.
    static func isUsable(_ value: Value) -> Bool {
        func fine(_ number: Double) -> Bool { number.isFinite && abs(number) <= limit }
        switch value {
        case let .number(n): return fine(n)
        case let .point(p): return fine(p.x) && fine(p.y)
        case let .size(s): return fine(s.width) && fine(s.height)
        case let .array(items): return items.allSatisfy(isUsable)
        case let .object(fields): return fields.values.allSatisfy(isUsable)
        default: return true
        }
    }

    /// Reads a loosely written JSON value as `type`. However it was written, a number that
    /// is not finite or is beyond `limit` is refused.
    static func value(_ any: Any?, as type: PortType, options: [String] = []) throws -> Value {
        let value = try parsed(any, as: type, options: options)
        guard isUsable(value) else {
            throw Problem("That number is too large or not a number. Use values between -\(Value.format(limit)) and \(Value.format(limit)).")
        }
        return value
    }

    private static func parsed(_ any: Any?, as type: PortType, options: [String]) throws -> Value {
        func fail() -> Problem {
            let shown = JSONSerialization.isValidJSONObject(["value": any ?? NSNull()]) ? json(["value": any ?? NSNull()]) : "that value"
            return Problem("Cannot use \(shown) as \(type.rawValue).")
        }
        guard let any, !(any is NSNull) else { throw fail() }
        if type != .json, type != .array, let dictionary = any as? [String: Any] {
            if let x = number(dictionary["x"]), let y = number(dictionary["y"]) {
                guard let value = Value.point(Point2(x: x, y: y)).coerced(to: type) else { throw fail() }
                return value
            }
            if let width = number(dictionary["width"]), let height = number(dictionary["height"]) {
                guard let value = Value.size(Size2(width: width, height: height)).coerced(to: type) else { throw fail() }
                return value
            }
        }
        if type == .point || type == .size, let list = any as? [Any], list.count == 2,
           let a = number(list[0]), let b = number(list[1]) {
            return type == .point ? .point(Point2(x: a, y: b)) : .size(Size2(width: a, height: b))
        }
        if type == .array || type == .json {
            // A lone string or number is fine as a fragment; a collection must be writable.
            let writable = any is String || (any as? NSNumber).map { $0.doubleValue.isFinite } ?? JSONSerialization.isValidJSONObject(any)
            guard writable, let data = try? JSONSerialization.data(withJSONObject: any, options: [.fragmentsAllowed]),
                  let value = Value.parseJSON(data)?.coerced(to: type)
            else { throw fail() }
            return value
        }
        // An object or a list for a text input is taken as its JSON text (Network Request's
        // Headers and Query read either).
        if type == .text, options.isEmpty, any is [String: Any] || any is [Any], JSONSerialization.isValidJSONObject(any),
           let data = try? JSONSerialization.data(withJSONObject: any, options: [.sortedKeys, .withoutEscapingSlashes]) {
            return .text(String(decoding: data, as: UTF8.self))
        }
        if let text = any as? String {
            if !options.isEmpty {
                guard let match = options.first(where: { $0.lowercased() == text.lowercased() }) else {
                    throw Problem("\"\(text)\" is not one of: \(options.joined(separator: ", ")).")
                }
                return .text(match)
            }
            guard let value = PatchEditorView.parse(text, as: type) else { throw fail() }
            return value
        }
        if let flag = any as? NSNumber {
            let raw: Value = CFGetTypeID(flag) == CFBooleanGetTypeID() ? .bool(flag.boolValue) : .number(flag.doubleValue)
            if type == .pulse { return .pulse(raw.boolValue) }
            if let value = raw.coerced(to: type) { return value }
        }
        throw fail()
    }

    /// Splits "patch.port" when the port was not given on its own.
    private func endpoint(_ operation: [String: Any], _ patchKey: String, _ portKey: String) throws -> (String, String) {
        let patch = try text(operation, patchKey)
        if let port = operation[portKey] as? String, !port.isEmpty { return (patch, port) }
        guard let dot = patch.lastIndex(of: ".") else { throw Problem("Missing \"\(portKey)\".") }
        return (String(patch[..<dot]), String(patch[patch.index(after: dot)...]))
    }

    // MARK: Operations

    private func perform(_ operation: [String: Any], _ batch: Batch) throws {
        let name = try text(operation, "op")
        let ref = operation["ref"] as? String
        func made(layer id: LayerID) {
            batch.newLayers.insert(id)
            if let ref {
                batch.layers[ref] = id
                batch.created[ref] = Self.short(id)
            }
        }
        func made(node id: NodeID) {
            if let ref {
                batch.nodes[ref] = id
                batch.created[ref] = Self.short(id)
            }
        }

        switch name {
        case "add_flow":
            let from = try layerID(operation["from"], batch)
            let style: Navigation.Style
            if let named = operation["style"] as? String {
                guard let known = Navigation.Style.named(named) else {
                    throw Problem("Unknown style \"\(named)\". Styles: \(Navigation.Style.allCases.map(\.rawValue).joined(separator: ", ")).")
                }
                style = known
            } else {
                style = .push
            }
            let goesBack = operation["back"] as? Bool == true
            guard goesBack != (operation["to"] != nil) else { throw Problem("Give \"to\" (a screen) or \"back\": true.") }
            let target = goesBack ? nil : try layerID(operation["to"], batch)
            if let target, !store.isScreen(target) {
                throw Problem("\"to\" must be a screen. Add screens with add_view kind screen.")
            }
            if goesBack, store.screen(holding: from) == nil { throw Problem("Only a view on a screen can go back.") }
            let source = (operation["source"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            guard let node = store.makeFlow(from: from, to: target, style: style, source: source) else {
                throw Problem("A flow starts at a view on one screen and shows another screen.")
            }
            made(node: node)

        case "add_view":
            let kindName = try text(operation, "kind")
            // A screen of the prototype: a view that fills the device, beside the others.
            if kindName == "screen" {
                if operation["parent"] != nil { throw Problem("A screen is always directly in the root; leave out \"parent\".") }
                guard let id = store.makeScreen(name: operation["name"] as? String) else {
                    throw Problem("Screens cannot be added inside a component.")
                }
                if operation["properties"] != nil || operation["source"] != nil, var layer = store.document.layer(id) {
                    try set(operation["properties"], on: &layer)
                    if let source = operation["source"] as? String { layer.source = source }
                    let (properties, source) = (layer.properties, layer.source)
                    store.apply("Add Screen") { $0.screen.update(id) { $0.properties = properties; $0.source = source } }
                }
                made(layer: id)
                batch.screen = id
                break
            }
            // A view an extension adds is asked for by its own kind.
            if let view = store.registry.view(kindName) {
                guard view.isAvailable else {
                    throw Problem("\"\(kindName)\" cannot be added: the extension \(view.origin.name) is not installed or is switched off on this Mac.")
                }
                let parent = try operation["parent"].map { try layerID($0, batch) } ?? defaultParent(batch)
                guard store.document.layer(parent)?.kind.canHaveChildren == true else {
                    throw Problem("Only the screen, a view, a stack or a grid can contain views.")
                }
                var layer = view.layer(named: (operation["name"] as? String) ?? store.uniqueLayerName(view.name))
                try set(operation["properties"], on: &layer)
                layer.source = operation["source"] as? String
                store.insertView(layer, into: parent, actionName: "Add \(view.name)")
                made(layer: layer.id)
                if view.shader != nil {
                    try setShaderInputs(operation["inputs"], of: layer.id)
                } else {
                    try setCustomInputs(operation["inputs"], of: layer.id, view)
                }
                break
            }
            guard let type = ViewType(rawValue: kindName), type != .screen, type != .component, type != .custom else {
                let kinds = ViewType.allCases.filter { $0 != .screen && $0 != .component && $0 != .custom }.map(\.rawValue)
                throw Problem("Unknown kind \"\(kindName)\". Kinds: \(kinds.joined(separator: ", ")). Use insert_component for components.")
            }
            let parent = try operation["parent"].map { try layerID($0, batch) } ?? defaultParent(batch)
            guard store.document.layer(parent)?.kind.canHaveChildren == true else {
                throw Problem("Only the screen, a view, a stack or a grid can contain views.")
            }
            var layer = Layer.new(type, name: (operation["name"] as? String) ?? store.uniqueLayerName(type.displayName))
            try set(operation["properties"], on: &layer)
            layer.source = operation["source"] as? String
            if operation["shader"] != nil || (operation["inputs"] != nil && type != .scene), type != .shader {
                throw Problem("Only a shader view has shader code and inputs. Use kind \"shader\".")
            }
            if type != .scene, operation["imports"] != nil || !Self.sceneFields.subtracting(["inputs","remove"]).isDisjoint(with: operation.keys) {
                throw Problem("Only a scene view has objects. Use kind \"scene\".")
            }
            // A scene that is given its objects starts with only those.
            if type == .scene, operation["mesh"] != nil || operation["objects"] != nil || operation["generate"] != nil || operation["geometry"] != nil {
                layer.scene = SceneUse()
            }
            store.insertView(layer, into: parent, actionName: "Add \(type.displayName)")
            if type == .scene {
                try setScene(operation, of: layer.id)
                made(layer: layer.id)
                break
            }
            made(layer: layer.id)
            if let source = operation["shader"] as? String { try setShader(source, of: layer.id) }
            try setShaderInputs(operation["inputs"], of: layer.id)

        case "set_scene":
            let id = try layerID(operation["view"], batch)
            guard store.document.layer(id)?.scene != nil else {
                throw Problem("That view is not a scene view. Make it one first: change_view with kind \"scene\".")
            }
            guard !Self.sceneFields.isDisjoint(with: operation.keys) else {
                throw Problem("Missing scene edit. Give inputs, objects, remove, mesh, generate, geometry, materials, lighting, weather, frame or animate.")
            }
            try setScene(operation, of: id)

        case "set_shader":
            let id = try layerID(operation["view"], batch)
            guard store.document.layer(id)?.shader != nil else {
                throw Problem("That view is not a shader view. Make it one first: change_view with kind \"shader\".")
            }
            guard operation["shader"] != nil || operation["inputs"] != nil else { throw Problem("Missing \"shader\" or \"inputs\".") }
            if operation["shader"] != nil { try setShader(try text(operation, "shader"), of: id) }
            try setShaderInputs(operation["inputs"], of: id)

        case "set_properties":
            let id = try layerID(operation["view"], batch)
            guard var layer = store.document.layer(id) else { throw Problem("That view no longer exists.") }
            try set(operation["properties"], on: &layer)
            let properties = layer.properties
            store.apply("Change Properties") { $0.screen.update(id) { $0.properties = properties } }
            if let name = operation["name"] as? String { store.renameLayer(id, to: name) }

        case "rename_view":
            store.renameLayer(try layerID(operation["view"], batch), to: try givenName(operation))

        case "delete_view":
            let id = try layerID(operation["view"], batch)
            guard id != store.document.screen.id else { throw Problem("The screen cannot be deleted.") }
            store.deleteViews([id])

        case "move_view":
            let id = try layerID(operation["view"], batch)
            let current = store.document.screen.parent(of: id)?.id
            let parent = try operation["parent"].map { try layerID($0, batch) } ?? current ?? store.document.screen.id
            guard let moving = store.document.layer(id), id != store.document.screen.id else {
                throw Problem("That view cannot be moved.")
            }
            guard !moving.contains(parent), store.document.layer(parent)?.kind.canHaveChildren == true else {
                throw Problem("A view can only move into the screen, or into a view, stack or grid that is not inside it.")
            }
            let index = try optionalWhole(operation, "index")
            store.moveView(id, toParent: parent, at: index)

        case "group_views":
            let ids = try (operation["views"] as? [Any] ?? []).map { try layerID($0, batch) }
            guard !ids.isEmpty else { throw Problem("Missing \"views\".") }
            let parents = Set(ids.map { store.document.screen.parent(of: $0)?.id })
            guard parents.count == 1, parents.first != .some(nil) else {
                throw Problem("Those views cannot be grouped: they must all be directly inside the same view.")
            }
            guard let group = store.groupViews(Set(ids), name: operation["name"] as? String),
                  store.document.layer(group)?.kind == .view else {
                throw Problem("Those views could not be grouped. They must share a parent.")
            }
            focus(on: group, batch)
            if operation["properties"] != nil, var layer = store.document.layer(group) {
                try set(operation["properties"], on: &layer)
                let properties = layer.properties
                store.apply("Change Properties") { $0.screen.update(group) { $0.properties = properties } }
            }
            made(layer: group)

        case "insert_component":
            let wanted = try text(operation, "component")
            var seen = Set<UUID>()
            let known = (store.fullDocument.components + store.libraryComponents).filter { seen.insert($0.id).inserted }
            func qualified(_ definition: ComponentDefinition) -> String {
                (definition.library ?? "This Document") + "/" + definition.name
            }
            let matches = known.filter {
                $0.name.caseInsensitiveCompare(wanted) == .orderedSame || qualified($0).caseInsensitiveCompare(wanted) == .orderedSame
            }
            guard let definition = matches.first else {
                throw Problem("No component \"\(wanted)\". Components: " + known.map(qualified).sorted().joined(separator: ", "))
            }
            guard matches.count == 1 else {
                throw Problem("Choose a component by library: " + matches.map(qualified).joined(separator: ", "))
            }
            // Into the screen it belongs on, or the parent that was named.
            let target = try operation["parent"].map { try layerID($0, batch) } ?? defaultParent(batch)
            guard store.document.layer(target)?.kind.canHaveChildren == true else {
                throw Problem("Only the screen, a view, a stack or a grid can contain views.")
            }
            if let update = store.requiredUpdate(for: definition) {
                throw Problem("Review and apply the \(update.name) update in Tango before inserting \(definition.name).")
            }
            guard store.canInsert(definition) else { throw Problem("That component cannot go inside itself.") }
            // Named, noted and given its properties as it goes in: one change, not several.
            let name = (operation["name"] as? String).flatMap { name -> String? in
                let trimmed = name.trimmingCharacters(in: .whitespaces)
                return trimmed.isEmpty ? nil : trimmed
            }
            let source = operation["source"] as? String
            guard let id = try store.insertComponent(definition, into: target, configure: { layer in
                if let name { layer.name = name }
                if let source { layer.source = source }
                try set(operation["properties"], on: &layer)
            }) else { throw Problem("That component could not be added there.") }
            try setComponentInputs(operation["inputs"], of: id)
            made(layer: id)
            focus(on: id, batch)

        case "insert_template":
            let wanted = try text(operation, "template")
            let templates = store.libraryTemplates
            let matches = templates.filter { $0.name.caseInsensitiveCompare(wanted) == .orderedSame || $0.id.caseInsensitiveCompare(wanted) == .orderedSame }
            guard matches.count == 1, let template = matches.first else {
                throw Problem("Choose a template by library: " + templates.map(\.id).joined(separator: ", "))
            }
            let target = try operation["parent"].map { try layerID($0, batch) } ?? defaultParent(batch)
            guard store.document.layer(target)?.kind.canHaveChildren == true else {
                throw Problem("Only the screen, a view, a stack or a grid can contain views.")
            }
            if let update = store.requiredUpdate(for: template) {
                throw Problem("Review and apply the \(update.name) update in Tango before inserting \(template.name).")
            }
            guard let id = store.insertTemplate(template, into: target, name: operation["name"] as? String) else {
                throw Problem("That template could not be added here.")
            }
            focus(on: id, batch)
            if operation["properties"] != nil, var layer = store.document.layer(id) {
                try set(operation["properties"], on: &layer)
                let properties = layer.properties
                store.apply("Change Properties") { $0.screen.update(id) { $0.properties = properties } }
            }
            made(layer: id)

        case "set_component_inputs":
            try setComponentInputs(operation["inputs"], of: try layerID(operation["view"], batch))

        case "add_patch":
            let kind = try text(operation, "kind")
            let id: NodeID
            if kind == PatchKind.view || kind == PatchKind.layerProperty || kind == PatchKind.component {
                throw Problem("A view is already a patch. Add one with add_view, and connect to it with {to: <view>, input: <property>}.")
            } else if kind == "scroll" {
                throw Problem("Scrolling belongs to a scroll view: add_view with kind scrollView, and use its offset output.")
            } else if DocumentStore.touchPatchKinds.contains(kind) {
                guard operation["view"] != nil else { throw Problem("A \(kind) patch needs a \"view\" to attach to.") }
                let layer = try layerID(operation["view"], batch)
                if let needed = DocumentStore.viewKind(for: kind), store.document.layer(layer)?.kind != needed {
                    throw Problem("A \(kind) patch attaches to a view of kind \(needed.rawValue).")
                }
                if kind == PatchKind.navigate, store.document.layer(layer)?.isPage != true {
                    throw Problem("A navigate patch attaches to the screen it shows. Add screens with add_view kind screen, or use add_flow.")
                }
                id = store.attachPatch(kind, to: layer)
                focus(on: layer, batch)
            } else {
                guard let definition = store.registry.definition(kind) else {
                    throw Problem("Unknown patch kind \"\(kind)\". Use a kind from the patch list.")
                }
                guard definition.isAvailable else {
                    let name = definition.origin?.name ?? "its extension"
                    throw Problem("\"\(kind)\" cannot be added: the extension \(name) is not installed or is switched off on this Mac.")
                }
                id = store.addPatch(kind, home: store.openView)
            }
            made(node: id)
            // Validate & coalesce patch metadata (home, position, name, type, input_count,
            // script, source) into as few store.apply calls as possible so live streaming does
            // not normalize the document 6 times per patch.
            var resolvedHome: (set: Bool, value: LayerID?) = (false, nil)
            if let inside = operation["inside"] {
                let home = try layerID(inside, batch)
                guard store.document.layer(home)?.kind.canHaveChildren == true, try node(id).layerID == nil else {
                    throw Problem("A patch can be kept inside the screen, a view, a stack or a grid; one attached to a view goes where its view is.")
                }
                let screen = store.document.screen.id
                resolvedHome = (true, home == screen ? nil : home)
                batch.homed.insert(id)
            }
            let resolvedPosition = try optionalPosition(operation).map(PatchGrid.snap)
            if resolvedPosition != nil { batch.placed.insert(id) }
            let resolvedName = operation["name"] as? String
            let resolvedSource = operation["source"] as? String
            if resolvedHome.set || resolvedPosition != nil || resolvedName != nil || resolvedSource != nil {
                store.apply("Configure Patch") { document in
                    document.graph.update(id) { patch in
                        if resolvedHome.set { patch.home = resolvedHome.value }
                        if let resolvedPosition { patch.position = resolvedPosition }
                        if let resolvedName {
                            let trimmed = resolvedName.trimmingCharacters(in: .whitespacesAndNewlines)
                            patch.name = trimmed.isEmpty ? nil : trimmed
                        }
                        if let resolvedSource { patch.source = resolvedSource }
                    }
                }
            }
            if let type = operation["type"] as? String { try setType(type, of: id) }
            if let count = try optionalWhole(operation, "input_count"), let current = store.registry.variableInputCount(for: try node(id)) {
                store.changeInputCount(of: id, by: count - current.count)
            }
            if let script = operation["script"] as? String {
                guard kind == PatchKind.javascript else { throw Problem("Only a javascript patch has a script.") }
                try setScript(script, of: id)
            }
            try setInputs(operation["inputs"], of: id)

        case "set_source":
            let source = (operation["source"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            if operation["view"] != nil {
                let id = try layerID(operation["view"], batch)
                store.apply("Note Source") { $0.screen.update(id) { $0.source = source } }
            } else {
                let id = try nodeID(operation["patch"], batch)
                store.apply("Note Source") { $0.graph.update(id) { $0.source = source } }
            }

        case "set_inputs":
            let id = try nodeID(operation["patch"], batch)
            if let type = operation["type"] as? String { try setType(type, of: id) }
            let patch = try node(id)
            if patch.kind == PatchKind.view {
                // A view an extension draws has inputs of its own besides its properties.
                if let layer = patch.layerID, let view = store.document.layer(layer).flatMap({ store.customView(of: $0) }) {
                    try setCustomInputs(operation["inputs"], of: layer, view)
                    break
                }
                // A view that publishes inputs from inside it (a template's root) takes those by name.
                let published = (patch.published ?? []).filter { !$0.isOutput }
                guard !published.isEmpty, let inputs = operation["inputs"] as? [String: Any] else {
                    throw Problem("A view's inputs are its properties. To set one, use set_properties on the view.")
                }
                for (key, raw) in inputs.sorted(by: { $0.key < $1.key }) {
                    guard let port = published.first(where: { $0.name.lowercased() == key.lowercased() || $0.id == key }) else {
                        throw Problem("\(store.title(for: patch)) publishes no input \"\(key)\". It publishes: \(published.map(\.name).joined(separator: ", ")). Its own properties are set with set_properties.")
                    }
                    store.setLiteral(try Self.value(raw, as: port.type, options: port.options), node: id, port: port.id)
                }
                break
            }
            try setInputs(operation["inputs"], of: id)

        case "set_type":
            try setType(try text(operation, "type"), of: try nodeID(operation["patch"], batch))

        case "set_script":
            let id = try nodeID(operation["patch"], batch)
            guard try node(id).kind == PatchKind.javascript else { throw Problem("Only a javascript patch has a script.") }
            try setScript(try text(operation, "script"), of: id)

        case "rename_patch":
            store.renamePatch(try nodeID(operation["patch"], batch), to: try givenName(operation))

        case "delete_patch":
            store.deletePatches([try nodeID(operation["patch"], batch)])

        case "connect":
            let (fromKey, outputKey) = try endpoint(operation, "from", "output")
            let fromID = try nodeID(fromKey, batch)
            let source = try node(fromID)
            let output = try port(outputKey, in: outputs(of: source), of: source, "output")
            let from = PortRef(node: fromID, port: output.id)
            let (toKey, inputKey) = try endpoint(operation, "to", "input")
            let toID = try nodeID(toKey, batch)
            let destination = try node(toID)
            let input = try port(inputKey, in: inputs(of: destination), of: destination, "input")
            guard fromID != toID else {
                throw Problem("\(store.title(for: destination)) cannot be cabled into its own input. To use what it gave last frame, go through another patch.")
            }
            guard store.connect(from: from, to: PortRef(node: toID, port: input.id)) else {
                if !Value.canConnect(from: output.type, to: input.type) {
                    throw Problem("A \(output.type.rawValue) output cannot go into the \(input.type.rawValue) input \"\(input.id)\" of \(store.title(for: destination)). Set the patch's type first, or convert the value.")
                }
                throw Problem("\(store.title(for: source)) could not be cabled to the input \"\(input.id)\" of \(store.title(for: destination)). Call get_document and use the ports it lists.")
            }

        case "disconnect":
            let (toKey, inputKey) = try endpoint(operation, "to", "input")
            let toID = try nodeID(toKey, batch)
            let destination = try node(toID)
            let input = try port(inputKey, in: inputs(of: destination), of: destination, "input")
            store.disconnect(input: PortRef(node: toID, port: input.id))

        case "publish_port":
            let key = operation["view"] ?? operation["patch"]
            let id = try nodeID(key, batch)
            let inner = try node(id)
            let isOutput = operation["output"] != nil
            let found: PaperEngine.Port
            if isOutput {
                found = try port(try text(operation, "output"), in: outputs(of: inner), of: inner, "output")
            } else {
                found = try port(try text(operation, "input"), in: inputs(of: inner), of: inner, "input")
            }
            let inside = PortRef(node: id, port: found.id)
            guard let target = store.publishTarget(for: inside) else {
                throw Problem("\(store.title(for: inner)) is directly in the screen, so there is no view to publish its ports on. Cable to it directly.")
            }
            if let existing = store.publication(of: inside, output: isOutput) {
                throw Problem("That port is already published on \(store.title(for: target)) as \"\(existing.port.name)\".")
            }
            if let wanted = operation["name"] as? String, store.uniquePortName(wanted, on: target) != wanted {
                throw Problem("\(store.title(for: target)) already has a port called \"\(wanted)\". Give this one another name.")
            }
            guard store.publish(inside, output: isOutput, name: operation["name"] as? String) != nil else {
                throw Problem("That port cannot be published.")
            }

        case "unpublish_port", "rename_port":
            let layer = try layerID(operation["view"], batch)
            guard let patch = store.viewNode(for: layer) else { throw Problem("That view no longer exists.") }
            let wanted = try text(operation, "port").lowercased()
            guard let published = patch.published?.first(where: { $0.name.lowercased() == wanted || $0.id.lowercased() == wanted }) else {
                let known = (patch.published ?? []).map(\.name).joined(separator: ", ")
                throw Problem("\(store.title(for: patch)) has no published port \"\(wanted)\". It has: \(known.isEmpty ? "none" : known).")
            }
            if name == "rename_port" {
                let wanted = try givenName(operation)
                guard store.uniquePortName(wanted, on: patch, except: published.id) == wanted else {
                    throw Problem("\(store.title(for: patch)) already has a port called \"\(wanted)\". Give this one another name.")
                }
                store.renamePublished(published.id, on: patch.id, to: wanted)
            } else {
                store.unpublish(published.id, on: patch.id)
            }

        case "open_view":
            let id = try layerID(operation["view"], batch)
            guard store.document.layer(id)?.kind.canHaveChildren == true else {
                throw Problem("Only the screen, a view, a stack or a grid has an inside to show.")
            }
            store.open(id)

        case "change_view":
            let id = try layerID(operation["view"], batch)
            let kindName = try text(operation, "kind")
            guard let type = ViewType(rawValue: kindName), DocumentStore.convertibleTypes.contains(type) else {
                throw Problem("A view can change to: \(DocumentStore.convertibleTypes.map(\.rawValue).joined(separator: ", ")).")
            }
            guard store.document.layer(id)?.kind == .view, id != store.document.screen.id else {
                throw Problem("Only a view, stack, grid or scrollView can change kind.")
            }
            store.convert(id, to: type)

        case "set_ports":
            let id = try layerID(operation["view"], batch)
            guard let layer = store.document.layer(id) else { throw Problem("That view no longer exists.") }
            for (key, shown) in [("show", true), ("hide", false)] {
                for name in operation[key] as? [String] ?? [] {
                    // A frame output goes by its id (frameX, frameWidth…); a bare x is the input.
                    if let output = ViewOutput(rawValue: name) ?? ViewOutput.allCases.first(where: { $0.id.lowercased() == name.lowercased() }) {
                        store.setOutputPort(output, of: id, shown: shown)
                    } else {
                        store.setPort(try self.input(name, for: layer), of: id, shown: shown)
                    }
                }
            }

        case "add_design_tool":
            let tool = store.addTool(named: (operation["name"] as? String) ?? "Tool")
            if let ref {
                batch.tools[ref] = tool
                batch.created[ref] = Self.short(tool)
            }
            for spec in try controlSpecs(operation["controls"]) { try addControl(spec, to: tool, batch) }
            store.showsTools = true
            store.showsViewer = true

        case "update_design_tool":
            let tool = try toolID(operation["tool"], batch)
            if let name = operation["name"] as? String { store.renameTool(tool, to: name) }
            let keep = operation["keep_values"] as? Bool ?? true
            for key in operation["remove"] as? [Any] ?? [] {
                let id = try nodeID(key, batch)
                guard store.tools.first(where: { $0.id == tool })?.controls.contains(id) == true else {
                    throw Problem("\(store.title(for: try node(id))) is not a control of that tool.")
                }
                store.removeControl(id, keepValue: keep)
            }
            for spec in try controlSpecs(operation["add"]) { try addControl(spec, to: tool, batch) }
            if let order = operation["order"] as? [Any] {
                let ids = try order.map { try nodeID($0, batch) }
                for id in ids where !PatchKind.controls.contains(try node(id).kind) {
                    throw Problem("\(store.title(for: try node(id))) is not a control. \"order\" lists a tool's controls.")
                }
                store.setToolOrder(tool, ids)
            }
            store.showsTools = true

        case "remove_design_tool":
            store.removeTool(try toolID(operation["tool"], batch), keepValues: operation["keep_values"] as? Bool ?? true)

        case "add_comment":
            let nodes = try (operation["patches"] as? [Any] ?? []).map { try nodeID($0, batch) }
            batch.comments.append((try text(operation, "text"), Set(nodes)))

        case "tidy_patches":
            // Checked now so a bad name fails at its own step; done in finishEdit, when the
            // batch's new patches have their levels and places.
            var inside: LayerID??
            if let given = operation["inside"] {
                let id = try layerID(given, batch)
                guard store.document.layer(id)?.kind.canHaveChildren == true else {
                    throw Problem("Only the screen, a view, a stack or a grid has a level of patches to tidy.")
                }
                inside = .some(id == store.document.screen.id ? nil : id)
            }
            var patches: [NodeID]?
            if let given = operation["patches"] {
                guard let list = given as? [Any] else { throw Problem("\"patches\" is a list of patches.") }
                var ids: [NodeID] = []
                for item in list { let id = try nodeID(item, batch); if !ids.contains(id) { ids.append(id) } }
                guard ids.count >= 2 else { throw Problem("Give two or more patches to tidy, or leave out \"patches\" to tidy the whole level.") }
                patches = ids
            }
            batch.tidies.append((batch.index, inside, patches))

        case "duplicate_view":
            let id = try layerID(operation["view"], batch)
            guard id != store.document.screen.id else { throw Problem("The root screen cannot be duplicated.") }
            let targetParent = try operation["parent"].map { try layerID($0, batch) }
            if let targetParent, store.document.layer(targetParent)?.kind.canHaveChildren != true {
                throw Problem("Only the screen, a view, a stack or a grid can contain views.")
            }
            guard let created = store.duplicateView(id, into: targetParent, named: operation["name"] as? String) else {
                throw Problem("That view could not be duplicated.")
            }
            if operation["properties"] != nil, var layer = store.document.layer(created) {
                try set(operation["properties"], on: &layer)
                let properties = layer.properties
                store.apply("Change Properties") { $0.screen.update(created) { $0.properties = properties } }
            }
            focus(on: created, batch)
            made(layer: created)

        case "create_component":
            let ids = try (operation["views"] as? [Any] ?? []).map { try layerID($0, batch) }
            guard !ids.isEmpty else { throw Problem("Missing \"views\".") }
            let previousSelection = store.selectedNodes
            store.selectedLayers = Set(ids)
            let created = store.createComponentFromSelection(named: operation["name"] as? String)
            let instanceID = store.selectedLayers.first
            store.selectedNodes = previousSelection
            guard let componentID = created, let definition = store.fullDocument.component(componentID) else {
                throw Problem("Those views could not be made into a component. They must share a parent and cannot include a screen.")
            }
            if let instanceID {
                focus(on: instanceID, batch)
                made(layer: instanceID)
            }
            if let ref { batch.created["\(ref)_component"] = definition.name }

        case "enter_component":
            let wanted = try text(operation, "component")
            let match: ComponentDefinition?
            if let found = store.fullDocument.components.first(where: { $0.name.lowercased() == wanted.lowercased() })
                ?? (wanted.count >= Self.shortIDLength ? store.fullDocument.components.first(where: { $0.id.uuidString.lowercased().hasPrefix(wanted.lowercased()) }) : nil) {
                match = found
            } else if let layer = try? layerID(wanted, batch), let use = store.document.layer(layer)?.component {
                match = store.fullDocument.component(use.id)
            } else {
                match = nil
            }
            guard let definition = match else {
                let names = store.fullDocument.components.map(\.name).joined(separator: ", ")
                throw Problem("No component \"\(wanted)\" in this document. Components: \(names.isEmpty ? "none" : names).")
            }
            // At the component's top, as the agent was told: not where the person last left it.
            store.enterComponent(definition.id, restoring: false)

        case "exit_component":
            guard store.scope != nil else { throw Problem("Not currently editing inside a component.") }
            store.exitComponent(restoring: false)

        case "set_device":
            guard store.scope == nil else { throw Problem("Cannot change device size while editing inside a component.") }
            if let named = operation["device"] as? String, !named.isEmpty {
                let wanted = named.lowercased()
                if wanted == "resizable" || wanted == "resizeable" {
                    store.setResizable()
                } else if let template = DeviceTemplate.named(wanted) {
                    store.setDevice(template)
                } else {
                    let known = DeviceTemplate.all.map(\.name).joined(separator: ", ")
                    throw Problem("Unknown device \"\(named)\". Devices: \(known), Resizable, or pass width and height.")
                }
            } else if let w = Self.number(operation["width"]), let h = Self.number(operation["height"]), w > 0, h > 0 {
                store.apply("Resize Screen") {
                    $0.screen.set(.size, .size(Size2(width: w, height: h)))
                    $0.resizable = false
                }
            } else {
                throw Problem("Give \"device\" (such as \"iPhone 18 Pro\" or \"MacBook Pro\") or \"width\" and \"height\".")
            }

        case "set_preview_screen":
            if let named = operation["screen"] as? String, named.isEmpty || named.lowercased() == "first" {
                store.previewScreen = nil
            } else {
                let id = try layerID(operation["screen"], batch)
                guard store.isScreen(id) else { throw Problem("\"screen\" must be one of the prototype's screens.") }
                store.previewScreen = id
            }
            store.restartPrototype()

        case "restart_prototype":
            store.restartPrototype()

        default:
            throw Problem("Unknown operation \"\(name)\".")
        }
    }

    // MARK: Design tools

    private func controlSpecs(_ any: Any?) throws -> [[String: Any]] {
        guard let any else { return [] }
        guard let list = any as? [[String: Any]] else { throw Problem("\"controls\" is a list of controls: [{kind, label, drives: [{to, input}]}].") }
        return list
    }

    /// A tool by ref, name or id.
    private func toolID(_ any: Any?, _ batch: Batch) throws -> UUID {
        guard let key = any as? String, !key.isEmpty else { throw Problem("Missing tool.") }
        let tools = store.tools
        let names = tools.map(\.name).joined(separator: ", ")
        if let id = batch.tools[key] ?? store.agentRefs.tools[key], tools.contains(where: { $0.id == id }) { return id }
        let byName = tools.filter { $0.name.lowercased() == key.lowercased() }
        if byName.count == 1 { return byName[0].id }
        if key.count >= Self.shortIDLength {
            let byID = tools.filter { $0.id.uuidString.lowercased().hasPrefix(key.lowercased()) }
            if byID.count == 1 { return byID[0].id }
        }
        if byName.count > 1 { throw Problem("More than one tool is called \"\(key)\". Use its id from get_document.") }
        throw Problem("No tool \"\(key)\". Tools: \(names.isEmpty ? "none" : names).")
    }

    /// Adds one control a spec describes: `{kind, label?, ref?, drives?: [{to, input}],
    /// from?: {from, output}, inputs?}`.
    private func addControl(_ spec: [String: Any], to tool: UUID, _ batch: Batch) throws {
        let given = try text(spec, "kind")
        let kind = given.hasPrefix("control.") ? given : "control.\(given)"
        guard PatchKind.controls.contains(kind) else {
            let kinds = PatchKind.controls.map { $0.replacingOccurrences(of: "control.", with: "") }.sorted()
            throw Problem("Unknown control \"\(given)\". Controls: \(kinds.joined(separator: ", ")).")
        }
        var drives: [PortRef] = []
        for raw in spec["drives"] as? [Any] ?? [] {
            guard let target = raw as? [String: Any] else { throw Problem("Each of \"drives\" is {to, input}.") }
            let (toKey, inputKey) = try endpoint(target, "to", "input")
            let id = try nodeID(toKey, batch)
            let destination = try node(id)
            let input = try port(inputKey, in: inputs(of: destination), of: destination, "input")
            if store.document.graph.connections.contains(where: { $0.to == PortRef(node: id, port: input.id) }), !PatchKind.watchers.contains(kind) {
                throw Problem("The input \"\(input.id)\" of \(store.title(for: destination)) already has a cable. A control drives an input that holds a value; put a graph or a monitor in a cable to watch it.")
            }
            // What the control gives must be able to go in: a slider gives a number, not a color.
            let ref = PortRef(node: id, port: input.id)
            let outputID = store.output(of: kind, into: ref)
            if let output = store.registry.definition(kind)?.outputs.first(where: { $0.id == outputID }),
               case let .fixed(type) = output.type, !Value.canConnect(from: type, to: input.type) {
                throw Problem("A \(given.replacingOccurrences(of: "control.", with: "")) gives a \(type.rawValue), which cannot go into the \(input.type.rawValue) input \"\(input.id)\" of \(store.title(for: destination)).")
            }
            drives.append(ref)
        }
        let source: PortRef?
        if let from = spec["from"] as? [String: Any] {
            guard PatchKind.watchers.contains(kind) else { throw Problem("Only a graph or a monitor takes \"from\": what it watches.") }
            let (fromKey, outputKey) = try endpoint(from, "from", "output")
            let id = try nodeID(fromKey, batch)
            let patch = try node(id)
            source = PortRef(node: id, port: try port(outputKey, in: outputs(of: patch), of: patch, "output").id)
        } else {
            source = nil
        }
        // A Value Graph goes into the cable it watches: what fed the input it drives now
        // feeds the graph.
        // Every input it drives must already be fed the same way (or none of them), and
        // `from` must be that feed: watching a cable never rewires the prototype.
        var watched: PortRef?
        if PatchKind.watchers.contains(kind) {
            let feeds = drives.map { ref in store.document.graph.connections.first { $0.to == ref }?.from }
            if Set(feeds.map { $0.map { "\($0.node).\($0.port)" } ?? "" }).count > 1 {
                throw Problem("A graph or monitor goes into one cable. The inputs in \"drives\" are fed from different places (or some from none): add one for each.")
            }
            watched = feeds.first ?? nil
            if let source, let watched, source != watched {
                throw Problem("\"from\" is not what feeds the inputs in \"drives\". Leave out \"from\" to watch the cable that is there.")
            }
            if let source, watched == nil, !drives.isEmpty {
                throw Problem("A watcher with \"from\" and \"drives\" would cable \"from\" into inputs it does not feed now. Give one or the other.")
            }
            // A graph passes on a number. In a cable that carries anything else (a switch into
            // a text) it would change what arrives: "1" where "true" was.
            if kind == PatchKind.graph, let feed = source ?? watched,
               let type = store.document.graph.node(feed.node).flatMap({ store.registry.ports(for: $0).output(feed.port)?.type }),
               type != .number {
                throw Problem("A graph plots a number, and that cable carries a \(type.rawValue). Watch a number instead.")
            }
        }
        guard let id = store.addControl(kind, to: tool, label: spec["label"] as? String, drives: drives) else {
            throw Problem("The control could not be cabled into what \"drives\" names. Call get_document and use the inputs it lists.")
        }
        if let ref = spec["ref"] as? String {
            batch.nodes[ref] = id
            batch.created[ref] = Self.short(id)
        }
        if let feed = source ?? watched {
            guard store.connect(from: feed, to: PortRef(node: id, port: "value")) else {
                throw Problem("A graph plots a number; that output is not one.")
            }
        }
        try setInputs(spec["inputs"], of: id)
        // Values given with the control are where the tool starts: Reset comes back to them.
        if spec["inputs"] != nil { store.rememberStart(ofControl: id) }
        let control = try node(id)
        let ports = store.registry.ports(for: control).inputs
        func number(_ port: String) -> Double? {
            ports.first { $0.id == port }.map { store.registry.literal(for: $0, of: control).numberValue }
        }
        if let low = number("min"), let high = number("max"), kind != PatchKind.graph, kind != PatchKind.pad, !(low < high) {
            throw Problem("A control's min must be less than its max (got \(Value.format(low)) and \(Value.format(high))).")
        }
        if let step = number("step"), step < 0 { throw Problem("A control's step is 0 (slides freely) or more.") }
        if kind == PatchKind.picker, PatchKind.choices(control.inputs["options"]?.textValue ?? "").isEmpty {
            throw Problem("A picker needs options, separated by commas.")
        }
    }

    /// The tools, for `describe`: each control's value, range and what it drives.
    private func describeTools(end: (PortRef) -> String) -> [[String: Any]] {
        let graph = store.document.graph
        let registry = store.registry
        func control(_ id: NodeID) -> [String: Any]? {
            guard let node = graph.node(id) else { return nil }
            var out: [String: Any] = [
                "id": Self.short(id), "kind": node.kind.replacingOccurrences(of: "control.", with: ""),
                "label": store.label(ofControl: node),
            ]
            for port in registry.ports(for: node).inputs {
                out[port.id] = Self.plain(registry.literal(for: port, of: node))
            }
            let drives = graph.connections.filter { $0.from.node == id }.map { end($0.to) }
            if !drives.isEmpty { out["drives"] = drives }
            if let feed = graph.connections.first(where: { $0.to.node == id }) { out["from"] = end(feed.from) }
            return out
        }
        var out = store.tools.map { tool -> [String: Any] in
            ["id": Self.short(tool.id), "name": tool.name, "controls": tool.controls.compactMap(control)]
        }
        let loose = graph.looseControls.compactMap(control)
        if !loose.isEmpty { out.append(["name": "Controls", "loose": true, "controls": loose]) }
        return out
    }

    private func set(_ any: Any?, on layer: inout Layer) throws {
        guard let properties = any as? [String: Any] else { return }
        for (key, raw) in properties.sorted(by: { $0.key < $1.key }) {
            let input = try input(key, for: layer)
            input.set(try Self.value(raw, as: input.type, options: input.options), on: &layer)
        }
    }

    /// Sets a JavaScript patch's script, and says so when the script does not work: a
    /// script with a mistake has no ports, so everything after it would fail confusingly.
    private func setScript(_ script: String, of id: NodeID) throws {
        store.setScript(script, node: id)
        if let problem = Script.interface(of: script).error {
            throw Problem("The script does not run: \(problem)")
        }
    }

    /// Changes a scene from an operation's `inputs` (the scene's own, by id or name),
    /// `objects` (each found by name and changed, or added) and `remove` (names).
    private func setScene(_ request: [String: Any], of id: LayerID) throws {
        guard let layer = store.document.layer(id), var scene = layer.scene else { return }
        let operation = try expandScene(request, in: scene, view: id)
        func find(_ key: String, in inputs: [SceneInput], of what: String) throws -> SceneInput {
            let wanted = key.lowercased().filter { !$0.isWhitespace }
            if let input = inputs.first(where: { $0.id.lowercased() == wanted || $0.name.lowercased().filter { !$0.isWhitespace } == wanted }) { return input }
            throw Problem("\(what) has no input \"\(key)\". Its inputs: \(inputs.map { "\($0.id): \($0.type.rawValue)" }.joined(separator: ", ")).")
        }
        for (key, raw) in (operation["inputs"] as? [String: Any] ?? [:]).sorted(by: { $0.key < $1.key }) {
            let input = try find(key, in: SceneUse.inputs, of: "A scene")
            // The environment is a preset or an HDRI: a Poly Haven one, or a .hdr file the document has.
            if input.id == "environment", let text = raw as? String,
               !SceneUse.environments.contains(where: { $0.caseInsensitiveCompare(text) == .orderedSame }) {
                let name = text.trimmingCharacters(in: .whitespaces)
                guard PolyHaven.Name(name) != nil || (store.assets[name] != nil && name.lowercased().hasSuffix(".hdr")) else {
                    throw Problem("\"\(text)\" is not an environment. Use one of \(SceneUse.environments.joined(separator: ", ")), a Poly Haven HDRI (polyhaven:<id>@1k, from a polyHavenHDRI patch) or a .hdr file in the document.")
                }
                scene.set(.text(name), for: SceneUse.Key(input: input.id))
                continue
            }
            scene.set(try Self.value(raw, as: input.type, options: input.options), for: SceneUse.Key(input: input.id))
        }
        if let removed = operation["remove"] {
            guard let names = removed as? [String] else { throw Problem("\"remove\" is a list of object names.") }
            for name in names {
                guard let object = scene.object(named: name) else { throw Problem("The scene has no object \"\(name)\".") }
                scene.objects.removeAll { $0.id == object.id }
            }
        }
        if let listed = operation["objects"] {
            guard let objects = listed as? [[String: Any]] else { throw Problem("\"objects\" is a list of objects, each with a name and a shape.") }
            // Index once after removals. Keep the original name/id precedence,
            // including the first case-insensitive match in document order.
            var byID = [String: Int](), exact = [String: Int](), folded = [String: Int]()
            func index(_ item: SceneObject, at i: Int) {
                byID[item.id] = i
                exact[item.name] = min(exact[item.name] ?? i, i)
                let key = item.name.lowercased()
                folded[key] = min(folded[key] ?? i, i)
            }
            func named(_ name: String) -> Int? { exact[name] ?? byID[name] ?? folded[name.lowercased()] }
            for i in scene.objects.indices { index(scene.objects[i], at: i) }
            var references: [(Int, [String: Any])] = []
            for described in objects {
                let name = (described["name"] as? String)?.trimmingCharacters(in: .whitespaces)
                var object: SceneObject
                // An id from `get_document` names the object even when the name changes: a rename.
                if let id = described["id"] {
                    guard let id = id as? String, let existing = byID[id] else {
                        throw Problem("No object in this scene has the id \(described["id"].map { "\($0)" } ?? ""). Leave out id to add one.")
                    }
                    object = scene.objects[existing]
                    if let name, !name.isEmpty, name != object.name {
                        guard !scene.objects.contains(where: { $0.name == name && $0.id != id }) else {
                            throw Problem("Another object is already called \(name).")
                        }
                        // A rename may expose another object with the old spelling.
                        let old = object.name
                        exact[old] = scene.objects.indices.first { $0 != existing && scene.objects[$0].name == old }
                        folded[old.lowercased()] = scene.objects.indices.first {
                            $0 != existing && scene.objects[$0].name.lowercased() == old.lowercased()
                        }
                        object.name = name
                        index(object, at: existing)
                    }
                } else if let name, let existing = named(name) {
                    object = scene.objects[existing]
                } else {
                    guard described["shape"] != nil || described["model"] != nil else {
                        throw Problem("A new object needs a shape: \(SceneObject.Shape.builtIn.map(\.rawValue).joined(separator: ", ")), or a model.")
                    }
                    object = SceneObject(name: name?.isEmpty == false ? name : nil, shape: .box)
                    if exact[object.name] != nil {
                        var index = 2
                        let base = object.name
                        while exact["\(base) \(index)"] != nil { index += 1 }
                        object.name = "\(base) \(index)"
                    }
                }
                if let shape = described["shape"] as? String {
                    guard let known = SceneObject.Shape(named: shape) else {
                        throw Problem("Unknown shape \"\(shape)\". Shapes: \(SceneObject.Shape.builtIn.map(\.rawValue).joined(separator: ", ")); a file is given as \"model\".")
                    }
                    object.shape = known
                    if known != .model { object.model = nil }
                }
                if let model = described["model"] as? String, let name = PolyHaven.Name(model) {
                    // A Poly Haven model is an input, which a cable could bring as well.
                    if object.shape != .particles { object.shape = .model }
                    object.model = nil
                    object.values["model"] = .text(name.description)
                } else if let model = described["model"] as? String {
                    let files = store.assets.keys.filter { LayerRenderer.modelExtensions.contains(($0 as NSString).pathExtension.lowercased()) }.sorted()
                    guard files.contains(model) else {
                        throw Problem("There is no model file \"\(model)\" in the document. \(files.isEmpty ? "It has none: the person adds one in the Inspector (Add to Scene > Model from File). Use shapes meanwhile." : "Its model files: \(files.joined(separator: ", ")).")")
                    }
                    if object.shape != .particles { object.shape = .model }
                    object.model = model
                    object.values["model"] = nil
                }
                // A model with no file yet is one a cable will bring (a Poly Haven Model patch's);
                // `get_document` says so in `shape_error` until one does.
                for (key, raw) in described.sorted(by: { $0.key < $1.key }) where !["id", "name", "shape", "model", "parent", "material"].contains(key) {
                    let input = try SceneObject.input(key) ?? find(key, in: SceneObject.inputs, of: "An object")
                    if raw is NSNull { object.values[input.id] = nil }
                    else { object.values[input.id] = try Self.value(raw, as: input.type, options: input.options) }
                }
                let position = byID[object.id] ?? scene.objects.count
                if position < scene.objects.count {
                    scene.objects[position] = object
                } else {
                    // Only a new object counts against the limit: changing an existing one is fine.
                    guard scene.objects.count < Self.mostSceneObjects else {
                        throw Problem("A scene holds at most \(Self.mostSceneObjects) objects.")
                    }
                    index(object, at: position)
                    scene.objects.append(object)
                }
                if described["parent"] != nil || described["material"] != nil { references.append((position, described)) }
            }
            for (i, fields) in references {
                for key in ["parent", "material"] {
                    guard let raw = fields[key] else { continue }
                    guard let name = raw as? String else { throw Problem("Use a name or an empty string for \(key).") }
                    let target = (byID[name] ?? named(name)).map { scene.objects[$0] }
                    let parent = key == "parent"
                    if !name.isEmpty {
                        guard let target, target.shape == (parent ? .group : .material),
                              parent ? scene.objects[i].shape != .material : scene.objects[i].takesMaterial else {
                            throw Problem("Invalid \(key) reference to \(name).")
                        }
                        if parent {
                            var ancestor: String? = target.id
                            while let id = ancestor, let j = byID[id] {
                                guard j != i else { throw Problem("A group cannot contain itself.") }
                                ancestor = scene.objects[j].parentID
                            }
                        }
                    }
                    if parent { scene.objects[i].parentID = name.isEmpty ? nil : target?.id }
                    else { scene.objects[i].materialID = name.isEmpty ? nil : target?.id }
                }
            }
        }
        if let frame = operation["frame"] {
            try frameScene(&scene, target: frame, layer: layer)
        }
        let changed = scene
        store.setScene(of: id) { $0 = changed }
        if let animation = operation["animate"] {
            try animateScene(animation, id: id, scene: scene)
        }
    }

    /// The most objects an agent may put in one scene.
    static let mostSceneObjects = 512

    /// Sets a shader view's code, and says so when Metal will not compile it.
    private func setShader(_ source: String, of id: LayerID) throws {
        store.setShader(source, of: id)
        if let problem = ShaderCompiler.error(in: source) {
            throw Problem("The shader does not compile: \(problem)")
        }
    }

    /// Sets inputs of a view an extension draws, each named by its id or its name.
    private func setCustomInputs(_ any: Any?, of id: LayerID, _ view: CustomViewDefinition) throws {
        guard let inputs = any as? [String: Any] else { return }
        for (key, raw) in inputs.sorted(by: { $0.key < $1.key }) {
            let wanted = key.lowercased()
            guard let port = view.inputs.first(where: { $0.id.lowercased() == wanted || $0.name.lowercased() == wanted }) else {
                let known = view.inputs.map { "\($0.id): \($0.type.rawValue)" }.joined(separator: ", ")
                throw Problem("\(view.name) has no input \"\(key)\". Its inputs: \(known.isEmpty ? "none" : known).")
            }
            store.setCustomInput(port.id, of: id, to: try Self.value(raw, as: port.type, options: port.options))
        }
    }

    private func setShaderInputs(_ any: Any?, of id: LayerID) throws {
        guard let inputs = any as? [String: Any] else { return }
        for (key, raw) in inputs.sorted(by: { $0.key < $1.key }) {
            let uniforms = store.document.layer(id)?.shader.map(ShaderSource.uniforms(of:)) ?? []
            let wanted = key.lowercased()
            guard let uniform = uniforms.first(where: { $0.name.lowercased() == wanted || $0.port.name.lowercased() == wanted }) else {
                let known = uniforms.map { "\($0.name): \($0.kind.portType.rawValue)" }.joined(separator: ", ")
                throw Problem("The shader has no input \"\(key)\". Its inputs: \(known.isEmpty ? "none" : known).")
            }
            store.setShaderInput(uniform.name, of: id, to: try Self.value(raw, as: uniform.kind.portType, options: []))
        }
    }

    private func setInputs(_ any: Any?, of id: NodeID) throws {
        guard let inputs = any as? [String: Any], !inputs.isEmpty else { return }
        let patch = try node(id)
        // A picker's `options` changes the allowed choices of its `value` port, so apply sequentially.
        if patch.kind == PatchKind.picker && inputs["options"] != nil {
            for (key, raw) in inputs.sorted(by: { $0.key < $1.key }) {
                let current = try node(id)
                let input = try port(key, in: store.registry.ports(for: current).inputs, of: current, "input")
                store.setLiteral(try Self.value(raw, as: input.type, options: input.options), node: id, port: input.id)
            }
            return
        }
        let ports = store.registry.ports(for: patch).inputs
        var parsed: [(String, Value)] = []
        for (key, raw) in inputs.sorted(by: { $0.key < $1.key }) {
            let input = try port(key, in: ports, of: patch, "input")
            var value = try Self.value(raw, as: input.type, options: input.options)
            if case .pulse = value { value = .pulse(false) }
            parsed.append((input.id, value))
        }
        guard !parsed.isEmpty else { return }
        store.apply("Set Inputs") { document in
            document.graph.update(id) { node in
                for (portID, value) in parsed { node.inputs[portID] = value }
            }
        }
    }

    private func setComponentInputs(_ any: Any?, of layer: LayerID) throws {
        guard let inputs = any as? [String: Any] else { return }
        guard let use = store.document.layer(layer)?.component, let definition = store.fullDocument.component(use.id) else {
            throw Problem("That view is not a component instance.")
        }
        for (key, raw) in inputs.sorted(by: { $0.key < $1.key }) {
            let wanted = key.lowercased()
            guard let input = definition.inputs.first(where: { $0.name.lowercased() == wanted || $0.id.lowercased() == wanted }) else {
                throw Problem("\(definition.name) has no input \"\(key)\". Its inputs: \(definition.inputs.map(\.name).joined(separator: ", ")).")
            }
            store.setComponentInput(input.id, of: layer, to: try Self.value(raw, as: input.type, options: input.options))
        }
    }

    private func setType(_ name: String, of id: NodeID) throws {
        let patch = try node(id)
        guard let definition = store.registry.definition(patch.kind), definition.isGeneric else {
            throw Problem("\(store.title(for: patch)) works on one type only.")
        }
        guard let type = PortType(rawValue: name), definition.genericTypes.contains(type) else {
            throw Problem("\(store.title(for: patch)) can be: \(definition.genericTypes.map(\.rawValue).joined(separator: ", ")).")
        }
        store.setValueType(type, node: id)
    }
}
