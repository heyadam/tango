import AppKit
import PaperModel
import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// File > Share as HTML… (spec 7.9, and 9 step 8: "Share a runnable prototype … with enough context to
/// explain the design decision"): the prototype as one web page that runs in any browser
/// (`ShareBundle`, `SharePage`). The sheet shows the page as a recipient will see it, lists
/// what the web preview does not do, and saves or shares the file.
///
/// The work is split by what it costs. The bundle (the first frame, converted media, scenes,
/// the prototype file) is made once for the document as it is (`documentRevision`), with the
/// prototype file when it can be made. An edit while the sheet is open (an agent at work)
/// makes the file stale at once, and the bundle is made again once edits pause. The title,
/// the note and Include the prototype file only change the page around it: typing puts the
/// new words in the page already loaded in the preview (`ShareWebView`), and the file is
/// written again, off the main actor, once typing pauses.
@MainActor @Observable
final class ShareModel {
    enum Phase: Equatable {
        case working(String)
        case ready
        case failed(String)
    }

    var title: String { didSet { if title != oldValue { textChanged() } } }
    var note: String { didSet { if note != oldValue { textChanged() } } }
    var includesPrototype = true { didSet { if includesPrototype != oldValue { write(after: .zero, reload: true) } } }

    private(set) var phase: Phase = .working("Preparing the page")
    /// The page as last written, in this sheet's folder of the session's (`sessionFolder`),
    /// named `<Title>.html`.
    private(set) var fileURL: URL?
    /// Whether `fileURL` has the document, title, note and choice as they are now.
    var fileIsCurrent: Bool { wordsAreCurrent && fileRevision == store.documentRevision }
    /// Whether the file has the title, note and choice as they are now.
    private var wordsAreCurrent = false
    /// The document revision the file was made from.
    private var fileRevision: Int?
    /// Why the prototype file cannot be made, when it cannot (more files than an archive
    /// holds): the page is still written without it.
    private(set) var prototypeProblem: String?
    private(set) var byteCount = 0
    /// What the prototype file adds to the page, when it is included.
    private(set) var prototypeBytes = 0
    private(set) var unsupported: [String] = []
    private(set) var problems: [ShareBundle.ShaderProblem] = []
    private(set) var poster: NSImage?
    /// Bumped when the preview must load the page again: a new bundle, or the button coming
    /// or going. Typing does not.
    private(set) var revision = 0

    /// The title as the page shows it.
    var pageTitle: String { SharePage.displayTitle(options.title) }
    var pageNote: String { note.trimmingCharacters(in: .whitespacesAndNewlines) }
    var prototypeFileName: String { SharePage.prototypeFileName(for: options.title) }

    /// The plain line under the size once the page is large.
    var sizeWarning: String? { SharePage.sizeWarning(bytes: byteCount, prototypeBytes: includesPrototype ? prototypeBytes : 0) }

    @ObservationIgnored let store: DocumentStore
    @ObservationIgnored private let fallbackTitle: String
    /// The bundle with the prototype file, and the document revision it was made from.
    @ObservationIgnored private var base: (bundle: ShareBundle, revision: Int)?
    @ObservationIgnored private var archiveError: (any Error)?
    @ObservationIgnored private var runtime: WebRuntime?
    @ObservationIgnored private let drawsPoster: Bool
    @ObservationIgnored private var buildTask: Task<Void, Never>?
    @ObservationIgnored private var writeTask: Task<Void, Never>?
    @ObservationIgnored private var watchTask: Task<Void, Never>?
    @ObservationIgnored private lazy var folder = Self.sessionFolder.appendingPathComponent(UUID().uuidString, isDirectory: true)

    /// `runtime` and `drawsPoster` are for tests: the built web player and a first frame
    /// otherwise.
    init(store: DocumentStore, name: String, runtime: WebRuntime? = nil, drawsPoster: Bool = true) {
        self.store = store
        fallbackTitle = name
        title = name
        note = ""
        self.runtime = runtime
        self.drawsPoster = drawsPoster
    }

    var options: ShareBundle.Options {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return ShareBundle.Options(title: title.isEmpty ? fallbackTitle : title, note: note, includesPrototype: includesPrototype)
    }

    // MARK: Making the page

    /// Makes the bundle for the document as it is and writes the page, and from then on
    /// watches the document. Returns once both are done.
    func generate() async {
        watchDocument()
        rebuild(after: .zero)
        await buildTask?.value
    }

    /// Stops what is being made. The files stay: a share in progress may still be reading
    /// one, and the session's folder is cleared at the next launch.
    func cancel() {
        buildTask?.cancel()
        writeTask?.cancel()
        watchTask?.cancel()
        watchTask = nil
    }

    /// Makes the bundle again after `delay`, in place of any being made.
    private func rebuild(after delay: Duration) {
        buildTask?.cancel()
        writeTask?.cancel()
        buildTask = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled, let self else { return }
            await self.build()
        }
    }

    /// An edit while the sheet is open makes the file stale at once (`fileIsCurrent` reads
    /// the revision); the page is made again once edits pause for a moment.
    private func watchDocument() {
        guard watchTask == nil else { return }
        let store = store
        let start = store.documentRevision
        watchTask = Task { [weak self] in
            var seen = start
            for await revision in Observations({ store.documentRevision }) {
                guard revision != seen else { continue }
                seen = revision
                guard let self else { return }
                if let base = self.base, base.revision == revision { continue }
                self.phase = .working("Preparing the page")
                self.rebuild(after: .milliseconds(300))
            }
        }
    }

    /// The bundle for what `store` has open: the whole document, from its own first screen,
    /// as the Viewer plays it outside any component (the Viewer shows a component being
    /// edited on a stand-in screen; a shared page never does).
    static func bundle(
        for store: DocumentStore, title: String, includesPrototype: Bool = true, drawsPoster: Bool = true,
        progress: (String) -> Void = { _ in }
    ) async throws -> ShareBundle {
        try await ShareBundle.make(
            package: store.package, runtimeDocument: store.fullDocument, registry: store.runtimeRegistry,
            options: ShareBundle.Options(title: title, includesPrototype: includesPrototype), drawsPoster: drawsPoster,
            progress: progress
        )
    }

    private func build() async {
        phase = .working("Preparing the page")
        wordsAreCurrent = false
        do {
            if runtime == nil { runtime = try WebRuntime.bundled() }
            let revision = store.documentRevision
            let package = store.package
            var bundle = try await Self.bundle(
                for: store, title: options.title, includesPrototype: false, drawsPoster: drawsPoster
            ) { [weak self] in self?.phase = .working($0) }
            try Task.checkCancellation()
            // The prototype file on its own: a package an archive cannot hold (more files than
            // it takes) still makes a page without it.
            var archiveError: (any Error)?
            do {
                bundle.prototype = try await ShareBundle.archived(package)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                archiveError = error
            }
            try Task.checkCancellation()
            self.archiveError = archiveError
            prototypeProblem = archiveError?.localizedDescription
            base = (bundle, revision)
            prototypeBytes = SharePage.prototypeBytes(of: bundle)
            unsupported = bundle.unsupported
            problems = bundle.shaderProblems
            poster = bundle.poster.flatMap(NSImage.init(data:))
            write(after: .zero, reload: true)
            await writeTask?.value
        } catch is CancellationError {
        } catch {
            fail(error)
        }
    }

    /// Typing: the preview takes the words at once (`ShareWebView`); the file follows when
    /// typing pauses.
    private func textChanged() {
        guard base != nil else { return }
        wordsAreCurrent = false
        write(after: .milliseconds(450), reload: false)
    }

    /// Writes the page around the bundle as the title, note and choice are now, after
    /// `delay`; `reload` has the preview load it again. A newer write cancels this one.
    private func write(after delay: Duration, reload: Bool) {
        guard let base, let runtime else { return }
        if base.revision != store.documentRevision {
            // The document changed under the sheet (an agent at work): make it again.
            rebuild(after: .zero)
            return
        }
        writeTask?.cancel()
        wordsAreCurrent = false
        var bundle = base.bundle
        let options = options
        bundle.title = options.title
        bundle.note = options.note
        if !options.includesPrototype {
            bundle.prototype = nil
        } else if bundle.prototype == nil, let archiveError {
            fail(PrototypeFileError(message: archiveError.localizedDescription))
            return
        }
        let revision = base.revision
        let place = folder
        writeTask = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled, let self else { return }
            if reload { self.phase = .working("Writing the page") }
            do {
                let url = place.appendingPathComponent(SharePage.pageFileName(for: bundle.title))
                let bytes = try await Self.writePage(bundle, runtime: runtime, to: url, in: place)
                try Task.checkCancellation()
                if let old = self.fileURL, old != url { try? FileManager.default.removeItem(at: old) }
                self.fileURL = url
                self.byteCount = bytes
                self.fileRevision = revision
                self.wordsAreCurrent = true
                if reload { self.revision += 1 }
                self.phase = .ready
            } catch is CancellationError {
            } catch {
                self.fail(error)
            }
        }
    }

    /// The page written off the main actor, a megabyte at a time.
    @concurrent
    private static func writePage(_ bundle: ShareBundle, runtime: WebRuntime, to url: URL, in folder: URL) async throws -> Int {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try SharePage.write(bundle, runtime: runtime, to: url)
    }

    private func fail(_ error: any Error) {
        let suggestion = (error as? LocalizedError)?.recoverySuggestion.map { " " + $0 } ?? ""
        phase = .failed(error.localizedDescription + suggestion)
    }

    /// The prototype file could not be made, and the page is to carry it.
    struct PrototypeFileError: LocalizedError {
        var message: String
        var errorDescription: String? { "The prototype file cannot be made: \(message)" }
        var recoverySuggestion: String? { "Turn off Include the prototype file to share the page without it." }
    }

    /// The page for the document and the words as they are now: made again first if either
    /// changed. Nil when it cannot be made.
    func currentFile() async -> URL? {
        // A few rounds, for an agent that edits again while the page is being made.
        for _ in 0..<5 {
            if fileIsCurrent { return fileURL }
            if let base, base.revision == store.documentRevision {
                write(after: .zero, reload: false)
                await writeTask?.value
            } else {
                await generate()
            }
            if case .failed = phase { return nil }
        }
        return fileIsCurrent ? fileURL : nil
    }

    // MARK: Files

    /// This session's pages: `Tango Share/<process id>` in the temporary folder. Folders left
    /// by sessions that have ended are removed the first time a session shares.
    static let sessionFolder: URL = {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Tango Share", isDirectory: true)
        let mine = String(ProcessInfo.processInfo.processIdentifier)
        for name in (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? [] where name != mine {
            // Another Tango still running keeps its own.
            if let pid = Int32(name), kill(pid, 0) == 0 { continue }
            try? FileManager.default.removeItem(at: root.appendingPathComponent(name))
        }
        return root.appendingPathComponent(mine, isDirectory: true)
    }()

    /// Shows the view a shader problem names, in the graph and on the Canvas.
    func reveal(_ problem: ShareBundle.ShaderProblem) {
        store.showScope(problem.component.map { [$0] } ?? [])
        if let node = store.document.graph.nodes.first(where: { $0.layerID == problem.layer }) {
            store.revealInGraph(node.id)
        }
        store.showOnCanvas([problem.layer], title: problem.viewName)
    }

    /// Asks where to save the page, in a panel on the sheet's window, and puts it there. A
    /// file already there is replaced only once the new one is whole beside it.
    func save(from window: NSWindow?) {
        Task {
            guard let source = await currentFile() else { return }
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.html]
            panel.nameFieldStringValue = source.lastPathComponent
            panel.canCreateDirectories = true
            let response = if let window { await panel.beginSheetModal(for: window) } else { panel.runModal() }
            guard response == .OK, let destination = panel.url else { return }
            do {
                try Self.place(source, at: destination)
            } catch {
                let alert = NSAlert(error: error)
                if let window { await alert.beginSheetModal(for: window) } else { alert.runModal() }
            }
        }
    }

    /// Copies `source` to `destination` through a folder beside it, then swaps it in.
    static func place(_ source: URL, at destination: URL) throws {
        let manager = FileManager.default
        let scratch = try manager.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: destination, create: true)
        defer { try? manager.removeItem(at: scratch) }
        let copy = scratch.appendingPathComponent(destination.lastPathComponent)
        try manager.copyItem(at: source, to: copy)
        if manager.fileExists(atPath: destination.path) {
            _ = try manager.replaceItemAt(destination, withItemAt: copy)
        } else {
            try manager.moveItem(at: copy, to: destination)
        }
    }
}

struct ShareSheetView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var model: ShareModel
    @State private var window: NSWindow?

    init(store: DocumentStore, name: String) {
        _model = State(initialValue: ShareModel(store: store, name: name))
    }

    /// For previews: a model already made, its page perhaps already written.
    init(model: ShareModel) {
        _model = State(initialValue: model)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 0) {
                SharePreview(model: model)
                    .frame(width: 340)
                    .frame(maxHeight: .infinity)
                    .background(.background.secondary)
                Divider()
                form
            }
            Divider()
            buttons
        }
        .frame(width: 860, height: 620)
        .background(WindowReader(window: $window))
        .task {
            if model.fileURL == nil, model.phase != .ready { await model.generate() }
        }
        .onDisappear { model.cancel() }
    }

    private var form: some View {
        Form {
            Section {
                TextField("Title", text: $model.title)
            }
            Section {
                TextField(
                    "Note", text: $model.note,
                    prompt: Text("What to try, and the design decision it explains"), axis: .vertical
                )
                .labelsHidden()
                .lineLimit(4...8)
            } header: {
                Text("Note")
            } footer: {
                Text("Shown under the prototype, for whoever opens it.")
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle("Include the prototype file", isOn: $model.includesPrototype)
                    .help("Adds an Open in Tango button that saves the prototype, to open in Tango on a Mac or Tango Player on an iPhone")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    if let problem = model.prototypeProblem {
                        Label("The prototype file cannot be made: \(problem)", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                    }
                    Text("One web page that runs the prototype in any browser, with nothing to install. Send it, or put it on any web host.")
                        .foregroundStyle(.secondary)
                }
            }
            if !model.problems.isEmpty {
                Section("Shaders the web cannot run") {
                    ForEach(model.problems) { problem in
                        Button {
                            model.reveal(problem)
                            dismiss()
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(problem.viewName), line \(problem.line)")
                                Text(problem.message).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                        .help("Show this view")
                    }
                }
            }
            if !model.unsupported.isEmpty {
                Section("In the web preview") {
                    ForEach(model.unsupported, id: \.self) { note in
                        Label(note, systemImage: "info.circle")
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private var buttons: some View {
        HStack(spacing: 12) {
            status
            Spacer()
            Button("Cancel", role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            if let url = model.fileURL, model.phase == .ready, model.fileIsCurrent {
                ShareLink(item: url) {
                    Label("Share", systemImage: "square.and.arrow.up")
                }
            } else {
                Button("Share", systemImage: "square.and.arrow.up") {}
                    .disabled(true)
            }
            // Command-S, not Return: Return belongs to the Note while it is being typed.
            Button("Save…") { model.save(from: window) }
                .keyboardShortcut("s", modifiers: .command)
                .disabled(model.phase != .ready)
        }
        .padding(16)
    }

    @ViewBuilder private var status: some View {
        switch model.phase {
        case let .working(what):
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(what).foregroundStyle(.secondary)
            }
        case .ready:
            VStack(alignment: .leading, spacing: 2) {
                Text(SharePage.megabytes(model.byteCount))
                    .foregroundStyle(.secondary)
                    .help("The size of the page, with the player and everything the prototype uses inside it")
                if let warning = model.sizeWarning {
                    Label(warning, systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .lineLimit(2)
                }
            }
        case let .failed(message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
                .lineLimit(3)
                .textSelection(.enabled)
        }
    }
}

/// The window a view is in, for a panel to be attached to it.
private struct WindowReader: NSViewRepresentable {
    @Binding var window: NSWindow?

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        Task { @MainActor in window = view.window }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        if view.window !== window { Task { @MainActor in window = view.window } }
    }
}

/// The page itself, in a web view loaded from its file, as a recipient opens it. The poster
/// shows until the page has loaded.
private struct SharePreview: View {
    let model: ShareModel
    /// The revision of the page the web view has drawn.
    @State private var shownRevision = -1
    private var loaded: Bool { shownRevision == model.revision }

    var body: some View {
        ZStack {
            if let poster = model.poster, !loaded {
                Image(nsImage: poster)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .padding(28)
            }
            if let url = model.fileURL {
                ShareWebView(
                    url: url, revision: model.revision, visible: loaded,
                    text: ShareWebView.Text(title: model.pageTitle, note: model.pageNote, fileName: model.prototypeFileName),
                    shownRevision: $shownRevision
                )
            }
            if case .failed = model.phase, model.fileURL == nil {
                ContentUnavailableView("No Preview", systemImage: "globe", description: Text("The page could not be made."))
            } else if model.fileURL == nil {
                ProgressView()
            }
        }
    }
}

private struct ShareWebView: NSViewRepresentable {
    /// The words the page shows around the player, put in place without loading it again.
    struct Text: Equatable {
        var title: String
        var note: String
        var fileName: String
    }

    let url: URL
    let revision: Int
    /// Hidden, not transparent, until it has drawn: it loads all the same.
    let visible: Bool
    let text: Text
    @Binding var shownRevision: Int

    func makeCoordinator() -> Coordinator { Coordinator(shown: $shownRevision) }

    func makeNSView(context: Context) -> WKWebView {
        let view = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        view.navigationDelegate = context.coordinator
        view.underPageBackgroundColor = .clear
        view.isHidden = !visible
        context.coordinator.text = text
        load(view, context: context)
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        context.coordinator.shown = $shownRevision
        view.isHidden = !visible
        if context.coordinator.revision != revision {
            context.coordinator.text = text
            load(view, context: context)
        } else if context.coordinator.text != text {
            context.coordinator.text = text
            context.coordinator.apply(to: view)
        }
    }

    /// The sheet closed: the prototype stops, its sounds with it, and its process goes.
    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        coordinator.revision = -2
        view.navigationDelegate = nil
        view.stopLoading()
        view.pauseAllMediaPlayback(completionHandler: nil)
        view.load(URLRequest(url: URL(string: "about:blank")!))
    }

    private func load(_ view: WKWebView, context: Context) {
        context.coordinator.revision = revision
        // From the file, as a recipient opens it: the engine and its blobs behave as they will.
        view.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var shown: Binding<Int>
        var revision = -1
        var text = Text(title: "", note: "", fileName: "")

        init(shown: Binding<Int>) { self.shown = shown }

        /// Puts the title, note and file name in the page as `SharePage` writes them: text
        /// only, never markup, passed as arguments rather than written into the script.
        func apply(to webView: WKWebView) {
            let script = """
            document.title = title;
            const heading = document.getElementById("tango-title");
            if (heading) heading.textContent = title;
            const box = document.getElementById("tango-note");
            if (box) {
              box.replaceChildren();
              note.split(/\\r\\n|\\r|\\n/).forEach((line, index) => {
                if (index > 0) box.append(document.createElement("br"));
                box.append(line);
              });
              box.hidden = note.length === 0;
            }
            const button = document.getElementById("open-in-tango");
            if (button) button.dataset.filename = fileName;
            """
            webView.callAsyncJavaScript(
                script, arguments: ["title": text.title, "note": text.note, "fileName": text.fileName],
                in: nil, in: .page, completionHandler: nil
            )
        }

        /// The page is shown once the player has drawn its first frame (the poster gone), or
        /// after a few seconds whatever it did; until then the sheet's poster stands in. The
        /// words typed while it loaded are put in first.
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            let revision = revision
            guard revision >= 0 else { return }
            apply(to: webView)
            Task { @MainActor [weak self, weak webView] in
                let check = "(() => { const b = document.getElementById('tango'); return !!b && !!b.querySelector('canvas') && !b.querySelector('img'); })()"
                for _ in 0..<50 {
                    guard let webView, let self, self.revision == revision else { return }
                    if (try? await webView.evaluateJavaScript(check)) as? Bool == true { break }
                    try? await Task.sleep(for: .milliseconds(100))
                }
                guard let self, self.revision == revision else { return }
                self.shown.wrappedValue = revision
            }
        }
    }
}
