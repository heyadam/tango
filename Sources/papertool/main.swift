import AppKit
import PaperEditor
import PaperEngine
import PaperGallery
import PaperLink
import PaperModel
import PaperRender
import SwiftUI

// Command-line companion: re-saves the gallery's example files, exports a document as JSON, and
// renders snapshots of the Viewer or the whole editor window without showing a window.

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

func loadDocument(_ name: String) -> DocumentPackage {
    if let item = Gallery.item(name) {
        do { return try item.load() } catch { fail("Could not open the example \(name): \(error)") }
    }
    switch name {
    case "empty": return DocumentPackage(document: .blank())
    default:
        do {
            return try DocumentPackage(contentsOf: URL(fileURLWithPath: name))
        } catch {
            fail("Could not open \(name): \(error)")
        }
    }
}

/// A store that runs with the extensions installed on this Mac, and knows the ports of
/// those the document only carries a copy of.
func makeStore(_ package: DocumentPackage) -> DocumentStore {
    DocumentStore(package: package, registry: installedExtensions.registry(carrying: package.carried))
}

/// The extensions papertool works with: the app's own, or with `--extensions <folder>`
/// those kept in another folder, which leaves the app's alone.
let installedExtensions: ExtensionStore = {
    guard let index = CommandLine.arguments.firstIndex(of: "--extensions"), index + 1 < CommandLine.arguments.count else { return .shared }
    return ExtensionStore(directory: URL(fileURLWithPath: CommandLine.arguments[index + 1]))
}()

func writePNG(_ bitmap: NSBitmapImageRep, to path: String) {
    guard let data = bitmap.representation(using: .png, properties: [:]) else { fail("Could not encode PNG") }
    do {
        try data.write(to: URL(fileURLWithPath: path))
        print("Wrote \(path)")
    } catch {
        fail("Could not write \(path): \(error)")
    }
}

/// The line `papertool assistant` talks over for a model that is not Claude: the key from
/// the environment, a local server's address from --base-url, or with --account the Codex,
/// Antigravity or OpenCode signed in on this Mac. Nil leaves Claude's own.
func papertoolTransport(for model: AssistantSession.Model, arguments: [String]) -> (() -> AssistantTransport)? {
    guard model.provider != .claude else { return nil }
    // --account answers through the program signed in on this Mac, as Settings can choose:
    // Codex for OpenAI's models, Antigravity for Gemini's, OpenCode for Go's. No key is read.
    if arguments.contains("--account") {
        switch model.provider {
        case .openAI: return { CodexTransport() }
        case .gemini: return { AntigravityTransport() }
        case .openCode: return { OpenCodeTransport() }
        default: fail("--account is for openai: models (Codex), gemini: models (Antigravity) and opencode: models (OpenCode)")
        }
    }
    let environment = ProcessInfo.processInfo.environment
    let key: String? = switch model.provider {
    case .openAI: environment["OPENAI_API_KEY"]
    case .gemini: environment["GEMINI_API_KEY"]
    case .openRouter: environment["OPENROUTER_API_KEY"]
    case .openCode: environment["OPENCODE_API_KEY"]
    default: environment["LOCAL_API_KEY"]
    }
    if model.provider != .local, key == nil {
        let variable = switch model.provider {
        case .openAI: "OPENAI_API_KEY"
        case .openRouter: "OPENROUTER_API_KEY"
        case .openCode: "OPENCODE_API_KEY"
        default: "GEMINI_API_KEY"
        }
        fail("Set \(variable) to use \(model.provider.name)")
    }
    var base: URL?
    if let address = option("--base-url", in: arguments) {
        guard let url = URL(string: address), url.host != nil else { fail("--base-url is not an address: \(address)") }
        base = url
    }
    // Go's catalog says which API each model is spoken to in and whether it sees pictures, so
    // it is fetched first, as the app's Welcome and Settings do. Offline, the one kept from an
    // earlier run is used; with none, the model is asked over Chat Completions.
    if model.provider == .openCode {
        var loaded = false
        let done = DispatchSemaphore(value: 0)
        Task { @MainActor in
            loaded = await GoCatalog.refresh(timeout: 8)
            done.signal()
        }
        while done.wait(timeout: .now()) == .timedOut { spinRunLoop(0.02) }
        if !loaded {
            FileHandle.standardError.write(Data("OpenCode Go's model list could not be loaded and none is kept: \(model.rawValue) is asked over Chat Completions.\n".utf8))
        }
    }
    guard AssistantProvider.chatTransport(for: model, base: base, key: key) != nil else {
        fail("A local model needs --base-url, such as http://localhost:8000/v1")
    }
    return { AssistantProvider.chatTransport(for: model, base: base, key: key, seesPictures: !arguments.contains("--no-pictures"))! }
}

/// A line that writes what passes over it to a file, with the seconds since the run began:
/// every message sent to the model in full (the instructions only by their length, pictures
/// by their count), and every tool it calls with what it passed. `assistant --log <folder>`
/// wraps the lead's line and each agent's, one file each in the order they were made.
final class LoggingTransport: AssistantTransport {
    nonisolated(unsafe) static var made = 0
    static let began = Date()
    private let inner: AssistantTransport
    private let file: FileHandle

    private let previewPrefix: URL?
    private var pictureNumber = 0

    init(_ inner: AssistantTransport, folder: URL, logPreviews: Bool) {
        self.inner = inner
        Self.made += 1
        let url = folder.appendingPathComponent(String(format: "line-%02d.log", Self.made))
        previewPrefix = logPreviews ? url.deletingPathExtension() : nil
        FileManager.default.createFile(atPath: url.path, contents: nil)
        file = (try? FileHandle(forWritingTo: url)) ?? .nullDevice
    }

    private func write(_ text: String) {
        let stamp = String(format: "%7.1f", Date().timeIntervalSince(Self.began))
        file.write(Data("\(stamp)  \(text)\n".utf8))
    }

    private static func json(_ value: Any) -> String {
        guard JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys]) else { return "\(value)" }
        return String(decoding: data, as: UTF8.self)
    }

    var onMessage: (([String: Any]) -> Void)? {
        get { inner.onMessage }
        set {
            inner.onMessage = newValue.map { handler in
                { [weak self] message in
                    switch message["type"] as? String {
                    case "tool_call":
                        self?.write("<- tool_call \(message["name"] as? String ?? "?") \(Self.json(message["input"] ?? [:]))")
                    case "usage":
                        let counts = message.filter { ["input", "output", "cached", "used"].contains($0.key) }
                        self?.write("<- usage \(Self.json(counts))")
                    case "done": self?.write("<- done")
                    case "error": self?.write("<- error \(message["message"] as? String ?? "")")
                    default: break
                    }
                    handler(message)
                }
            }
        }
    }

    var onClose: ((String?) -> Void)? {
        get { inner.onClose }
        set { inner.onClose = newValue }
    }

    func start(progress: @escaping (String) -> Void) async throws {
        write("started")
        try await inner.start(progress: progress)
    }

    func send(_ message: [String: Any]) {
        let images = (message["images"] as? [Any])?.count ?? 0
        let pictures = images > 0 ? " [\(images) picture\(images == 1 ? "" : "s")]" : ""
        switch message["type"] as? String {
        case "start":
            let tools = (message["tools"] as? [[String: Any]])?.compactMap { $0["name"] as? String } ?? []
            write("-> start: model \(message["model"] ?? "default"), effort \(message["effort"] ?? "default"), instructions \((message["systemPrompt"] as? String)?.count ?? 0) characters, tools \(tools.joined(separator: ", "))")
        case "user":
            write("-> user\(pictures):\n\(message["text"] as? String ?? "")")
        case "tool_result":
            if let prefix = previewPrefix {
                for encoded in message["images"] as? [String] ?? [] {
                    guard let data = Data(base64Encoded: encoded) else { continue }
                    pictureNumber += 1
                    let suffix = AssistantToolResult.mediaType(for: data) == "image/png" ? "png" : "jpg"
                    let path = prefix.lastPathComponent + "-preview-\(pictureNumber).\(suffix)"
                    do {
                        try data.write(to: prefix.deletingLastPathComponent().appendingPathComponent(path), options: .atomic)
                    } catch { write("Could not save preview: \(error.localizedDescription)") }
                }
            }
            let text = message["text"] as? String ?? ""
            write("-> tool_result \(message["id"] ?? "")\(pictures): \(text.count > 600 ? String(text.prefix(600)) + " …(\(text.count) characters)" : text)")
        default:
            write("-> \(message["type"] ?? "?")")
        }
        inner.send(message)
    }

    func stop() { inner.stop() }

    func warm(systemPrompt: String, agents: Bool, questions: Bool) -> Task<Void, Never>? {
        inner.warm(systemPrompt: systemPrompt, agents: agents, questions: questions)
    }
}

/// The Mac's side of Design from iPhone for `papertool link --design`, in place of a
/// window: a document, its chats and the relay that shows a player the chat and does what
/// it asks. A new prototype the player asks for takes the document's place.
final class LinkDesignSide {
    let link: DeviceLink
    private(set) var model: AssistantSession.Model
    let makeTransport: (() -> AssistantTransport)?
    private var store = DocumentStore()
    private var chats: AssistantChats?
    private var relay: PhoneDesignRelay?
    private var prototype = ""
    private var name = ""
    private var opened = 0
    /// What was last sent: the document's revision, and whether a player was there for it.
    private var sent: (revision: Int, hadPhone: Bool)?
    private var printed = 0

    init(link: DeviceLink, model: AssistantSession.Model, makeTransport: (() -> AssistantTransport)?) {
        self.link = link
        self.model = model
        self.makeTransport = makeTransport
        let rehearsed = makeTransport != nil
        let offered: [AssistantSession.Model] = rehearsed ? [.standard, .opus, .sonnet] : PhoneDesignRelay.offeredModels()
        link.offersModels = { PhoneDesignRelay.offered(offered, starting: model) }
        link.makesPrototype = { [weak self] prompt, picture, named, answer in
            guard let self else { return answer("papertool is gone.", nil) }
            if let named {
                guard let chosen = offered.first(where: { $0.id == named }) else { return answer("That model is not offered on the Mac now.", nil) }
                self.model = chosen
            }
            var references: [AssistantReference] = []
            if let picture {
                guard let media = AssistantMediaLoader.picture(data: picture, name: "Photo from iPhone") else {
                    return answer("The picture could not be read on the Mac.", nil)
                }
                references = [AssistantReference(.media(media))]
            }
            self.open(DocumentPackage(document: .blank()), name: "Untitled")
            print("A new prototype was asked for: \(prompt)\(picture == nil ? "" : " (with a photo)")\(named.map { " [\($0)]" } ?? "")")
            if let session = self.chats?.current { Task { await session.send(prompt, references: references) } }
            answer(nil, self.prototype)
        }
    }

    /// Makes `package` the document that is sent and designed, under an id of its own.
    func open(_ package: DocumentPackage, name: String) {
        relay?.stop()
        if !prototype.isEmpty { link.design(for: prototype, with: nil) }
        opened += 1
        prototype = opened == 1 ? "papertool" : "papertool-\(opened)"
        self.name = name
        store = makeStore(package)
        store.undoManager = UndoManager()
        let chats = AssistantChats(store: store, model: model, makeTransport: makeTransport)
        self.chats = chats
        // Rehearsed, the menu is the same on every Mac and asks no keychain for keys.
        let rehearsed = makeTransport != nil
        let relay = PhoneDesignRelay(
            chats: chats, prototype: prototype,
            models: { rehearsed ? [.standard, .opus, .sonnet] : PhoneDesignRelay.offeredModels() }
        ) { [weak link] in link?.publish(chat: $0) }
        self.relay = relay
        link.design(for: prototype) { [weak relay] request, picture, phone in
            guard let relay else { return "That prototype is no longer open." }
            print("\(phone) asks: \(request.kind.rawValue)\(request.text.map { " “\($0)”" } ?? "")\(picture == nil ? "" : " (with a photo)")")
            return relay.handle(request, picture: picture, from: phone)
        }
        relay.start()
        sent = nil
        printed = 0
    }

    /// Sends the document if it changed, or a player just connected, and prints what was
    /// said since the last time.
    func tick() {
        let hasPhone = !link.phones.isEmpty
        if hasPhone, sent?.revision != store.documentRevision || sent?.hadPhone != true {
            var package = store.package
            package.document = store.runtimeDocument
            link.publish(.init(prototype: prototype, name: name, package: package))
        }
        sent = (store.documentRevision, hasPhone)
        guard let session = chats?.current else { return }
        // The last entry is held back while it may still be growing.
        let settled = session.isWorking ? max(session.entries.count - 1, 0) : session.entries.count
        while printed < settled {
            let entry = session.entries[printed]
            print("[\(entry.kind)] \(entry.text)")
            printed += 1
        }
    }
}

func option(_ name: String, in arguments: [String]) -> String? {
    guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
    return arguments[index + 1]
}

func spinRunLoop(_ seconds: Double) {
    RunLoop.main.run(until: Date().addingTimeInterval(seconds))
}

let arguments = Array(CommandLine.arguments.dropFirst())
guard let command = arguments.first else {
    fail("""
    usage:
      papertool snapshot-ios <tango-ios commit SHA>
      papertool examples [<directory>]   (opens and re-saves each gallery file in Sources/PaperGallery/Examples)
      papertool sample-video <out.mov>
      papertool json <document>
      papertool arrange <document> [<out.tango>] [--layout builtin|elk] [--scope level|cabled|free] [--tidy] [--elk key=value]… [--picture out.png [--level view]]   (lays the patches out again and counts crossings; no --layout counts them as they are)
      papertool link <document> [--port n] [--edit "<text>"] [--design [--rehearse [ask] | --model <model>]]
      papertool profile <RayRoom|Midnight|Cloudline|document> [--compare shadows|rays|clouds|hud|counters] [--out report.json] [--capture folder --view mode] [--help]
      papertool viewer <document> <out.png> [--tap x,y] [--seconds t]
      papertool frames <document> <out-dir> [--tap x,y] [--seconds t] [--every n]   (the web player's frames, one a tick, with assets, manifest.json and the Mac's stills)
      papertool record <document> <out.mov> [--tap x,y] [--seconds t] [--no-touches]
      papertool share <document> <out.html> [--title "…"] [--note "…"] [--no-prototype]   (the prototype as one web page that runs in any browser, as File > Share as HTML… writes it)
      papertool record <document> out.mov --replay '<steps as JSON>'
      papertool editor <document> out.png --assistant "<request>" [--chat "<earlier chat>"] [--attach picture-or-video,…] [--queue "<request>"] [--agents]
      papertool assistant <document> "<request>" [--out result.tango] [--model fable|opus|sonnet|haiku|openai:<id>|gemini:<id>|openrouter:<id>|opencode:<id>|local:<id>] [--account] [--effort low|medium|high|xhigh|max] [--fast] [--agents] [--variations n] [--attach picture-or-video,…] [--log folder [--log-previews]]
      papertool editor <document> <out.png> [--width w] [--height h] [--appearance light|dark] [--select-layer name] [--select-patch name] [--canvas] [--agent-mode] [--agent-pane canvas|patches|inspector] [--agent-sidebar viewer|inspector|views] [--viewer-docked|--viewer-floating] [--shader-code] [--quick-prompt] [--tools tools.png]
      papertool preview --list
      papertool preview <out-dir> [scene…] [--appearance dark|light|both] [--scale 1|2] [--files path1,path2,…]
      papertool extension validate <folder> | install <folder> | list | uninstall <id>
      papertool redline <pictures of the real thing> <out folder> [case…] | redline --cases | redline --motions
      papertool redline-motion <recordings of the real thing> <out folder> [case…] [--dark]
    <document> is a .tango path, "empty", or a gallery id: \(Gallery.items.map(\.id).joined(separator: ", "))
    """)
}

switch command {
case "snapshot-ios":
    guard arguments.count == 2, arguments[1].count == 40, arguments[1].allSatisfy(\.isHexDigit) else {
        fail("Supply a full commit SHA from https://github.com/heyadam/tango-ios.")
    }
    do { try refreshIOSSnapshot(commit: arguments[1].lowercased()) }
    catch { fail("Could not refresh the iOS snapshot: \(error)") }

case "examples":
    // The examples are made in Tango and saved as files. This opens each one and saves it back,
    // as the app would: upgraded to the current version and normalized. Run it after a change
    // to the document format.
    // By default the repository's own examples, wherever this is run from: this file is
    // Sources/papertool/main.swift.
    let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    let directory = arguments.count >= 2 && !arguments[1].hasPrefix("--")
        ? URL(fileURLWithPath: arguments[1])
        : sources.appendingPathComponent("PaperGallery/Examples")
    var problems = 0
    for item in Gallery.items {
        let url = directory.appendingPathComponent("\(item.fileName).\(DocumentPackage.fileExtension)")
        do {
            let package = try DocumentPackage(contentsOf: url)
            try package.write(to: url)
            print("Saved \(url.path)")
        } catch {
            print("Could not open or save \(url.path): \(error)")
            problems += 1
        }
    }
    let expected = Set(Gallery.items.map { "\($0.fileName).\(DocumentPackage.fileExtension)" })
    let existing = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
    for url in existing where url.pathExtension == DocumentPackage.fileExtension && !expected.contains(url.lastPathComponent) {
        print("Not in the gallery (Gallery.items): \(url.lastPathComponent)")
    }
    if problems > 0 { exit(1) }

case "sample-video":
    // The clip the Video Scrubbing pattern plays, kept in its file: Sources/PaperGallery/Examples/VideoScrubbing.tango/assets/Sunset.mov.
    guard arguments.count >= 2 else { fail("sample-video needs an output path") }
    let url = URL(fileURLWithPath: arguments[1])
    Task { @MainActor in
        do {
            try await SampleVideo.write(to: url)
            print("Wrote \(url.path)")
            exit(0)
        } catch {
            fail("Could not write \(url.path): \(error)")
        }
    }
    RunLoop.main.run()

case "extension":
    extensionCommand(Array(arguments.dropFirst()))

case "redline":
    // The shelf against real SwiftUI: `Reference/run.sh` takes the pictures and calls this.
    if arguments.dropFirst().first == "--cases" {
        print(ReferenceCase.all.map(\.id).joined(separator: "\n"))
        break
    }
    if arguments.dropFirst().first == "--motions" {
        print(ReferenceMotion.all.map(\.id).joined(separator: "\n"))
        break
    }
    guard arguments.count >= 3 else { fail("redline needs the folder of pictures and a folder to write to") }
    do {
        let out = URL(fileURLWithPath: arguments[2])
        let cases = arguments.dropFirst(3).filter { $0 != "--dark" }
        print(try Redline.run(shots: URL(fileURLWithPath: arguments[1]), out: out, only: Set(cases), dark: arguments.contains("--dark")))
        print("\nWrote \(out.appendingPathComponent("report.md").path)")
    } catch {
        fail("Could not compare: \(error)")
    }

case "redline-motion":
    // The shelf's motion against real SwiftUI: `REFERENCE_MOTION=1 Reference/run.sh` records
    // the simulator and calls this.
    guard arguments.count >= 3 else { fail("redline-motion needs the folder of recordings and a folder to write to") }
    _ = NSApplication.shared
    do {
        let out = URL(fileURLWithPath: arguments[2])
        let cases = arguments.dropFirst(3).filter { $0 != "--dark" }
        print(try Redline.runMotion(videos: URL(fileURLWithPath: arguments[1]), out: out, only: Set(cases), dark: arguments.contains("--dark")))
        print("\nWrote \(out.appendingPathComponent("report.md").path)")
    } catch {
        fail("Could not compare: \(error)")
    }

case "glassfit":
    // Fits the glass shader's inputs to iOS 26's glass: `Reference/run.sh glass-checker
    // glass-stripes glass-circle` takes the pictures. Give each input to fit as
    // name=start:step (tint is tintLevel and tintAlpha); the rest keep the shader's own.
    guard arguments.count >= 3 else { fail("glassfit needs the folder of pictures and inputs, as blur=30:4") }
    _ = NSApplication.shared
    let shots = URL(fileURLWithPath: arguments[1])
    var values: [String: Double] = [:], steps: [String: Double] = [:]
    let darkFit = arguments.contains("--dark")
    for spec in arguments.dropFirst(2) where spec != "--dark" {
        let parts = spec.split(separator: "="), numbers = parts.count == 2 ? parts[1].split(separator: ":").compactMap { Double($0) } : []
        guard numbers.count == 2 else { fail("\(spec) is not name=start:step") }
        values[String(parts[0])] = numbers[0]; steps[String(parts[0])] = numbers[1]
    }
    func inputs(_ values: [String: Double]) -> [String: Value] {
        var made: [String: Value] = [:]
        for (name, value) in values where name != "tintLevel" && name != "tintAlpha" { made[name] = .number(value) }
        if values["tintLevel"] != nil || values["tintAlpha"] != nil {
            let start = darkFit ? SystemStyle.glassTint.dark : SystemStyle.glassTint.light
            made["tint"] = .color(ColorValue(red: values["tintLevel"] ?? start.red, green: values["tintLevel"] ?? start.green, blue: values["tintLevel"] ?? start.blue, alpha: values["tintAlpha"] ?? start.alpha))
        }
        return made
    }
    func error(_ values: [String: Double]) -> Double { Redline.glassError(shots: shots, inputs: inputs(values), dark: darkFit) ?? .infinity }
    var best = error(values)
    print(String(format: "start %.2f", best))
    for _ in 0..<6 {
        var moved = false
        for name in values.keys.sorted() {
            for direction in [1.0, -1.0] {
                while true {
                    var trial = values
                    trial[name]! += direction * steps[name]!
                    let score = error(trial)
                    guard score < best - 0.005 else { break }
                    best = score; values = trial; moved = true
                }
            }
        }
        print(String(format: "%.2f  ", best) + values.keys.sorted().map { String(format: "%@=%.3f", $0, values[$0]!) }.joined(separator: " "))
        if !moved { for name in steps.keys { steps[name]! /= 2 } }
    }

case "link":
    // Sends a document to a player, as the app's Play on iPhone does, on this Mac only:
    // nothing is advertised, and the player is told where to connect.
    guard arguments.count >= 2 else { fail("link needs a document") }
    setvbuf(stdout, nil, _IOLBF, 0)
    var port: UInt16 = 47900
    var edits: String?
    var index = 2
    while index < arguments.count {
        if arguments[index] == "--port", index + 1 < arguments.count { port = UInt16(arguments[index + 1]) ?? port; index += 1 }
        if arguments[index] == "--edit", index + 1 < arguments.count { edits = arguments[index + 1]; index += 1 }
        index += 1
    }
    var package = loadDocument(arguments[1])
    let link = DeviceLink(keys: MemoryLinkKeyStore(), advertises: false, port: port)
    // `--design` also takes what the player asks of the assistant (Design from iPhone), as
    // a window of the app would: the document is edited here and sent as it changes.
    var design: LinkDesignSide?
    if arguments.contains("--design") {
        _ = NSApplication.shared
        var chosen = AssistantSession.Model.standard
        if let name = option("--model", in: arguments) {
            guard let model = AssistantSession.Model(named: name) else { fail("No model is called \(name)") }
            chosen = model
        }
        var makeTransport = papertoolTransport(for: chosen, arguments: arguments)
        // `--rehearse` answers with no model: each request adds a line of text that says
        // what was asked. `--rehearse ask` asks a question first.
        if arguments.contains("--rehearse") {
            #if DEBUG
            let config = RehearsedTransport.Config(asksOnNextTurn: option("--rehearse", in: arguments) == "ask", answersEveryTurn: true)
            makeTransport = { RehearsedTransport(config: config) }
            #else
            fail("--rehearse needs a debug build of papertool")
            #endif
        }
        link.allowsDesign = true
        design = LinkDesignSide(link: link, model: chosen, makeTransport: makeTransport)
        design?.open(package, name: arguments[1])
    }
    link.isEnabled = true
    spinRunLoop(0.3)
    guard case .listening = link.state, let key = link.key else { fail("Could not listen on port \(port): \(link.state)") }
    print("Listening. Start the player with:  -linkkey \(key.text) -linkhost 127.0.0.1:\(port)")
    var shown: Int?
    var edited = false
    var sent = false
    while true {
        spinRunLoop(0.1)
        if let design {
            // The document is the assistant's to change: sent whenever it has.
            design.tick()
            if let phone = link.phones.first, phone.shows != shown {
                shown = phone.shows
                print("\(phone.name) shows revision \(shown ?? 0)\(phone.notice.map { " (\($0))" } ?? "")")
            }
            if link.phones.isEmpty { shown = nil }
            continue
        }
        // A phone that connects gets the document; `publish` does nothing until one has.
        if !link.phones.isEmpty, !sent {
            sent = true
            link.publish(.init(prototype: "papertool", name: arguments[1], package: package))
        }
        if let phone = link.phones.first, phone.shows != shown {
            shown = phone.shows
            print("\(phone.name) shows revision \(shown ?? 0)\(phone.notice.map { " (\($0))" } ?? "")")
            // `--edit <text>` retypes the first text view three seconds later, to see an edit arrive.
            if let edits, !edited {
                edited = true
                spinRunLoop(3)
                func firstText(in layer: Layer) -> LayerID? {
                    if layer.kind == .text { return layer.id }
                    for child in layer.children { if let found = firstText(in: child) { return found } }
                    return nil
                }
                if let id = firstText(in: package.document.screen) {
                    package.document.screen.update(id) { $0.set(.text, .text(edits)) }
                    link.publish(.init(prototype: "papertool", name: arguments[1], package: package))
                }
            }
        }
        if link.phones.isEmpty {
            shown = nil
            sent = false
        }
    }

case "arrange":
    // Lays a document's patches out again with one of the engines and counts what can be
    // counted about the result, level by level: how the layouts agents get are compared.
    // Every patch that is not a view counts as new, as if an agent had just added it, and
    // `--scope` is how much else moves, through the same code an agent's edit runs:
    // `level` (the default) lays every level out afresh, `cabled` moves the views' patches
    // cabled to the new ones too (what ships), `free` leaves every view's patch where it is.
    // The document's comments keep their patches, so with `cabled` or `free` a new patch in
    // a comment that also holds a view's patch stays where it is, as the comment does.
    // `--tidy` is the Tidy command instead, on every level.
    guard arguments.count >= 2 else { fail("arrange needs a document") }
    let store = makeStore(loadDocument(arguments[1]))
    for (index, argument) in arguments.enumerated() where argument == "--elk" && index + 1 < arguments.count {
        let pair = arguments[index + 1].split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        guard pair.count == 2 else { fail("--elk takes key=value") }
        PatchArranger.elkOptions[pair[0]] = pair[1].isEmpty ? nil : pair[1]
    }
    var seconds = 0.0
    let tidy = arguments.contains("--tidy")
    if option("--layout", in: arguments) != nil || tidy {
        let name = option("--layout", in: arguments) ?? PatchArranger.current.rawValue
        guard let arranger = PatchArranger(rawValue: name) else { fail("--layout is builtin or elk") }
        let scope: PatchLayoutScope
        switch option("--scope", in: arguments) ?? "level" {
        case "level": scope = .wholeLevel
        case "cabled": scope = .cabledViews
        case "free": scope = .newPatches
        default: fail("--scope is level, cabled or free")
        }
        let ids = Set(store.document.graph.nodes.filter { scope == .wholeLevel || $0.kind != PatchKind.view }.map(\.id))
        func arrange() {
            if tidy {
                for level in store.patchLevels { store.tidyPatches(inLevel: level, with: arranger) }
            } else {
                // The document's comments are its own, so they keep their patches.
                store.arrangeAdded(ids, scope: scope, with: arranger, commentsHoldAdded: true)
            }
        }
        let start = ContinuousClock.now
        arrange()
        seconds = (ContinuousClock.now - start) / .seconds(1)
        // Again, to time it warm: the first layout pays for ELK's start.
        for _ in 1..<max(option("--times", in: arguments).flatMap(Int.init) ?? 1, 1) {
            let again = ContinuousClock.now
            arrange()
            seconds = (ContinuousClock.now - again) / .seconds(1)
        }
        if arranger == .elk, let error = PatchArranger.elkReport.error { print("ELK failed, builtin used: \(error)") }
    }
    var total = PatchLayoutMetrics()
    func row(_ name: String, _ m: PatchLayoutMetrics) {
        let cells = [m.patches, m.cables, m.crossings, m.throughPatches, m.overlaps, m.backward, m.cableLength.whole, m.width.whole, m.height.whole, m.offGrid]
        print(name.padding(toLength: 22, withPad: " ", startingAt: 0) + cells.map { String($0).padding(toLength: 9, withPad: " ", startingAt: 0) }.joined())
    }
    print("level".padding(toLength: 22, withPad: " ", startingAt: 0)
        + ["patches", "cables", "cross", "through", "overlap", "backward", "length", "width", "height", "offgrid"]
            .map { $0.padding(toLength: 9, withPad: " ", startingAt: 0) }.joined())
    for level in store.patchLevels {
        let metrics = store.patchLayoutMetrics(inLevel: level)
        guard metrics.patches > 0 else { continue }
        row(level.flatMap { store.document.layer($0)?.name } ?? "(screen)", metrics)
        total = total + metrics
    }
    row("total", total)
    if option("--layout", in: arguments) != nil || tidy {
        let report = PatchArranger.elkReport
        print(String(format: "arranged in %.1f ms (ELK load %.1f ms, last layout %.1f ms)", seconds * 1000, report.load * 1000, report.last * 1000))
    }
    // The screen's level drawn plainly, all of it: patches as boxes, cables as they curve.
    if let picture = option("--picture", in: arguments) {
        let level = option("--level", in: arguments).flatMap { name in store.document.screen.flattened.first { $0.name == name }?.id }
        guard let bitmap = store.patchLayoutPicture(inLevel: level) else { fail("Nothing to draw") }
        writePNG(bitmap, to: picture)
    }
    if arguments.count >= 3, !arguments[2].hasPrefix("--") {
        do { try store.package.write(to: URL(fileURLWithPath: arguments[2])) } catch { fail("Could not write \(arguments[2]): \(error)") }
        print("Wrote \(arguments[2])")
    }

case "share":
    // The page File > Share as HTML… writes (docs/web-player.md): the prototype running in any
    // browser, the engine and player inline. Needs the web player built (scripts/build-web.sh).
    guard arguments.count >= 3 else { fail("share needs a document and an output path") }
    _ = NSApplication.shared
    let package = loadDocument(arguments[1])
    let out = URL(fileURLWithPath: arguments[2])
    let title = option("--title", in: arguments)
        ?? Gallery.item(arguments[1])?.title
        ?? (arguments[1] == "empty" ? "Prototype" : URL(fileURLWithPath: arguments[1]).deletingPathExtension().lastPathComponent)
    let options = ShareBundle.Options(
        title: title, note: option("--note", in: arguments) ?? "", includesPrototype: !arguments.contains("--no-prototype")
    )
    Task { @MainActor in
        do {
            let runtime = try WebRuntime.bundled()
            let started = Date()
            // The whole document from its first screen, as File > Share as HTML… shares it.
            let bundle = try await ShareBundle.make(
                package: package, registry: installedExtensions.registry(carrying: package.carried), options: options,
                progress: { print($0) }
            )
            // Written a megabyte at a time; refused past SharePage.largestBytes.
            let size = try SharePage.write(bundle, runtime: runtime, to: out)
            func megabytes(_ count: Int) -> String { String(format: "%.2f MB", Double(count) / 1_048_576) }
            let assets = bundle.assets.values.reduce(0) { $0 + $1.data.count }
            print("Wrote \(out.path): \(megabytes(size)) in \(String(format: "%.1f", Date().timeIntervalSince(started))) s")
            print("  engine \(megabytes(runtime.engineBlock.utf8.count)) (gzip, base64), player \(megabytes(runtime.player.utf8.count)), poster \(bundle.poster.map { megabytes($0.count) } ?? "none")")
            print("  assets \(bundle.assets.count) (\(megabytes(assets)) before base64), shaders \(bundle.shaders.count) (\(bundle.shaderProblems.count) views with problems), symbols \(bundle.symbols.count), prototype \(bundle.prototype.map { megabytes($0.count) } ?? "left out")")
            if let warning = SharePage.sizeWarning(bytes: size, prototypeBytes: SharePage.prototypeBytes(of: bundle)) { print("  warning: \(warning)") }
            for (name, text) in bundle.catalogs.sorted(by: { $0.key < $1.key }) { print("  catalog \(name): \(megabytes(text.utf8.count))") }
            for note in bundle.unsupported { print("  note: \(note)") }
            exit(0)
        } catch let error as DocumentPackage.ArchiveError {
            // The prototype file, not the page: the page can be written without it.
            fail("Could not share \(arguments[1]): \(error.localizedDescription) Pass --no-prototype to share the page without the prototype file.")
        } catch {
            fail("Could not share \(arguments[1]): \(error.localizedDescription)\((error as? LocalizedError)?.recoverySuggestion.map { " " + $0 } ?? "")")
        }
    }
    RunLoop.main.run()

case "json":
    guard arguments.count >= 2 else { fail("json needs a document") }
    do {
        let data = try loadDocument(arguments[1]).document.encoded()
        FileHandle.standardOutput.write(data)
        print("")
    } catch {
        fail("Could not encode: \(error)")
    }

case "reference":
    // What agents are told: every view type and property, every patch with its port ids,
    // every shelf component, icons and fonts. Port ids here are the ones `Builder.connect` takes.
    print(AssistantPrompt.reference(registry: .standard, components: []))

case "profile":
    if arguments.contains("--help") { print(SceneProfile.usage); break }
    _ = NSApplication.shared
    let profile = SceneProfile(Array(arguments.dropFirst()))
    Task { @MainActor in
        do { try await profile.run(); exit(0) }
        catch { fail("Profile failed. \(error.localizedDescription)") }
    }
    RunLoop.main.run()

case "viewer":
    guard arguments.count >= 3 else { fail("viewer needs a document and an output path") }
    _ = NSApplication.shared
    let package = loadDocument(arguments[1])
    var tap: Point2?
    if let text = option("--tap", in: arguments) {
        let parts = text.split(separator: ",").compactMap { Double($0) }
        guard parts.count == 2 else { fail("--tap expects x,y") }
        tap = Point2(x: parts[0], y: parts[1])
    }
    let seconds = option("--seconds", in: arguments).flatMap(Double.init) ?? 0
    guard let bitmap = ViewerSnapshot.bitmap(
        of: package.document, assets: package.assets, registry: installedExtensions.registry(carrying: package.carried), tap: tap, seconds: seconds, margin: 16, scale: 2
    ) else { fail("Could not create bitmap") }
    writePNG(bitmap, to: arguments[2])

case "frames":
    // The frames the web player's renderer reads (Web/FRAME_FORMAT.md), one a tick, with the
    // assets they name and a picture from the Mac to compare: the renderer's fixture.
    guard arguments.count >= 3 else { fail("frames needs a document and an output folder") }
    _ = NSApplication.shared
    let package = loadDocument(arguments[1])
    let folder = URL(fileURLWithPath: arguments[2])
    var tap: Point2?
    if let text = option("--tap", in: arguments) {
        let parts = text.split(separator: ",").compactMap { Double($0) }
        guard parts.count == 2 else { fail("--tap expects x,y") }
        tap = Point2(x: parts[0], y: parts[1])
    }
    let seconds = option("--seconds", in: arguments).flatMap(Double.init) ?? 0
    let every = max(option("--every", in: arguments).flatMap(Double.init)?.whole ?? 1, 1)
    let registry = installedExtensions.registry(carrying: package.carried)
    // The document as the Viewer runs it (`ViewerSnapshot`): normalized, published ports settled.
    var document = package.document
    document.normalize(measure: registry.with(components: document.components).height)
    registry.settlePublished(in: &document)
    FontBook.register(assets: package.assets)
    let runtime = Runtime(document: document, registry: registry)
    let encoder = FrameEncoder()
    do {
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("assets"), withIntermediateDirectories: true)
    } catch { fail("Could not make \(folder.path): \(error)") }

    var frameFiles: [String] = []
    var shaderSources: [String] = []
    var bytesWritten = 0
    var tick = 0
    func collectShaders(_ layer: ResolvedLayer) {
        if let source = layer.shader?.source, !shaderSources.contains(source) { shaderSources.append(source) }
        layer.children.forEach(collectShaders)
    }
    // Every n-th tick is written, and always the last. Only those are encoded: the encoder
    // counts on the renderer having seen every frame it made (the strings each adds).
    func step(last: Bool = false) {
        runtime.tick(dt: ViewerSnapshot.frameLength)
        let resolved = runtime.resolved
        collectShaders(resolved)
        defer { tick += 1 }
        guard tick % every == 0 || last else { return }
        let bytes = encoder.encode(resolved, wantsFrame: runtime.needsAnotherFrame)
        let name = String(format: "frame-%04d.bin", frameFiles.count)
        do { try Data(bytes).write(to: folder.appendingPathComponent(name)) } catch { fail("Could not write \(name): \(error)") }
        frameFiles.append(name)
        bytesWritten += bytes.count
    }
    // As `ViewerSnapshot` runs it: a first frame, then the tap and the wait a frame at a time.
    var steps: [ViewerSnapshot.Step] = []
    if let tap { steps.append(.tap(tap)) }
    steps += [.wait(seconds), .look]
    let ticks = ViewerSnapshot.beats(for: steps).reduce(0) { total, beat in
        if case let .frame(frame) = beat { return total + frame.ticks }
        return total
    }
    var done = 0
    step(last: ticks == 0)
    for beat in ViewerSnapshot.beats(for: steps) {
        guard case let .frame(frame) = beat else { continue }
        for event in frame.events { runtime.send(event) }
        for _ in 0..<frame.ticks {
            done += 1
            step(last: done == ticks)
        }
    }
    for (name, data) in package.assets {
        let url = folder.appendingPathComponent("assets").appendingPathComponent(name)
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        } catch { fail("Could not write the asset \(name): \(error)") }
    }
    // The Mac's pictures of the first frame and of the last, at twice the screen's size.
    var stills: [String: String] = [:]
    let pictures: [(frame: String, tap: Point2?, seconds: Double)] = frameFiles.count > 1
        ? [(frameFiles[0], nil, 0), (frameFiles[frameFiles.count - 1], tap, seconds)]
        : [(frameFiles[0], nil, 0)]
    for picture in pictures {
        guard let bitmap = ViewerSnapshot.bitmap(
            of: package.document, assets: package.assets, registry: registry, tap: picture.tap, seconds: picture.seconds, scale: 2
        ) else { fail("Could not create bitmap") }
        let still = picture.frame.replacingOccurrences(of: ".bin", with: ".png")
        writePNG(bitmap, to: folder.appendingPathComponent(still).path)
        stills[picture.frame] = still
    }
    let screen = runtime.resolved.size
    let manifest: [String: Any] = [
        "width": screen.width.clampedFinite, "height": screen.height.clampedFinite,
        "frames": frameFiles, "secondsPerFrame": ViewerSnapshot.frameLength * Double(every),
        "assets": package.assets.keys.sorted(),
        "shaders": shaderSources.map { ["source": $0] },
        "stills": stills, "stillScale": 2,
    ]
    do {
        let data = try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: folder.appendingPathComponent("manifest.json"))
    } catch { fail("Could not write manifest.json: \(error)") }
    print("Wrote \(frameFiles.count) frames (\(bytesWritten / max(frameFiles.count, 1)) bytes each on average), \(package.assets.count) assets, \(shaderSources.count) shaders to \(folder.path)")

case "record":
    guard arguments.count >= 3 else { fail("record needs a document and an output path") }
    _ = NSApplication.shared
    let store = makeStore(loadDocument(arguments[1]))
    let screen = store.document.screen.value(.size).sizeValue
    let view = ViewerView(store: store)
    view.fillsWindow = true
    view.frame = CGRect(x: 0, y: 0, width: screen.width, height: screen.height)
    view.layoutSubtreeIfNeeded()
    let movie = URL(fileURLWithPath: arguments[2])
    do {
        try view.startRecording(to: movie, wallClock: false, touches: !arguments.contains("--no-touches"))
    } catch { fail("Could not record: \(error)") }
    view.advance(by: 1.0 / 60.0)
    if let tap = option("--tap", in: arguments) {
        let parts = tap.split(separator: ",").compactMap { Double($0) }
        guard parts.count == 2 else { fail("--tap expects x,y") }
        view.tap(at: Point2(x: parts[0], y: parts[1]))
    }
    // --replay takes the steps of `interact_prototype` as JSON and plays them the way the
    // Viewer shows the assistant using the prototype.
    if let text = option("--replay", in: arguments) {
        guard let steps = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [[String: Any]] else {
            fail("--replay expects a JSON array of steps")
        }
        let result = AssistantToolbox(store: store).call("interact_prototype", input: ["steps": steps])
        if result.isError { fail(result.text) }
        var frames = 0
        while view.isReplaying, frames < 60 * 90 {
            view.advance(by: 1.0 / 60.0)
            frames += 1
        }
    }
    var left = option("--seconds", in: arguments).flatMap(Double.init) ?? 1
    while left > 0 {
        view.advance(by: 1.0 / 60.0)
        left -= 1.0 / 60.0
    }
    let done = DispatchSemaphore(value: 0)
    Task { @MainActor in
        if await view.stopRecording() == nil { fail("Could not finish the movie") }
        print("Wrote \(movie.path)")
        exit(0)
    }
    RunLoop.main.run()
    done.wait()

case "editor":
    // The 3D frame's options only change the --viewer picture.
    if option("--viewer", in: arguments) == nil,
       let stray = ["--tilt", "--no-frame", "--no-island"].first(where: arguments.contains) {
        fail("\(stray) only changes the --viewer picture: add --viewer out.png")
    }
    guard arguments.count >= 3 else { fail("editor needs a document and an output path") }
    let application = NSApplication.shared
    application.setActivationPolicy(.accessory)
    // One appearance for everything drawn, or system colors come out half light, half dark.
    let appearance = NSAppearance(named: option("--appearance", in: arguments) == "light" ? .aqua : .darkAqua)!
    application.appearance = appearance
    let rawWidth = option("--width", in: arguments).flatMap(Double.init) ?? 1440
    let rawHeight = option("--height", in: arguments).flatMap(Double.init) ?? 900
    let width = min(max(rawWidth.isFinite ? rawWidth : 1440, 1), 8192)
    let height = min(max(rawHeight.isFinite ? rawHeight : 900, 1), 8192)
    let store: DocumentStore
    let chats: AssistantChats?
    #if DEBUG
    let _ = PreviewCatalog.installOfflineStubs()
    let launch: DevLaunch
    switch DevLaunch.parseResult(["--doc", arguments[1]] + Array(arguments.dropFirst(3))) {
    case .launch(let parsed):
        launch = parsed
    case .invalid(let message):
        fail(message)
    case .none:
        launch = DevLaunch(surface: .editor, doc: arguments[1])
    }
    var preparedEditor: (store: DocumentStore, chats: AssistantChats?)?
    var prepareError: String?
    let prepareDone = DispatchSemaphore(value: 0)
    Task { @MainActor in
        do {
            preparedEditor = try await launch.prepareEditor(extensions: installedExtensions)
        } catch {
            prepareError = error.localizedDescription
        }
        prepareDone.signal()
    }
    while prepareDone.wait(timeout: .now()) == .timedOut { spinRunLoop(0.05) }
    if let prepareError { fail(prepareError) }
    guard let preparedEditor else { fail("Could not prepare editor") }
    store = preparedEditor.store
    chats = preparedEditor.chats
    #else
    if option("--assistant", in: arguments) != nil {
        fail("editor --assistant requires a Debug build of papertool")
    }
    store = makeStore(loadDocument(arguments[1]))
    chats = nil
    if let name = option("--select-layer", in: arguments),
       let layer = store.document.screen.flattened.first(where: { $0.name == name }) {
        store.selectedLayers = [layer.id]
    }
    if let name = option("--select-patch", in: arguments),
       let node = store.document.graph.nodes.first(where: { store.title(for: $0) == name }) {
        store.selectedNodes = [node.id]
    }
    store.setShowsCanvasForThisWindow(arguments.contains("--canvas"))
    if arguments.contains("--agent-mode") { store.setViewMode(.agent) }
    if arguments.contains("--viewer-docked") {
        store.setViewerPlacement(.docked)
    } else if arguments.contains("--viewer-floating") {
        store.setViewerPlacement(.floating)
    }
    if let tabName = option("--agent-sidebar", in: arguments),
       let tab = AgentSidebarTab(rawValue: tabName) {
        store.showsAgentInspector = true
        store.agentSidebarTab = tab
    }
    if arguments.contains("--shader-code"), let layer = store.selectedLayer, layer.shader != nil {
        store.editingShader = layer.id
    }
    if arguments.contains("--quick-prompt") { store.showsQuickPrompt = true }
    if let surfaceName = option("--agent-pane", in: arguments) {
        store.setViewMode(.agent)
        if surfaceName == "inspector" {
            store.showAgentInspector()
        } else if let surface = AgentSurface(rawValue: surfaceName) {
            store.setAgentPaneSurface(surface)
        }
    }
    DeviceLink.replacement = DeviceLink(keys: MemoryLinkKeyStore(), advertises: false)
    #endif
    let window = NSWindow(
        contentRect: CGRect(x: 0, y: 0, width: width, height: height),
        styleMask: [.titled, .resizable], backing: .buffered, defer: false
    )
    window.appearance = appearance
    let scheme: ColorScheme = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .dark : .light
    let host = NSHostingView(
        rootView: EditorView(store: store, assistant: chats, extensions: installedExtensions, restoresWindowState: false)
            .preferredColorScheme(scheme)
    )
    host.frame = CGRect(x: 0, y: 0, width: width, height: height)
    window.contentView = host
    window.setFrameOrigin(CGPoint(x: -10000, y: -10000))
    window.orderBack(nil)
    spinRunLoop(0.6)
    host.layoutSubtreeIfNeeded()
    spinRunLoop(0.4)
    guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { fail("Could not create bitmap") }
    appearance.performAsCurrentDrawingAppearance { host.cacheDisplay(in: host.bounds, to: bitmap) }
    writePNG(bitmap, to: arguments[2])
    // --viewer is a second picture: the Viewer's row, the document's prototype and each
    // variation beside it, after --tap on the document's (mirrored to the others);
    // --viewer-tools adds each prototype's design tools tray below it, closed as the row
    // starts; --viewer-tools-open draws them open.
    if let path = option("--viewer", in: arguments) {
        let tap = option("--tap", in: arguments).flatMap { text -> Point2? in
            let parts = text.split(separator: ",").compactMap { Double($0) }
            return parts.count == 2 ? Point2(x: parts[0], y: parts[1]) : nil
        }
        // --tilt yaw,pitch[,roll] in degrees; every part must be a number.
        var tilt = DeviceOrientation3D.identity
        if let text = option("--tilt", in: arguments) {
            let parts = text.split(separator: ",", omittingEmptySubsequences: false).map { Double($0.trimmingCharacters(in: .whitespaces)) }
            guard (2...3).contains(parts.count), parts.allSatisfy({ $0?.isFinite == true }) else {
                fail("--tilt takes yaw,pitch[,roll] in degrees, such as --tilt -16,8")
            }
            let angles = parts.compactMap { $0 }
            tilt = DeviceOrientation3D(pitch: angles[1], yaw: angles[0], roll: angles.count > 2 ? angles[2] : 0)
        }
        let seconds = option("--seconds", in: arguments).flatMap(Double.init) ?? 0.15
        var picture: NSBitmapImageRep?
        appearance.performAsCurrentDrawingAppearance {
            picture = ViewerDeckPicture.bitmap(
                of: store, tap: tap, seconds: seconds,
                tools: arguments.contains("--viewer-tools") || arguments.contains("--viewer-tools-open"),
                toolsOpen: arguments.contains("--viewer-tools-open"),
                orientation: tilt,
                showsDeviceFrame: !arguments.contains("--no-frame"),
                showsDynamicIsland: !arguments.contains("--no-island")
            )
        }
        guard let picture else { fail("Could not draw the Viewer") }
        writePNG(picture, to: path)
    }
    // --tools is the design tools as the column beside the Viewer shows them.
    if let path = option("--tools", in: arguments) {
        guard ToolsPicture.hasControls(store) else { fail("The document has no design tools") }
        guard let bitmap = ToolsPicture.bitmap(of: store, appearance: appearance) else { fail("Could not draw the tools") }
        writePNG(bitmap, to: path)
    }

case "preview":
    #if DEBUG
    if arguments.contains("--list") {
        print("Scenes:")
        for scene in PreviewCatalog.scenes {
            let size = "\(Int(scene.defaultWidth))x\(Int(scene.defaultHeight))"
            print("  \(scene.id.padding(toLength: 18, withPad: " ", startingAt: 0)) [\(scene.group.padding(toLength: 8, withPad: " ", startingAt: 0))] \(size.padding(toLength: 10, withPad: " ", startingAt: 0)) \(scene.title)")
        }
        print("\nFile-to-scene map:")
        for file in PreviewCatalog.fileToScenes.keys.sorted() {
            let mapped = PreviewCatalog.fileToScenes[file] ?? []
            print("  \(file.padding(toLength: 28, withPad: " ", startingAt: 0)) -> \(mapped.joined(separator: ", "))")
        }
        exit(0)
    }
    guard arguments.count >= 2, !arguments[1].hasPrefix("--") else {
        fail("preview needs an output folder (or --list)")
    }
    let outputURL = URL(fileURLWithPath: arguments[1])
    var appearanceChoice = "dark"
    var scale: Double?
    var filesCSV: String?
    var requestedIDs: [String] = []
    var seenRequestedIDs: Set<String> = []
    var idx = 2
    while idx < arguments.count {
        let token = arguments[idx]
        switch token {
        case "--appearance":
            guard idx + 1 < arguments.count else { fail("--appearance requires dark, light, or both") }
            appearanceChoice = arguments[idx + 1]
            idx += 2
        case "--scale":
            guard idx + 1 < arguments.count else { fail("--scale requires a positive number") }
            let rawScale = arguments[idx + 1]
            guard let parsed = Double(rawScale), parsed.isFinite, parsed >= 0.25, parsed <= 4.0 else {
                fail("Invalid --scale \(rawScale) (expected 0.25…4)")
            }
            scale = parsed
            idx += 2
        case "--files":
            guard idx + 1 < arguments.count else { fail("--files requires a comma-separated list of paths") }
            filesCSV = arguments[idx + 1]
            idx += 2
        case "--extensions":
            idx += 2
        default:
            if token.hasPrefix("--") {
                fail("Unknown preview option: \(token)")
            }
            if seenRequestedIDs.insert(token).inserted {
                requestedIDs.append(token)
            }
            idx += 1
        }
    }

    let appearances: [DevLaunch.Appearance]
    switch appearanceChoice {
    case "dark": appearances = [.dark]
    case "light": appearances = [.light]
    case "both": appearances = [.dark, .light]
    default: fail("Unknown --appearance \(appearanceChoice) (expected dark, light, or both)")
    }

    var usedFilesMapping = false
    if requestedIDs.isEmpty, let filesCSV {
        let paths = filesCSV.split(separator: ",").map(String.init)
        requestedIDs = PreviewCatalog.scenes(forChangedFiles: paths)
        usedFilesMapping = true
    }

    let scenesToRender: [PreviewScene]
    if requestedIDs.isEmpty {
        scenesToRender = PreviewCatalog.scenes
    } else {
        scenesToRender = requestedIDs.map { id in
            guard let scene = PreviewCatalog.scene(id) else {
                fail("Unknown preview scene: \(id). Run `papertool preview --list` to see available scenes.")
            }
            return scene
        }
    }

    setvbuf(stdout, nil, _IOLBF, 0)
    PreviewRenderer.ensureApplication()
    let previewDone = DispatchSemaphore(value: 0)
    var previewFailure: String?
    Task { @MainActor in
        do {
            let manifest = try await PreviewRenderer.renderBatch(
                scenes: scenesToRender,
                appearances: appearances,
                scale: scale,
                outputDirectory: outputURL,
                extensions: installedExtensions,
                mergeExistingManifest: usedFilesMapping
            ) { entry in
                let path = outputURL.appendingPathComponent(entry.path).path
                print("Wrote \(path) (\(entry.durationMs) ms)")
            }
            print("Wrote \(outputURL.appendingPathComponent("manifest.json").path) (\(manifest.entries.count) captures)")
            print("Wrote \(outputURL.appendingPathComponent("index.html").path)")
        } catch {
            previewFailure = error.localizedDescription
        }
        previewDone.signal()
    }
    while previewDone.wait(timeout: .now()) == .timedOut { spinRunLoop(0.02) }
    if let previewFailure { fail(previewFailure) }
    #else
    fail("preview requires a Debug build of papertool")
    #endif

case "assistant":
    // One request to the assistant without the app: prints the conversation and, with
    // --out, saves what it built. Claude uses the login on this Mac; --model openai:<id>,
    // gemini:<id>, openrouter:<id>, opencode:<id> or local:<id> asks someone else, with the
    // key in OPENAI_API_KEY, GEMINI_API_KEY, OPENROUTER_API_KEY or OPENCODE_API_KEY (or, with
    // --account, the program signed in on this Mac) and, for a local server, its address in
    // --base-url.
    guard arguments.count >= 3 else { fail("assistant needs a document and a request") }
    _ = NSApplication.shared
    let store = makeStore(loadDocument(arguments[1]))
    // The headless assistant offers the same undo and redo tools as a window.
    store.undoManager = UndoManager()
    var chosen = AssistantSession.Model.standard
    if let name = option("--model", in: arguments) {
        guard let model = AssistantSession.Model(named: name) else { fail("No model is called \(name)") }
        chosen = model
    }
    // Printed line by line, so a run piped into a file keeps when each thing happened.
    setvbuf(stdout, nil, _IOLBF, 0)
    var makeTransport = papertoolTransport(for: chosen, arguments: arguments)
    // --log <folder> writes what each line (the lead's, then each agent's) is sent and calls.
    if let folder = option("--log", in: arguments) {
        let url = URL(fileURLWithPath: folder)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        // The same line the run would use without --log: for Claude, what Settings chose.
        let inner = makeTransport ?? { AssistantProvider.configuredTransport(for: chosen) }
        makeTransport = { LoggingTransport(inner(), folder: url, logPreviews: arguments.contains("--log-previews")) }
    }
    let session = AssistantSession(store: store, model: chosen, makeTransport: makeTransport)
    // Nobody is here to answer a question.
    session.asksQuestions = false
    if let effort = option("--effort", in: arguments).flatMap(AssistantSession.Effort.init(rawValue:)) { session.effort = effort }
    session.fast = arguments.contains("--fast")
    // --agents lets it hand work to agents on copies of the document; --variations N asks
    // for N of them, and --out is then a folder that gets each agent's prototype.
    let variations = option("--variations", in: arguments).flatMap { Int($0) } ?? 0
    session.agents = arguments.contains("--agents") || variations > 1
    session.variations = variations
    var saidAgents: [String: String] = [:]
    var printed = 0
    var lastStatus = ""
    var saidFast: AssistantSession.FastState?
    func printNew() {
        // The last entry may still be growing, so hold it back until the turn is over.
        let ready = session.isWorking ? max(session.entries.count - 1, printed) : session.entries.count
        for entry in session.entries[printed..<ready] {
            switch entry.kind {
            case .user: print("> \(entry.text)")
            case .assistant: print(entry.text)
            case .thought: print("  ~ thought\(entry.seconds.map { String(format: " %.0f s", $0) } ?? ""): \(entry.text.replacingOccurrences(of: "\n", with: " "))")
            case .action: print("  * \(entry.text)")
            case .problem, .signIn: print("  ! \(entry.text)")
            case .notice, .changes, .agents: print("  - \(entry.text)")
            case .question: print("  ? \(entry.text)")
            }
            if let timing = entry.timing { print("  ⏱ \(timing)") }
        }
        printed = ready
        for run in session.teams.flatMap(\.runs) {
            let said = run.state == .working ? (run.session.status.isEmpty ? "working" : run.session.status) : run.state.rawValue
            guard saidAgents[run.id] != said else { continue }
            saidAgents[run.id] = said
            print("  ◦ \(run.id) \(run.name): \(said)")
        }
        if session.fast, let state = session.fastState, state != saidFast {
            saidFast = state
            print("  ⚡ \(state.isOn ? "Fast mode is on" : session.fastNotice ?? "Fast mode is off")")
        }
        // What the status line says, with what the document holds at that moment, so a run
        // shows the prototype being built while the model writes.
        if session.isWorking, session.status != lastStatus {
            lastStatus = session.status
            let views = store.document.screen.flattened.count - 1
            print("  … \(session.status.isEmpty ? "Working…" : session.status)  [\(views) views, \(store.document.graph.patches.count) patches]")
        }
    }
    Task { @MainActor in
        // --attach takes pictures and videos, separated by commas.
        if let attached = option("--attach", in: arguments) {
            await session.attach(attached.split(separator: ",").map { URL(fileURLWithPath: String($0)) })
            if let problem = session.composerNotice { fail(problem) }
        }
        await session.send(arguments[2])
        while session.isWorking {
            printNew()
            try? await Task.sleep(for: .milliseconds(100))
        }
        printNew()
        if let out = option("--out", in: arguments) {
            do {
                let runs = session.teams.flatMap(\.runs)
                if variations > 1 || (session.agents && !runs.isEmpty && !out.hasSuffix(".tango")) {
                    let folder = URL(fileURLWithPath: out)
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    for run in runs {
                        let file = folder.appendingPathComponent("\(run.id).tango")
                        try run.store.package.write(to: file)
                        print("Wrote \(file.path) (\(run.name), \(run.state.rawValue))")
                    }
                    try store.package.write(to: folder.appendingPathComponent("document.tango"))
                } else {
                    try store.package.write(to: URL(fileURLWithPath: out))
                }
                print("Wrote \(out)")
            } catch {
                fail("Could not write \(out): \(error)")
            }
        }
        // The line ends as the app ends it when a chat closes (OpenCode's session is deleted),
        // and its program is given a moment to finish.
        session.close()
        let deadline = Date().addingTimeInterval(4)
        while ProcessTransport.programsRunning, Date() < deadline { try? await Task.sleep(for: .milliseconds(50)) }
        exit(session.entries.contains { $0.kind == .signIn } ? 2 : 0)
    }
    RunLoop.main.run()

default:
    fail("Unknown command \(command)")
}

