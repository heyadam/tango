import AppKit
import Foundation
import PaperEngine
import PaperGallery
import PaperModel
import PaperRender

/// The MCP server an outside coding agent (Claude Code, Codex, Cursor) talks to: JSON-RPC
/// messages in, JSON-RPC messages out. No sockets here, so tests can drive it directly;
/// `AgentListener` carries the messages over HTTP.
///
/// Answers `initialize`, `ping`, `tools/list`, `tools/call`, `resources/list`, `resources/read`,
/// `prompts/list`, and `prompts/get`.
public final class AgentServer {
    public static let protocolVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    public static let editName = "Agent Edit"

    public let documents: OpenDocuments
    public let variations: AgentVariationStore
    /// Hook for opening a new document window; overridden in headless unit tests.
    public var openDocument: ((String?, DeviceTemplate?, GalleryItem?) throws -> (id: String, name: String, device: String))?
    /// Called when a tool call begins (`name`) and finishes (`nil`), for live UI indicators.
    public var onActivity: ((String?) -> Void)?

    // One listener can serve several connections while a scene is preparing.
    private var activeCalls = 0
    private func beginCall(_ name: String) {
        activeCalls += 1
        onActivity?(name)
    }

    private func endCall() {
        activeCalls -= 1
        if activeCalls == 0 { onActivity?(nil) }
    }

    public init(documents: OpenDocuments = .shared, variations: AgentVariationStore? = nil) {
        self.documents = documents
        // Share one variation store for the app's live OpenDocuments so listener restarts
        // keep existing ViewerDeck variation cards and their Apply buttons working.
        self.variations = variations ?? (documents === OpenDocuments.shared ? .shared : AgentVariationStore())
    }

    // MARK: Messages

    /// Answers one message, or a batch of them. `nil` when nothing is owed (notifications).
    public func handle(_ body: Data) -> Data? {
        guard let parsed = try? JSONSerialization.jsonObject(with: body) else {
            return Self.encode(Self.failure(id: NSNull(), code: -32700, message: "Parse error"))
        }
        if let batch = parsed as? [Any] {
            let answers = batch.compactMap(answer)
            return answers.isEmpty ? nil : Self.encode(answers)
        }
        return answer(parsed).map(Self.encode)
    }

    /// The live HTTP listener can suspend between messages in a batch.
    func handleLive(_ body: Data) async -> Data? {
        guard let parsed = try? JSONSerialization.jsonObject(with: body) else { return handle(body) }
        if let batch = parsed as? [Any] {
            var replies = [[String: Any]]()
            for message in batch {
                if let reply = await answerLive(message) { replies.append(reply) }
            }
            return replies.isEmpty ? nil : Self.encode(replies)
        }
        return await answerLive(parsed).map(Self.encode)
    }

    private func target(_ arguments: [String: Any]) throws -> DocumentStore {
        if let variation = arguments["variation"] as? String, !variation.isEmpty {
            return try variations.find(variation).store
        }
        return try documents.find(arguments["document"] as? String).store
    }

    private func answerLive(_ any: Any) async -> [String: Any]? {
        guard let message = any as? [String: Any], message["method"] as? String == "tools/call",
              let id = message["id"], !(id is NSNull), let params = message["params"] as? [String: Any],
              let name = params["name"] as? String else { return answer(any) }
        let args = params["arguments"] as? [String: Any] ?? [:]
        guard let plan = ScenePreparation.Plan.work(name, args), invalidCall(name, args) == nil,
              let store = try? target(args) else { return answer(any) }
        let scope = store.scope
        let revision = store.documentRevision
        beginCall(name)
        defer { endCall() }
        var tools = AssistantToolbox(store: store, editName: Self.editName)
        tools.preparation = await plan.prepare()
        guard !Task.isCancelled else {
            return Self.success(id: id, reply("Scene preparation cancelled.", isError: true))
        }
        guard (try? target(args)) === store, scope == store.scope else {
            return Self.success(id: id, reply("Scene target changed during preparation. Retry with a document id.", isError: true))
        }
        guard name != "edit_document" || revision == store.documentRevision else {
            return Self.success(id: id, reply("Document changed during preparation. Read its current state and retry.", isError: true))
        }
        var result = tools.call(name, input: args)
        if !result.isError, name == "edit_document" { store.noteExternalAgentActivity() }
        await result.finishShots()
        return Self.success(id: id, reply(result.text, images: result.images, isError: result.isError))
    }

    private func answer(_ any: Any) -> [String: Any]? {
        guard let message = any as? [String: Any], let method = message["method"] as? String else {
            // A response to something we never asked, or not a request at all.
            if let message = any as? [String: Any], message["result"] != nil || message["error"] != nil { return nil }
            return Self.failure(id: NSNull(), code: -32600, message: "Invalid request")
        }
        guard let id = message["id"], !(id is NSNull) else { return nil }
        let params = message["params"] as? [String: Any] ?? [:]
        switch method {
        case "initialize":
            let asked = params["protocolVersion"] as? String ?? ""
            return Self.success(id: id, [
                "protocolVersion": Self.protocolVersions.contains(asked) ? asked : Self.protocolVersions[0],
                "capabilities": [
                    "tools": [String: Any](),
                    "resources": [String: Any](),
                    "prompts": [String: Any](),
                ],
                "serverInfo": [
                    "name": "tango",
                    "version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1",
                ],
                "instructions": Self.instructions,
            ])
        case "ping":
            return Self.success(id: id, [:])
        case "tools/list":
            return Self.success(id: id, ["tools": Self.mcpTools])
        case "tools/call":
            guard let name = params["name"] as? String, Self.tools.contains(where: { $0["name"] as? String == name }) else {
                return Self.failure(id: id, code: -32602, message: "Unknown tool \(params["name"] ?? "")")
            }
            beginCall(name)
            let result = call(name, params["arguments"] as? [String: Any] ?? [:])
            endCall()
            return Self.success(id: id, result)
        case "resources/list":
            return Self.success(id: id, ["resources": Self.resources])
        case "resources/read":
            guard let uri = params["uri"] as? String else {
                return Self.failure(id: id, code: -32602, message: "Missing resource uri.")
            }
            guard let content = readResource(uri) else {
                return Self.failure(id: id, code: -32602, message: "Unknown resource \(uri).")
            }
            return Self.success(id: id, ["contents": [content]])
        case "prompts/list":
            return Self.success(id: id, ["prompts": Self.prompts])
        case "prompts/get":
            guard let name = params["name"] as? String,
                  let prompt = getPrompt(name, arguments: params["arguments"] as? [String: Any] ?? [:]) else {
                return Self.failure(id: id, code: -32602, message: "Unknown prompt \(params["name"] ?? "").")
            }
            return Self.success(id: id, prompt)
        default:
            return Self.failure(id: id, code: -32601, message: "Method not found: \(method)")
        }
    }

    static func success(id: Any, _ result: [String: Any]) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "result": result]
    }

    static func failure(id: Any, code: Int, message: String) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]]
    }

    static func encode(_ object: Any) -> Data {
        (try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes])) ?? Data("{}".utf8)
    }

    // MARK: Tools

    /// A `tools/call` result: the text, then each picture (base64) as an image block.
    static func toolResult(_ text: String, images: [(data: String, mediaType: String)] = [], isError: Bool = false) -> [String: Any] {
        var content: [[String: Any]] = [["type": "text", "text": text]]
        for image in images {
            content.append(["type": "image", "data": image.data, "mimeType": image.mediaType])
        }
        return ["content": content, "isError": isError]
    }

    private func reply(_ text: String, images: [Data] = [], isError: Bool = false) -> [String: Any] {
        Self.toolResult(text, images: images.map { ($0.base64EncodedString(), AssistantToolResult.mediaType(for: $0)) }, isError: isError)
    }

    private func invalidCall(_ name: String, _ arguments: [String: Any]) -> [String: Any]? {
        if name == "set_window", arguments["variation"] != nil {
            return reply("set_window arranges a document's window, and a variation has none: pass its document instead (list_documents shows which).", isError: true)
        }
        if let props = (Self.tools.first { $0["name"] as? String == name }?["inputSchema"] as? [String: Any])?["properties"] as? [String: Any],
           let key = arguments.keys.sorted().first(where: { props[$0] == nil }) {
            let allowed = props.keys.sorted().joined(separator: ", ")
            return reply("Unknown argument \"\(key)\": \(name) takes \(allowed.isEmpty ? "no arguments" : allowed).", isError: true)
        }
        return nil
    }

    private func call(_ name: String, _ arguments: [String: Any]) -> [String: Any] {
        if let error = invalidCall(name, arguments) { return error }
        do {
            return try runTool(name, arguments)
        } catch let problem as OpenDocuments.NotFound {
            return reply(problem.message, isError: true)
        } catch {
            return reply(error.localizedDescription, isError: true)
        }
    }

    private func runTool(_ name: String, _ arguments: [String: Any]) throws -> [String: Any] {
        switch name {
        case "list_documents":
            return reply(AssistantToolbox.json(["documents": openDocumentList(withComponent: true)]))

        case "new_document":
            let title = (arguments["name"] as? String).flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
            var device: DeviceTemplate?
            if let wantedDevice = arguments["device"] as? String, !wantedDevice.isEmpty {
                let key = wantedDevice.lowercased()
                guard let found = DeviceTemplate.named(key) else {
                    let known = DeviceTemplate.all.map(\.name).joined(separator: ", ")
                    return reply("Unknown device \"\(wantedDevice)\". Devices: \(known).", isError: true)
                }
                device = found
            }
            var example: GalleryItem?
            if let wantedExample = arguments["from_example"] as? String, !wantedExample.isEmpty {
                let key = wantedExample.lowercased()
                guard let found = Gallery.items.first(where: { $0.id.lowercased() == key || $0.title.lowercased() == key }) else {
                    let known = Gallery.items.map(\.id).joined(separator: ", ")
                    return reply("Unknown gallery example \"\(wantedExample)\". Examples: \(known).", isError: true)
                }
                example = found
            }
            do {
                let created = try (openDocument ?? defaultOpenDocument)(title, device, example)
                return reply(AssistantToolbox.json([
                    "id": created.id, "name": created.name, "device": created.device,
                    "note": "Opened and brought to front. You can call edit_document immediately.",
                ]))
            } catch {
                return reply("Could not create document: \(error.localizedDescription)", isError: true)
            }

        case "create_variation":
            let parent = try documents.find(arguments["document"] as? String).store
            let title = arguments["title"] as? String ?? ""
            let entry = try variations.create(title: title, in: parent)
            return reply(AssistantToolbox.json([
                "variation": entry.id, "title": entry.title,
                "note": "Variation is now live in the Viewer Deck beside the document with mirrored touches. Pass variation: \"\(entry.id)\" to edit_document, get_document, view_prototype or interact_prototype.",
            ]))

        case "apply_variation":
            guard let id = arguments["variation"] as? String, !id.isEmpty else {
                return reply("Missing \"variation\" id from create_variation.", isError: true)
            }
            let entry = try variations.apply(id)
            // Named as list_documents names it: left out, a later call would go to
            // whichever window is in front, which may be another document.
            let doc = documents.all.first { $0.store === entry.parent }?.entry
            let dest = doc.map { "the document \"\($0.name)\" (id \($0.id))" } ?? "its document"
            let next = doc.map {
                "From here on pass document: \"\($0.id)\" in place of `variation`, so your calls reach this document and not whichever window is in front."
            } ?? "Call list_documents to find that document's id, and pass it as `document`."
            return reply("Applied variation \"\(entry.title)\" (\(entry.id)) to \(dest) as one undo step. It is the document now: the other variations were discarded, so their ids no longer work. \(next)")

        case "clear_variations":
            let parent = try documents.find(arguments["document"] as? String).store
            let removed = variations.clear(in: parent)
            return reply(removed == 0 ? "No MCP variations were open." : "Cleared \(removed) variation\(removed == 1 ? "" : "s") from the Viewer Deck.")

        case "set_window":
            let store = try documents.find(arguments["document"] as? String).store
            let result = Self.setWindow(store, arguments)
            return reply(result.text, isError: result.isError)

        case "get_reference":
            var store = documents.front?.store
            if let wanted = arguments["document"] {
                guard let key = wanted as? String else { return reply("\"document\" must be text.", isError: true) }
                store = try documents.find(key).store
            }
            var topics: [String]?
            if let wanted = arguments["topics"] {
                guard let list = wanted as? [String] else {
                    return reply("\"topics\" must be an array of topic names, such as [\"sketch\"].", isError: true)
                }
                let unknown = list.filter { !Self.referenceTopics.contains($0.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)) }
                if !unknown.isEmpty {
                    return reply("Unknown topic(s): \(unknown.joined(separator: ", ")). Topics: \(Self.referenceTopics.joined(separator: ", ")).", isError: true)
                }
                topics = list
            }
            return reply(referenceText(for: store, topics: topics))

        default:
            let store = try target(arguments)
            let result = AssistantToolbox(store: store, editName: Self.editName).call(name, input: arguments)
            if !result.isError, name == "edit_document" || name == "undo" || name == "redo" {
                store.noteExternalAgentActivity()
            }
            return reply(result.text, images: result.images, isError: result.isError)
        }
    }

    // MARK: The window

    /// `set_window`: what the person sees of a document, never the document itself. Each
    /// argument left out stays as it is; with none, it only reports. Changes go through the
    /// same store calls as the toolbar and menus, so what those refuse (a mode switch or a move
    /// of the Viewer while a movie records) is refused here too, and said. What is said wrong
    /// (an unknown argument, a value of the wrong kind) is said too, never passed over.
    static func setWindow(_ store: DocumentStore, _ arguments: [String: Any]) -> (text: String, isError: Bool) {
        var problems: [String] = []

        func text(_ key: String) -> String? {
            guard let value = arguments[key] else { return nil }
            guard let text = value as? String else {
                problems.append("\"\(key)\" must be text.")
                return nil
            }
            return text.lowercased()
        }
        func flag(_ key: String) -> Bool? {
            guard let value = arguments[key] else { return nil }
            // JSON true and false, not the numbers 1 and 0 that Foundation also bridges to Bool.
            guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else {
                problems.append("\"\(key)\" must be true or false.")
                return nil
            }
            return number.boolValue
        }

        // The mode first: what follows applies to the mode the window ends in.
        var modeRefused = false
        if let wanted = text("mode") {
            let mode: EditorViewMode? = switch wanted {
            case "ide", "design": .design
            case "agents", "agent": .agent
            default: nil
            }
            if let mode {
                store.setViewMode(mode)
                if store.viewMode != mode {
                    modeRefused = true
                    problems.append("The mode cannot change while the Viewer records a movie it is attached for.")
                }
            } else {
                problems.append("Unknown mode \"\(wanted)\": use \"ide\" or \"agents\".")
            }
        }

        if let wanted = text("pane") {
            if store.viewMode != .agent {
                if !modeRefused {
                    problems.append("\"pane\" is the pane beside the chat in Agents mode; pass mode \"agents\" too, or use \"canvas\" in IDE mode.")
                }
            } else {
                switch wanted {
                case "canvas": store.setAgentPaneSurface(.canvas)
                case "patches": store.setAgentPaneSurface(.patches)
                case "closed", "none": store.dismissAgentPane()
                default: problems.append("Unknown pane \"\(wanted)\": use \"canvas\", \"patches\" or \"closed\".")
                }
            }
        }

        if let canvas = flag("canvas") {
            if store.viewMode == .design {
                // This window only: not what every new window opens with.
                store.setShowsCanvasForThisWindow(canvas)
            } else if !modeRefused {
                problems.append("\"canvas\" is the Canvas above the graph in IDE mode; in Agents mode use pane \"canvas\".")
            }
        }

        if let patches = flag("patches") {
            if store.viewMode == .design {
                // This window only, as the Canvas is.
                store.setShowsPatchesForThisWindow(patches)
            } else if !modeRefused {
                problems.append("\"patches\" is the patch graph in IDE mode; in Agents mode use pane \"patches\".")
            }
        }

        let viewer = flag("viewer")
        if let wanted = text("viewer_placement") {
            let placement: ViewerPlacement? = switch wanted {
            case "docked", "attached": .docked
            case "floating", "detached": .floating
            default: nil
            }
            if let placement {
                // Moving the Viewer also shows it, as the toolbar's button does; asked only to
                // move it, a hidden Viewer stays hidden, and the sidebar as it was.
                let shown = store.showsViewer
                let sidebar = (store.showsAgentInspector, store.agentSidebarTab)
                store.setViewerPlacement(placement)
                if viewer == nil, !shown, store.showsViewer {
                    store.showsViewer = false
                    (store.showsAgentInspector, store.agentSidebarTab) = sidebar
                }
                if store.viewerPlacement != placement {
                    problems.append("The Viewer cannot move while it records a movie.")
                }
            } else {
                problems.append("Unknown viewer_placement \"\(wanted)\": use \"docked\" or \"floating\".")
            }
        }

        if let viewer { store.setViewerVisible(viewer) }
        if let tools = flag("tools") { store.showsTools = tools }

        var state: [String: Any] = [
            "mode": store.viewMode == .design ? "ide" : "agents",
            // Whether it is on screen, as the toolbar's Viewer button shows: docked in Agents
            // mode behind another sidebar tab, it is not.
            "viewer": store.isViewerVisible,
            "viewer_placement": store.viewerPlacement.rawValue,
            "tools": store.showsTools,
        ]
        if store.viewMode == .design {
            state["canvas"] = store.showsCanvas
            state["patches"] = store.showsPatches
        } else {
            state["pane"] = store.agentPane?.surface.rawValue ?? "closed"
        }
        if !problems.isEmpty { state["problems"] = problems }
        return (AssistantToolbox.json(state), !problems.isEmpty)
    }

    /// Opens a fresh untitled document (or a gallery example) in the running Mac app.
    private func defaultOpenDocument(
        name: String?, device: DeviceTemplate?, example: GalleryItem?
    ) throws -> (id: String, name: String, device: String) {
        var package: DocumentPackage
        let displayName: String
        if let example {
            package = try example.load()
            displayName = name ?? example.title
        } else {
            var doc = PaperModel.Document.blank()
            if let device { doc.screen.set(.size, .size(device.size)) }
            package = DocumentPackage(document: doc)
            displayName = name ?? "Untitled"
        }
        let existingIDs = Set(documents.all.map(\.entry.id))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("TangoNew-\(UUID().uuidString.prefix(8))")
        let safe = displayName.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        let url = folder.appendingPathComponent("\(safe).\(DocumentPackage.fileExtension)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try package.write(to: url)

        PaperDocument.beginCaptureLoaded()
        defer { _ = PaperDocument.endCaptureLoaded() }
        _ = try NSDocumentController.shared.duplicateDocument(withContentsOf: url, copying: false, displayName: displayName)
        let opened = PaperDocument.endCaptureLoaded()

        let size = package.document.screen.value(.size).sizeValue
        let deviceName = DeviceTemplate.matching(size)?.name ?? "\(Value.format(size.width)) × \(Value.format(size.height))"

        // Register the newly decoded document's store immediately so the returned id always
        // points to the new document, never a pre-existing front window waiting on SwiftUI's
        // next onAppear tick.
        if let opened {
            let store = opened.store
            documents.open(store, name: displayName)
            documents.bringToFront(store)
            if let entry = documents.all.first(where: { $0.store === store })?.entry {
                return (entry.id, entry.name, deviceName)
            }
        }
        if let newlyRegistered = documents.all.last(where: { !existingIDs.contains($0.entry.id) }) {
            documents.bringToFront(newlyRegistered.store)
            return (newlyRegistered.entry.id, newlyRegistered.entry.name, deviceName)
        }
        throw AssistantToolbox.Problem("Opened a new document window, but it has not registered yet. Call list_documents before editing.")
    }

    private func openDocumentList(withComponent: Bool) -> [[String: Any]] {
        documents.all.map { entry, store in
            var item: [String: Any] = ["id": entry.id, "name": entry.name, "front": documents.isFront(entry)]
            if withComponent, let scope = store.scope, let component = store.fullDocument.component(scope) {
                item["editing_component"] = component.name
            }
            let active = variations.list(for: store)
            if !active.isEmpty { item["variations"] = active.map { ["id": $0.id, "title": $0.title] } }
            return item
        }
    }

    static let referenceTopics = ["core", "patches", "components", "tools", "shaders", "scenes", "assets", "sketch", "all"]

    /// Builds either the concise default core reference + topic index, specific requested
    /// topics, or the complete reference when `topics` includes `"all"`.
    func referenceText(for store: DocumentStore?, topics rawTopics: [String]?) -> String {
        let registry = store?.registry ?? ExtensionStore.shared.registry()
        let components = store?.fullDocument.components ?? []
        guard let rawTopics, !rawTopics.isEmpty else {
            let core = AssistantPrompt.reference(topics: [.core], registry: registry, components: components)
            return Self.pacingGuide + "\n\n" + core + "\n\n" + Self.topicIndex
        }
        let lowered = rawTopics.map { $0.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) }
        if lowered.contains("all") {
            return Self.pacingGuide + "\n\n"
                + AssistantPrompt.reference(registry: registry, components: components)
                + "\n\n" + Self.sketchGuide
        }
        let promptTopics = lowered.compactMap(AssistantPrompt.ReferenceTopic.init(rawValue:))
        var sections: [String] = []
        if promptTopics.contains(.core) { sections.append(Self.pacingGuide) }
        if !promptTopics.isEmpty {
            sections.append(AssistantPrompt.reference(topics: promptTopics, registry: registry, components: components))
        }
        if lowered.contains("sketch") { sections.append(Self.sketchGuide) }
        return sections.joined(separator: "\n\n")
    }

    static let topicIndex = """
    # More Reference Topics

    This is the concise core reference (~3.5k tokens) so it fits cleanly in context. Call \
    `get_reference` with `topics` (or read `tango://reference/<topic>`) when you need:
    - `patches`: full list of all built-in and extension patches with their ports
    - `components`: prebuilt iOS components and templates (Button, Toggle, Tab Bar, Sheet, Glass, etc.)
    - `tools`: Design Tools panel (sliders, spring/bezier editors, live graphs, AI prompt tools)
    - `shaders`: Metal Shading Language guide and recipes (Liquid Glass, blur, grain, glow)
    - `scenes`: 3D Metal scenes, ray tracing, clouds, particles, and USDZ models
    - `assets`: SF Symbols, Lucide icons, Material Symbols, Google Fonts, and Unsplash photos
    - `sketch`: Sketching a screen from SwiftUI/React Native code (`mark_baseline`, `get_changes`, `compare_prototype`)
    - `all`: the entire reference at once
    """

    static let instructions = """
    tango is a macOS app for designing interactive mobile prototypes: views on a \
    screen, each one a patch in a graph, and more patches that give them behavior. These tools read and change the \
    document open in the app (or create one with `new_document`); the person sees every edit live and can undo it. Call \
    `get_reference` once before your first edit (it returns the concise core guide + a topic index; pass `topics` such as \
    `["patches","components"]` or `["shaders"]` or `["sketch"]` when needed). Then `get_document`, then \
    `edit_document` (pass `preview: true` to build and inspect in one round-trip; build big designs a screen or section \
    at a time so the person sees it grow), and check interactions with `view_prototype` or `interact_prototype` using \
    semantic `view` names instead of guessing coordinates. For open-ended ideation, call `create_variation` to show 2–4 \
    directions side-by-side live in tango's mirrored-touch Viewer Deck. \
    The person sees the graph one view at a time, so build with containers that hold their own \
    views and patches, and pipe values in and out of a container through ports it publishes \
    (`publish_port`). For icons, type and photos use what the app brings in (Lucide and Material \
    Symbols icons, Google Fonts and Apple's families, Unsplash photos; see `topics: ["assets"]`) rather than drawing \
    icons from shapes or leaving everything in the system font. The app is also a scratch pad for a screen that lives \
    in code: build the screen here from the code and call `mark_baseline`; when the person has played with it, \
    `get_changes` says what they changed so you can write it into the code (`topics: ["sketch"]`).
    """

    /// How an outside agent should pace a big build. The built-in assistant's batches are
    /// built while its model writes them, so one batch is best there; an outside agent's call
    /// reaches the app only when it is whole, so the person sees nothing until then.
    static let pacingGuide = """
    # Building in steps

    The person watches the prototype in the app while you work, but an `edit_document` call \
    reaches the app only once you have written all of it, so a big batch means a minute in which \
    nothing happens for them. For anything bigger than a few views, build in steps the person \
    can see: one `edit_document` call per screen or per section (a header, a list, a tab bar), \
    each with its views, patches and cables together, in the order a designer would build it. \
    This takes precedence over the advice below to make as few calls as you can. Small changes \
    stay one call. A `ref` you gave in an earlier call still names what it made, so the next call \
    can build on it without calling `get_document` again.

    This reference is long. Read all of it before your first edit: every operation, view, \
    property, patch and component is in it, and the last section is about sketching a screen \
    that lives in code.
    """

    /// What an outside agent needs to bring a screen in from code and carry changes back.
    /// It follows the reference in `get_reference`; the built-in assistant has no code to read.
    static let sketchGuide = """
    # Sketching from code

    tango can be a scratch pad for a screen that already exists in code (SwiftUI, React Native, \
    anything). The code stays the truth. You bring the screen in, the person plays with it, and you \
    carry what they changed back into the code. The app never reads the code: you are the bridge.

    ## Bringing a screen in

    - Read the code for the screen and everything it uses: subviews, theme and token files, the model its data comes from.
    - Use `inspect_prototype` for incremental changes, resolved geometry, patch values or performance. \
    Reuse the cursor in the same mode and scope. Refresh on resync_required.
    - Call `get_document`. If the document already has views in it, ask the person to open a new one \
    (File > New) rather than building over their work.
    - Give the screen the device's size with `set_properties` on "screen", then build with `edit_document`.
    - Keep the code's structure. One container per view in the code, with the code's name. A subview \
    used several times with different data is built once per use, with the same structure and names each time. \
    A list drawn from an array is a `loopOverArray` into one row.
    - Write `source` on every view and patch: the file, the line, and what it is, such as \
    `ProfileScreen.swift:57 statsCard VStack`. This is how you will find your way back.
    - Keep tokens as tokens. A spacing, radius or color that the code reads from a theme becomes one \
    `value` patch named after the token (`Theme.spacing.m`), cabled to every input that uses it, with \
    `source` naming where the token is defined. The person then changes it once, as in the code.
    - Name state after the code. A `@State var expanded` or `useState` boolean is a `switch` named \
    "expanded"; an enum of tabs or modes within one screen is an `optionSwitch`. Give each the starting value the code has.
    - Keep the code's screens as screens. Each destination of a `NavigationStack`, `.sheet`, \
    `.fullScreenCover` or a stack/modal navigator is a screen (`add_view` kind `screen`), built once, \
    and each way between them is an `add_flow`: a `NavigationLink` or `navigation.navigate` is Push, \
    a sheet or modal is Modal, `dismiss()` or `goBack()` is `back: true`, tabs are Instant.
    - Reproduce motion with the code's numbers. `.spring(response:dampingFraction:)` is a `spring` patch \
    with the same `response` and `damping`. Reanimated's `withSpring({stiffness, damping, mass: 1})` is \
    response 2π/√stiffness and damping ratio damping/(2·√stiffness). A timed animation is an `easing` patch.
    - SwiftUI to tango: `VStack`/`HStack` are a `stack` with `axis`, `spacing` and `alignment`; \
    `ZStack` is a `view` with children placed by x and y; `Spacer()` is a clear view whose mode along the \
    stack is Grow; `.frame(maxWidth: .infinity)` is `widthMode` Grow; a view with no frame is Auto; \
    `.padding(.top, n)` is `paddingTop` on the stack around it; `if flag { view }` is that view's \
    `visible` cabled from the flag; `.background(color, in: RoundedRectangle(cornerRadius:))` is `fill` \
    and `cornerRadius`; `.shadow(color:radius:y:)` is `shadowColor`, `shadowRadius`, `shadowOffset`; \
    `Image(systemName:)` is a `symbol` whose height is about 1.25 times the font size; `.secondary` on \
    a light screen is "#3C3C4399" and `.tertiary` "#3C3C434D"; `Button`, `Toggle`, `Slider` and the \
    other system controls are the prebuilt components, never rebuilt from views: `Button` (its \
    `.buttonStyle` is Style: `.borderedProminent` Filled, `.bordered` Gray or Tinted, `.plain` Plain; \
    it has Corner Radius and Weight), `Toggle`, `Slider` (`in:` is Minimum and Maximum), `Stepper` \
    (`in:` and `step:`), `Picker` with `.segmented` is Segmented Control and with `.menu` Menu Button, \
    `TextField` is Text Field, `.searchable` is Search Field, `ProgressView(value:)` is Progress Bar \
    and `ProgressView()` Activity Indicator, `.navigationTitle` is Navigation Bar and with \
    `.navigationBarTitleDisplayMode(.large)` Large Title Bar (its Scroll Offset from the scroll \
    view's Offset; a `ToolbarItem` at the trailing end is its Action), `TabView` is Tab Bar \
    (Floating on for iOS 26), a bottom `.toolbar` is Toolbar; `List` or `Form` is the Form template \
    and each `Section` a List Section template with one List Row per row (`LabeledContent` is Title \
    and Detail, a `Label` is Title and Symbol, a `Toggle` in a row is Accessory Switch, a \
    `NavigationLink` Accessory Chevron, `.swipeActions` is Swipe Actions Row); `.alert` is Alert, \
    `.confirmationDialog` Action Sheet, `.contextMenu` Context Menu, and a `.sheet` with \
    `presentationDetents` that stays on its screen is the Sheet template (Sheet Height is the \
    detent), where a sheet that is a destination of its own is a screen shown with Modal; \
    `VideoPlayer` or an `AVPlayerLayer` is a `video` (its URL in `video`, `player.rate` in `playbackRate`, \
    a seek is a change to `time`); a `Model3D`, a `RealityView` or a SceneKit `SceneView` is a `scene` (each entity an \
    object: a `MeshResource` box, sphere or plane the shape of that name, a `SimpleMaterial` or \
    `PhysicallyBasedMaterial` its `color`, `metalness` and `roughness`; a model file is named in the report, \
    since only the person can add one). Gestures are patches on the view: `.onTapGesture` or `TapGesture` \
    is `tap` (`count` is `taps`), `LongPressGesture` is `longPress` (`minimumDuration` is `duration`), \
    `DragGesture` is `pan` (`value.translation` is `translation`; its `minimumDistance` of 10 is the \
    slop a pan already has), `MagnifyGesture` is `pinch` (`magnification` is `scale`), `RotateGesture` \
    is `rotation`, and `.simultaneously(with:)` is what `pan`, `pinch` and `rotation` on one view do \
    without being asked. A `@GestureState` that resets is the gesture's value through a `spring` with \
    Hold on while the gesture is under way. In UIKit each `UI…GestureRecognizer` is the patch of the \
    same name.
    - React Native to tango: a `View` is a `stack` (`flexDirection` is `axis`, `gap` is \
    `spacing`, `alignItems` is `alignment`, `justifyContent` is `distribution`, `flex: 1` is Grow); \
    `position: "absolute"` is `absolute`; `Text` is `text`; `borderRadius` is `cornerRadius`; \
    `Pressable` is an `interaction` patch on the view; `expo-video`'s `VideoView` is a `video`; \
    a react-three-fiber `Canvas` or an expo-gl scene is a `scene` (each `mesh` an object, a \
    `meshStandardMaterial` its `color`, `metalness` and `roughness`); \
    `Switch`, `Alert.alert`, `ActionSheetIOS`, `ActivityIndicator`, `TextInput` and a navigator's \
    header and tab bar are the prebuilt components of those names, as in the SwiftUI list above. \
    React Native Gesture Handler's `Gesture.Tap()` (`numberOfTaps` is `taps`), `LongPress()` \
    (`minDuration` in milliseconds is `duration` in seconds), `Pan()` (`translationX`/`Y` is \
    `translation`, `activeOffsetX` alone is `direction` Horizontal), `Pinch()` and `Rotation()` \
    (radians there, degrees here) are the patches of those names; `Gesture.Simultaneous` of the last \
    three is what they do on one view.
    - Icons, fonts and images in code keep their source. SwiftUI's `Image(systemName:)` is an SF \
    Symbol; `lucide-react-native` / `lucide-react` (`<Heart />`, `<ShoppingCart />`) is `lucide:` \
    with the name in kebab case (`lucide:shopping-cart`), its `strokeWidth` times 200 the view's \
    `fontWeight` and its `size` the view's width and height; `@expo/vector-icons` or \
    `react-native-vector-icons` `MaterialIcons` / `MaterialCommunityIcons` and Jetpack's \
    `Icons.Rounded.Favorite` are `material-rounded:` (or `material:` for Outlined and Filled, \
    `material-sharp:` for Sharp) with the name in snake case, `.fill` for a filled one. An icon from \
    another set (Feather is close to Lucide; Ionicons, FontAwesome, Phosphor) is the nearest Lucide \
    or Material icon: say so to the person. `.font(.custom("Inter", size: 17))`, \
    `fontFamily: "Inter_600SemiBold"` from `@expo-google-fonts` or a `useFonts` map is `fontFamily` \
    "Inter" with the weight in `fontWeight`; `.font(.system(.body, design: .rounded))` is "SF Pro \
    Rounded", `.serif` "New York", `.monospaced` "SF Mono"; `.italic()` or `fontStyle: "italic"` is \
    `italic`. A font the app has not got (a licensed brand font) is the nearest Google family: say \
    which. Images in an asset catalog or `require("./photo.jpg")` are placeholders here: an \
    `unsplashPhoto` with a search for what the picture shows, or, when the person attaches the real \
    file, that file.
    - Check your work against the real thing. Get a picture of the real screen (a simulator screenshot, \
    a preview, a test render) and call `compare_prototype` with its path: it returns the picture and \
    the prototype side by side. Fix what differs and compare again, for each state worth checking \
    (`tap` and `seconds` work as in `view_prototype`).
    - When it matches, call `mark_baseline` with `source` naming the screen. Tell the person briefly \
    what you could only approximate.

    ## Carrying changes back

    - Call `get_changes` with `pictures` true. It lists what differs from the starting point: views \
    changed (each property from and to), added, removed, moved and reordered; patches and cables; and \
    under `motion` every animation whose feel changed, with what it drives, what starts it, and its \
    numbers as SwiftUI, Reanimated and CSS write them.
    - Find each change in the code by its `source` and make it there, in the code's own way. If the \
    value comes from a token or a shared style, either change the token (say how many places that \
    affects) or override it locally, whichever the change calls for; when unsure, ask.
    - A new view is new code beside what its `parent` and `after` name. A view that is gone is removed \
    from the code. New patches describe behavior to write: read them and their cables as a specification.
    - Tell the person what you changed and anything you could not carry over. Then call `mark_baseline` \
    again, so the next `get_changes` starts from here.
    """

    // MARK: Resources & Prompts

    static let resources: [[String: Any]] = [
        ["uri": "tango://documents", "name": "Open Documents", "description": "List of documents open in tango and their active variations.", "mimeType": "application/json"],
        ["uri": "tango://document/front", "name": "Front Document", "description": "Compact JSON of the frontmost prototype in tango.", "mimeType": "application/json"],
        ["uri": "tango://reference/core", "name": "Core Reference", "description": "Core prototype model, layout, operations, and view properties.", "mimeType": "text/markdown"],
        ["uri": "tango://reference/patches", "name": "Patches Reference", "description": "Every built-in and extension patch with its input and output ports.", "mimeType": "text/markdown"],
        ["uri": "tango://reference/components", "name": "Components & Templates", "description": "Prebuilt iOS components, templates, and document components.", "mimeType": "text/markdown"],
        ["uri": "tango://reference/tools", "name": "Design Tools Reference", "description": "Live parameter tuning panels beside the Viewer.", "mimeType": "text/markdown"],
        ["uri": "tango://reference/shaders", "name": "Shaders Reference", "description": "Metal Shading Language guide and recipes.", "mimeType": "text/markdown"],
        ["uri": "tango://reference/scenes", "name": "3D Scenes Reference", "description": "3D Metal scenes, lighting, clouds, and particles.", "mimeType": "text/markdown"],
        ["uri": "tango://reference/assets", "name": "Icons, Fonts & Photos", "description": "SF Symbols, Lucide, Material Symbols, Google Fonts, and Unsplash.", "mimeType": "text/markdown"],
        ["uri": "tango://reference/sketch", "name": "Sketching from Code", "description": "How to map SwiftUI and React Native screens to tango and carry edits back.", "mimeType": "text/markdown"],
    ]

    private func readResource(_ uri: String) -> [String: Any]? {
        if uri == "tango://documents" {
            return ["uri": uri, "mimeType": "application/json", "text": AssistantToolbox.json(["documents": openDocumentList(withComponent: false)])]
        }
        if uri == "tango://document/front" {
            guard let store = documents.front?.store else {
                return ["uri": uri, "mimeType": "application/json", "text": AssistantToolbox.json(["error": "No document is open in tango."])]
            }
            return ["uri": uri, "mimeType": "application/json", "text": AssistantToolbox.json(AssistantToolbox(store: store).describe())]
        }
        if uri.hasPrefix("tango://reference/") {
            let topic = String(uri.dropFirst("tango://reference/".count))
            guard Self.referenceTopics.contains(topic) else { return nil }
            return ["uri": uri, "mimeType": "text/markdown", "text": referenceText(for: documents.front?.store, topics: [topic])]
        }
        return nil
    }

    static let prompts: [[String: Any]] = [
        [
            "name": "sketch_from_code",
            "description": "Build a faithful interactive prototype of a SwiftUI or React Native screen in tango and mark a baseline.",
            "arguments": [["name": "target", "description": "File path or view name to sketch.", "required": true]],
        ],
        [
            "name": "apply_changes",
            "description": "Read what the designer tuned in tango (layout, styling, spring/easing motion) and write the changes back into code.",
            "arguments": [["name": "notes", "description": "Optional notes on what to leave out or watch for.", "required": false]],
        ],
        [
            "name": "ideate_variations",
            "description": "Create multiple live side-by-side design variations in tango's Viewer Deck with mirrored touches.",
            "arguments": [
                ["name": "goal", "description": "What to explore or redesign.", "required": true],
                ["name": "count", "description": "Number of variations (2-4, default 3).", "required": false],
            ],
        ],
        [
            "name": "add_design_tools",
            "description": "Add a live Design Tools tuning panel (sliders, spring/curve editors, graphs) beside the Viewer.",
            "arguments": [["name": "focus", "description": "Which properties or animations to expose for tuning.", "required": false]],
        ],
    ]

    private func getPrompt(_ name: String, arguments: [String: Any]) -> [String: Any]? {
        let promptText: String
        switch name {
        case "sketch_from_code":
            let target = (arguments["target"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "<file or view>"
            promptText = """
            Sketch \(target) in tango so the designer can play with it live. The code stays the source of truth.
            1. Call `get_reference` with `topics: ["core", "sketch"]` (fetch `components`/`patches` as needed).
            2. Read the code for \(target) and its subviews, theme tokens, and models.
            3. Call `get_document`. If no document is open or it already has views, call `new_document` to open a clean canvas.
            4. Build the screen in visible steps with `edit_document`, setting `source` on every view and patch and using `preview: true` to visually verify.
            5. If you have a simulator/preview screenshot, check fidelity with `compare_prototype`.
            6. Call `mark_baseline` with `source` naming the screen.
            """
        case "apply_changes":
            let notes = (arguments["notes"] as? String).flatMap { $0.isEmpty ? nil : " Notes: \($0)" } ?? ""
            promptText = """
            Carry the designer's tango changes back into code.\(notes)
            1. Call `get_changes` with `pictures: true`.
            2. If you haven't read it yet, call `get_reference` with `topics: ["sketch"]`.
            3. Apply every visual, layout, and `motion` (SwiftUI/Reanimated/CSS spring/easing) change in code using each item's `source`.
            4. Summarize what changed file by file, then call `mark_baseline`.
            """
        case "ideate_variations":
            let goal = (arguments["goal"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Explore visual and interaction directions"
            let count = arguments["count"].map { "\($0)" } ?? "3"
            promptText = """
            Explore \(count) genuinely distinct design variations in tango for: \(goal).
            1. Call `get_reference` with `topics: ["core", "components"]` if needed, and `get_document` on the front document (or `new_document` if none is open).
            2. Call `create_variation` \(count) times with descriptive titles naming each direction.
            3. Build each variation using `edit_document(variation: "<id>", operations: [...], preview: true)` so all \(count) appear side-by-side live in tango's mirrored-touch Viewer Deck.
            4. Summarize how the directions differ and what to tap/drag in the Viewer to compare them. Do not call `apply_variation` until the designer picks one.
            """
        case "add_design_tools":
            let focus = (arguments["focus"] as? String).flatMap { $0.isEmpty ? nil : " focusing on \($0)" } ?? ""
            promptText = """
            Add a live Design Tools panel to the open tango prototype\(focus).
            1. Call `get_reference` with `topics: ["tools"]` and `get_document`.
            2. Add 3–6 high-leverage tuning controls (`spring`, `curve`, `slider`, `color`, `picker`, `graph`) via `edit_document` (`add_design_tool`) with designer-friendly labels.
            3. Briefly tell the designer which controls are ready beside the Viewer.
            """
        default:
            return nil
        }
        return [
            "description": Self.prompts.first { $0["name"] as? String == name }?["description"] as? String ?? name,
            "messages": [["role": "user", "content": ["type": "text", "text": promptText]]],
        ]
    }

    private static let documentArgument: [String: Any] = [
        "type": "string",
        "description": "Which open document: an id or name from list_documents. Leave out for the front one.",
    ]

    private static let variationArgument: [String: Any] = [
        "type": "string",
        "description": "Optional variation id from create_variation to read, edit, or preview instead of the main document.",
    ]

    private static let pointSchema: [String: Any] = [
        "type": "object",
        "properties": ["x": ["type": "number"], "y": ["type": "number"]],
        "required": ["x", "y"],
    ]

    private static func tool(
        _ name: String, _ description: String, _ properties: [String: Any] = [:], required: [String] = [],
        readOnly: Bool = false, forDocument: Bool = true, forVariation: Bool = true
    ) -> [String: Any] {
        var all = properties
        if forDocument {
            all["document"] = documentArgument
            if forVariation { all["variation"] = variationArgument }
        }
        return [
            "name": name,
            "description": description,
            "inputSchema": ["type": "object", "properties": all, "required": required],
            "annotations": ["readOnlyHint": readOnly, "openWorldHint": false],
        ]
    }

    // Strict schemas for MCP `tools/list`; `ChatRequest.tools` keeps the base shapes.
    private static let mcpTools: [[String: Any]] = tools.map { tool in
        var copy = tool
        if var schema = copy["inputSchema"] as? [String: Any] {
            schema["additionalProperties"] = false
            copy["inputSchema"] = schema
        }
        return copy
    }

    private static let replayInputs: [String: Any] = [
        "scene": ["type": "string", "description": "Optional name or id of the single top-level scene."],
        "frames": ["type": "integer", "minimum": 1, "maximum": 90, "description": "Replay length, default 32."] as [String: Any],
        "replay": ["type": "string", "enum": ["pan", "RayRoom", "Midnight", "Cloudline"],
                   "description": "Default pan. Named scripts require the corresponding example."] as [String: Any],
    ]

    static let tools: [[String: Any]] = [
        tool(
            "get_reference",
            "How a tango prototype is made, its operations, views, patches, components, shaders, scenes, design tools, and sketching from code. By default returns the concise core guide (~3.5k tokens) + a topic index; pass `topics` (e.g. [\"patches\",\"components\"] or [\"sketch\"] or [\"all\"]) for specific sections.",
            ["topics": [
                "type": "array",
                "items": ["type": "string", "enum": referenceTopics],
                "description": "Which reference sections to return. Omit for concise core + index; pass [\"all\"] for everything.",
            ]],
            readOnly: true, forVariation: false
        ),
        tool(
            "list_documents",
            "The documents open in tango (plus any active Viewer Deck variations), and which one is in front.",
            readOnly: true, forDocument: false
        ),
        tool(
            "new_document",
            "Create and open a new tango document window (blank or from a gallery example) and bring it to front.",
            [
                "name": ["type": "string", "description": "Optional title for the new document."],
                "device": ["type": "string", "description": "Optional device template such as \"iPhone 18 Pro\" or \"MacBook Pro\"."],
                "from_example": ["type": "string", "description": "Optional gallery example id (e.g. \"card\", \"chat\", \"player\", \"product\")."],
            ],
            forDocument: false
        ),
        tool(
            "get_document",
            "Read a prototype as JSON with short ids: its tree of views with the ports each publishes, the patches and which view each is attached to or kept inside, the cables, what is selected and which view the person has stepped into. A shader view comes with its Metal code, its inputs and, when the code does not compile, the error. Large scenes return an outline. Pass scene for focused inspection.",
            [
                "scene": ["type": "string", "description": "Inspect just this scene view by id or name, with camera diagnostics."],
                "object": ["type": "string", "description": "Within scene, show stored inputs and drivers for one object by name or id."],
                "offset": ["type": "integer", "description": "Start of next scene page, zero based."],
                "full_scenes": ["type": "boolean", "description": "Expand every scene and port in the document."],
            ],
            readOnly: true
        ),
        tool(
            "edit_document",
            "Change the prototype with a batch of operations, applied in order as one undo step. Pass `preview: true` (or `{tap?, view?, seconds?, screen?, frames?}`) to build and see the rendered prototype in one round-trip. Returns created ids, any errors, static warnings (unknown icons/fonts, off-screen views, unconnected patches), and an optional preview image.",
            [
                "operations": [
                    "type": "array", "items": ["type": "object"],
                    "description": "Operations, each an object with an `op`.",
                ],
                "preview": [
                    "description": "Optional: true for a fresh screenshot after editing, or {tap?, view?, seconds?, screen?, frames?}, {scene, review:true} or {scene, shots}.",
                ] as [String: Any],
            ],
            required: ["operations"]
        ),
        tool(
            "view_prototype",
            "See the prototype as the Viewer shows it, shader views included. Starts fresh unless `live: true` is passed (which captures the exact current frame of the designer's running Viewer). Optionally tap coordinates (`tap`) or a named view (`view`), then draw after `seconds`.",
            [
                "scene": ["type": "string", "description": "Scene for shots or review."],
                "review": ["type": "boolean", "description": "With scene, return one contact sheet showing the hero, alternate angle and detail. Omit custom shots."],
                "shots": ["type": "array", "items": ["type": "object"], "description": "Scene inspection plus 1–4 fresh previews, each {yaw?, pitch?, distance?, seconds?, tap?:{x,y}}. Overrides affect only the picture."],
                "tap": pointSchema.merging(["description": "Where to tap, in screen points."]) { $1 },
                "view": ["type": "string", "description": "Tap the center of this view (name, id, or ref), resolved from live layout."],
                "seconds": ["type": "number", "description": "How long to let it run before drawing. Use about 1 after a tap."],
                "screen": ["type": "string", "description": "Start on this screen (its name or id) instead of the first, as if the person had arrived there."],
                "live": ["type": "boolean", "description": "Capture the exact current interactive frame of the designer's running Viewer instead of starting fresh."],
                "frames": ["type": "boolean", "description": "Also return resolved screen-space bounding boxes {id, name, x, y, width, height} of visible views."],
                "size": [
                    "type": "object",
                    "properties": [
                        "width": ["type": "number", "minimum": 1, "maximum": 3000],
                        "height": ["type": "number", "minimum": 1, "maximum": 3000],
                    ],
                    "required": ["width", "height"],
                    "description": "Draw the prototype with its screen at this size (each side 1 to 3000 points), to check that the layout follows the screen. The document keeps its own size. Starts fresh: with `live` it draws a fresh run at this size, not the live Viewer.",
                ] as [String: Any],
            ],
            readOnly: true
        ),
        tool(
            "interact_prototype",
            "Use the prototype with several touches in a row and look at it along the way. Supports both `{x, y}` coordinates and semantic `view` targeting resolved against the live layout at each step. Returns an image for each `look` and one at the end.",
            [
                "steps": [
                    "type": "array",
                    "description": "Each step is {do:\"tap\", at:{x,y} | view}, {do:\"drag\", from:{x,y}, to:{x,y} | view/from_view with by:{x,y} or to_view, seconds?}, {do:\"down\", at:{x,y} | view}, {do:\"move\", to:{x,y}, seconds?} and {do:\"up\"} (add finger:2 for a second finger), {do:\"wait\", seconds}, {do:\"type\", text}, {do:\"press\", key:\"return\"|\"delete\"}, {do:\"pinch\", at:{x,y} | view, scale, rotation?, pan?:{x,y}, seconds?}, {do:\"hover\", at:{x,y} | view} or {do:\"look\"}.",
                    "items": [
                        "type": "object",
                        "properties": [
                            "do": ["type": "string", "enum": ["tap", "drag", "down", "move", "up", "wait", "type", "press", "pinch", "hover", "look"]],
                            "at": pointSchema, "from": pointSchema, "to": pointSchema, "by": pointSchema,
                            "view": ["type": "string"], "from_view": ["type": "string"], "to_view": ["type": "string"],
                            "seconds": ["type": "number"], "text": ["type": "string"],
                            "key": ["type": "string", "enum": ["return", "delete"]],
                            "scale": ["type": "number"], "rotation": ["type": "number"],
                            "finger": ["type": "integer", "enum": [1, 2]], "pan": pointSchema,
                        ],
                        "required": ["do"],
                    ],
                ],
                "screen": ["type": "string", "description": "Start on this screen (its name or id) instead of the first, as if the person had arrived there."],
                "frames": ["type": "boolean", "description": "Also return resolved screen-space bounding boxes of visible views at the end."],
            ],
            required: ["steps"], readOnly: true
        ),
        tool("inspect_prototype", "Read-only. changes returns edited entities in the current scope. render_tree returns resolved screen bounds and repetitions. For either, pass the last cursor as since for a delta. runtime_values reads a patch or view by id or exact name. Isolated previews sample up to three ticks and may still be moving. performance diagnoses CPU costs with a 100 ms soft budget checked between ticks. Startup and individual ticks can exceed it.",
             [
                "mode": ["type": "string", "enum": ["changes", "render_tree", "runtime_values", "performance"]] as [String: Any],
                "baseline_only": ["type": "boolean", "description": "For changes or render_tree, save a cursor without listing entries. If a delta exceeds 500 entries or the byte limit, resync_required means no new cursor. Re-read the document as needed. Omit since and set baseline_only to track future changes only."],
                "since": ["type": "string", "description": "Cursor from this mode, document and editing scope."],
                "patch": ["type": "string", "description": "For runtime_values, a patch or view id from get_document, or a unique name."],
                "port": ["type": "string", "description": "Optional port id for runtime_values."],
                "row": ["type": "integer", "minimum": 0, "maximum": 9999, "description": "Zero-based loop row for runtime_values."] as [String: Any],
                "frames": ["type": "integer", "minimum": 1, "maximum": 60, "description": "Sample count for performance. Default 12."] as [String: Any],
             ], required: ["mode"], readOnly: true),
        tool("profile_scene", "Profile a fresh 1× 3D replay. Returns frame and GPU timings, stage samples, effective settings, memory and rejected counts. Read-only.",
             replayInputs, readOnly: true),
        tool("capture_debug_view", "Return the normal PNG and diagnostic PNG for the same replay index, with legend and fallback reasons. Unavailable views omit their PNG.",
             replayInputs.merging([
                "view": ["type": "string", "enum": SceneDebugMode.allCases.map(\.rawValue)] as [String: Any],
                "frame": ["type": "integer", "minimum": 0, "maximum": 89, "description": "Zero-based, less than frames. Defaults to 24 or the last frame."] as [String: Any],
             ]) { $1 }, required: ["view"], readOnly: true),
        tool("inspect_material", "Inspect effective material inputs, inherited values, package texture dimensions and warnings at the initial pose.",
             ["scene": ["type": "string"], "object": ["type": "string", "description": "Exact object name or id."]],
             required: ["object"], readOnly: true),
        tool("compare_render_quality", "Compare original and requested ray quality on two alternating pairs. Inspect effective settings before interpreting the timing change.",
             replayInputs.merging([
                "quality": ["type": "string", "enum": ["Off", "Reflections", "Interactive", "Full", "Automatic"]] as [String: Any],
             ]) { $1 }, required: ["quality"], readOnly: true),
        tool(
            "create_variation",
            "Create a live side-by-side variation cloned from the document and show it in tango's mirrored-touch Viewer Deck. Edit it by passing the returned `variation` id to edit_document/view_prototype/interact_prototype.",
            ["title": ["type": "string", "description": "Short label shown above this variation in the Viewer Deck, e.g. \"Compact Glass\"."]],
            required: ["title"], forVariation: false
        ),
        tool(
            "apply_variation",
            "Apply a live variation from create_variation onto its parent document as one undo step. This settles on it: every other variation of that document is discarded and its id stops working, so apply only the one the designer picked, and go on editing the document itself.",
            ["variation": ["type": "string", "description": "The variation id returned by create_variation."]],
            required: ["variation"], forDocument: false
        ),
        tool(
            "clear_variations",
            "Remove all MCP-created variations from the document's Viewer Deck.",
            forVariation: false
        ),
        tool(
            "set_window",
            "Arrange the document's window, not the document: switch between IDE mode (outline, patch graph, Canvas, Inspector; either the graph or the Canvas can be hidden) and Agents mode (the built-in chat, with a Canvas or Patches pane beside it), open that pane, and show, hide, dock or float the Viewer. Every argument is optional and what is left out stays as it is; call it with none to read how the window is now. Variations have no window. Pass their document instead. Returns the window's state.",
            [
                "mode": ["type": "string", "enum": ["ide", "agents"], "description": "Which mode the window is in."],
                "pane": ["type": "string", "enum": ["canvas", "patches", "closed"], "description": "Agents mode only: the pane beside the chat."],
                "canvas": ["type": "boolean", "description": "IDE mode only: whether the Canvas shows above the patch graph."],
                "patches": ["type": "boolean", "description": "IDE mode only: whether the patch graph shows. Hiding the Canvas and the graph both leaves the other shown."],
                "viewer": ["type": "boolean", "description": "Whether the Viewer is shown."],
                "viewer_placement": ["type": "string", "enum": ["docked", "floating"], "description": "Whether the Viewer is attached in the window or floats beside it, for the current mode."],
                "tools": ["type": "boolean", "description": "Whether the Viewer shows the design tools."],
            ],
            forVariation: false
        ),
        tool("undo", "Undo the last change to the document, yours or the person's."),
        tool("redo", "Redo the change that was just undone."),
        tool(
            "mark_baseline",
            "Make the document as it is now the starting point of a sketch of existing code. Call it when the screen you built matches the code, and again after you have carried the person's changes back.",
            ["source": ["type": "string", "description": "What was sketched: the file and view, such as \"ProfileScreen.swift, ProfileScreen\"."]]
        ),
        tool(
            "get_changes",
            "What the person changed since the starting point, for writing into code: views changed (each property from and to), added, removed and moved, each with the `source` noted on it; patches and cables; and every animation whose feel changed, with its numbers in SwiftUI's, Reanimated's and CSS's terms.",
            ["pictures": ["type": "boolean", "description": "Also return two images: the starting point, and the sketch now."]],
            readOnly: true
        ),
        tool(
            "compare_prototype",
            "See the prototype beside a picture of the real screen (a simulator screenshot, a preview render), to check a sketch against the code it came from. Returns one image, the picture on the left and the prototype on the right, and how much of it differs.",
            [
                "path": ["type": "string", "description": "A PNG or JPEG file on this Mac."],
                "tap": pointSchema.merging(["description": "Where to tap the prototype first, in screen points."]) { $1 },
                "seconds": ["type": "number", "description": "How long to let the prototype run before drawing."],
                "screen": ["type": "string", "description": "Start on this screen (its name or id) instead of the first."],
            ],
            required: ["path"], readOnly: true
        ),
    ]
}
