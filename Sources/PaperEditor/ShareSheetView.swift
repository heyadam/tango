import AppKit
import PaperModel
import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// File > Share… (spec 7.9, and 9 step 8: "Share a runnable prototype … with enough context to
/// explain the design decision"): the prototype as one web page that runs in any browser
/// (`ShareBundle`, `SharePage`). The sheet makes the page as the person types, shows it as a
/// recipient will see it, lists what the web preview does not do, and saves or shares the file.
@MainActor @Observable
final class ShareModel {
    enum Phase: Equatable {
        case working(String)
        case ready
        case failed(String)
    }

    var title: String { didSet { if title != oldValue { schedule() } } }
    var note: String { didSet { if note != oldValue { schedule() } } }
    var includesPrototype = true { didSet { if includesPrototype != oldValue { schedule(after: .zero) } } }

    private(set) var phase: Phase = .working("Preparing the page")
    /// The page as last made, in a temporary folder of its own, named `<Title>.html`.
    private(set) var fileURL: URL?
    private(set) var byteCount = 0
    private(set) var unsupported: [String] = []
    private(set) var problems: [ShareBundle.ShaderProblem] = []
    private(set) var poster: NSImage?
    /// Bumped each time a new page is written, for the preview to load it.
    private(set) var revision = 0

    @ObservationIgnored let store: DocumentStore
    @ObservationIgnored private let fallbackTitle: String
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("Tango Share", isDirectory: true).appendingPathComponent(UUID().uuidString, isDirectory: true)

    init(store: DocumentStore, name: String) {
        self.store = store
        fallbackTitle = name
        title = name
        note = ""
    }

    /// Makes the page again once typing pauses.
    func schedule(after delay: Duration = .milliseconds(450)) {
        task?.cancel()
        task = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled else { return }
            await self?.generate()
        }
    }

    func cancel() {
        task?.cancel()
        try? FileManager.default.removeItem(at: folder)
    }

    var options: ShareBundle.Options {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return ShareBundle.Options(title: title.isEmpty ? fallbackTitle : title, note: note, includesPrototype: includesPrototype)
    }

    func generate() async {
        phase = .working("Preparing the page")
        do {
            let runtime = try WebRuntime.bundled()
            let bundle = try await ShareBundle.make(
                package: store.package, runtimeDocument: store.runtimeDocument, registry: store.runtimeRegistry,
                options: options, progress: { [weak self] in self?.phase = .working($0) }
            )
            try Task.checkCancellation()
            phase = .working("Writing the page")
            let page = try await Self.page(bundle, runtime: runtime)
            try Task.checkCancellation()
            let place = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
            let url = place.appendingPathComponent(SharePage.pageFileName(for: bundle.title))
            try page.write(to: url)
            if let old = fileURL { try? FileManager.default.removeItem(at: old.deletingLastPathComponent()) }
            fileURL = url
            byteCount = page.count
            unsupported = bundle.unsupported
            problems = bundle.shaderProblems
            poster = bundle.poster.flatMap(NSImage.init(data:))
            revision += 1
            phase = .ready
        } catch is CancellationError {
        } catch {
            let suggestion = (error as? LocalizedError)?.recoverySuggestion.map { " " + $0 } ?? ""
            phase = .failed(error.localizedDescription + suggestion)
        }
    }

    /// The page's bytes, put together off the main actor: several megabytes of text.
    @concurrent
    private static func page(_ bundle: ShareBundle, runtime: WebRuntime) async throws -> Data {
        try SharePage.html(bundle, runtime: runtime)
    }

    /// Shows the view a shader problem names, in the graph and on the Canvas.
    func reveal(_ problem: ShareBundle.ShaderProblem) {
        store.showScope(problem.component.map { [$0] } ?? [])
        if let node = store.document.graph.nodes.first(where: { $0.layerID == problem.layer }) {
            store.revealInGraph(node.id)
        }
        store.showOnCanvas([problem.layer], title: problem.viewName)
    }

    /// Asks where to save the page, and copies it there.
    func save() {
        guard let fileURL else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.html]
        panel.nameFieldStringValue = fileURL.lastPathComponent
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        do {
            if FileManager.default.fileExists(atPath: destination.path) { try FileManager.default.removeItem(at: destination) }
            try FileManager.default.copyItem(at: fileURL, to: destination)
        } catch {
            NSAlert(error: error).runModal()
        }
    }
}

struct ShareSheetView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var model: ShareModel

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
        .task {
            if model.fileURL == nil, model.phase != .ready { model.schedule(after: .zero) }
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
                Text("One web page that runs the prototype in any browser, with nothing to install. Send it, or put it on any web host.")
                    .foregroundStyle(.secondary)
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
            if let url = model.fileURL, model.phase == .ready {
                ShareLink(item: url) {
                    Label("Share", systemImage: "square.and.arrow.up")
                }
            } else {
                Button("Share", systemImage: "square.and.arrow.up") {}
                    .disabled(true)
            }
            Button("Save…") { model.save() }
                .keyboardShortcut(.defaultAction)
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
            Text(ByteCountFormatter.string(fromByteCount: Int64(model.byteCount), countStyle: .file))
                .foregroundStyle(.secondary)
                .help("The size of the page, with the player and everything the prototype uses inside it")
        case let .failed(message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
                .lineLimit(3)
                .textSelection(.enabled)
        }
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
                ShareWebView(url: url, revision: model.revision, visible: loaded, shownRevision: $shownRevision)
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
    let url: URL
    let revision: Int
    /// Hidden, not transparent, until it has drawn: it loads all the same.
    let visible: Bool
    @Binding var shownRevision: Int

    func makeCoordinator() -> Coordinator { Coordinator(shown: $shownRevision) }

    func makeNSView(context: Context) -> WKWebView {
        let view = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        view.navigationDelegate = context.coordinator
        view.underPageBackgroundColor = .clear
        view.isHidden = !visible
        load(view, context: context)
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        context.coordinator.shown = $shownRevision
        view.isHidden = !visible
        if context.coordinator.revision != revision { load(view, context: context) }
    }

    private func load(_ view: WKWebView, context: Context) {
        context.coordinator.revision = revision
        // From the file, as a recipient opens it: the engine and its blobs behave as they will.
        view.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var shown: Binding<Int>
        var revision = -1

        init(shown: Binding<Int>) { self.shown = shown }

        /// The page is shown once the player has drawn its first frame (its own poster gone),
        /// or after a few seconds whatever it did; until then the sheet's poster stands in.
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            let revision = revision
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
