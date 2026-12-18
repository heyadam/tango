import AppKit
import PaperGallery
import PaperModel
import SwiftUI
import UniformTypeIdentifiers

struct DesignSystemsView: View {
    static let windowID = "design-systems"
    let systems: DesignSystems
    @State private var selection: UUID? = DesignSystems.builtin.id
    private struct Connection: Identifiable {
        let id = UUID()
        let local: DesignSystems.Source?
    }
    @State private var connection: Connection?
    @State private var problem: String?
    @State private var review: LibrarySnapshot?
    @State private var reviewingStore: DocumentStore?

    var body: some View {
        NavigationSplitView {
            List(systems.sources, selection: $selection) { source in
                Label {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(source.name).lineLimit(1)
                        Text(source.isBuiltIn ? "Built-in" : source.remote == nil ? "Local" : "GitHub")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: source.isBuiltIn ? "iphone" : source.remote == nil ? "folder" : "arrow.triangle.branch")
                }
                .badge(source.enabled ? nil : Text("Off"))
                .tag(source.id)
            }
            .navigationSplitViewColumnWidth(min: 175, ideal: 215)
            .toolbar {
                Menu {
                    Button("Create Design System…", systemImage: "doc.badge.plus") { create() }
                    Button("Add Local Library…", systemImage: "folder.badge.plus") { choose() }
                    Button("Connect GitHub Repository…", systemImage: "arrow.triangle.branch") {
                        connection = Connection(local: nil)
                    }
                } label: { Label("Add Library", systemImage: "plus") }
                .help("Create, add or connect a design system")
            }
        } detail: {
            if let source = systems.sources.first(where: { $0.id == selection }) {
                details(source)
            } else {
                ContentUnavailableView("Select a Design System", systemImage: "square.stack.3d.up")
            }
        }
        .frame(minWidth: 760, minHeight: 480)
        .sheet(item: $connection) { target in
            ConnectRepository(systems: systems, local: target.local, selection: $selection)
        }
        .sheet(item: $review) { snapshot in
            if let reviewingStore { LibraryReview(store: reviewingStore, library: snapshot) }
        }
        .alert("Design System", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK") { problem = nil }
        } message: { Text(problem ?? "") }
    }

    private func details(_ source: DesignSystems.Source) -> some View {
        let snapshot = systems.loaded[source.id]
        let busy = systems.refreshing.contains(source.id)
        return Form {
            Section {
                Toggle("Enable \(source.name)", isOn: Binding(
                    get: { source.enabled }, set: { systems.enable(source.id, $0) }
                ))
                LabeledContent("Source") { Text(source.location).textSelection(.enabled) }
                if source.local != nil {
                    LabeledContent("Automatic updates") {
                        Button("Link GitHub Repository…") { connection = Connection(local: source) }
                            .disabled(busy)
                    }
                }
                if let commit = source.commit {
                    LabeledContent("Revision", value: String(commit.prefix(10)))
                }
                if let issue = systems.issues[source.id] {
                    Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
                HStack {
                    if let url = source.local {
                        Button("Open in Tango") { open(url) }
                        Button("Locate…") { choose(replacing: source.id) }
                    }
                    if !source.isBuiltIn {
                        Button(source.remote == nil ? "Reload Library" : "Check for Updates") {
                            Task { await systems.reload(source.id) }
                        }.disabled(busy)
                    }
                    if busy { ProgressView().controlSize(.small) }
                    Spacer()
                    Button("Duplicate Library…") { create(copy: snapshot) }.disabled(snapshot == nil)
                }
            } footer: {
                if source.remote != nil { Text("Tango checks GitHub every 15 minutes. You choose when to update each prototype.") }
                else if source.isBuiltIn { Text("Duplicate this library to customize its components in Tango.") }
                else { Text("Save edits in Tango, then reload to refresh the library.") }
            }
            if let snapshot {
                ForEach(OpenDocuments.shared.all, id: \.entry.id) { open in
                    if !snapshot.changed(in: open.store).isEmpty {
                        LabeledContent(open.entry.name) {
                            Button("Update Available…") {
                                reviewingStore = open.store
                                review = snapshot
                            }
                        }
                    }
                }
                Section("Contents") {
                    if snapshot.groups.isEmpty {
                        Text("Create a component from selected views in the library document with ⌥⌘K, then save and reload.")
                    }
                    ForEach(snapshot.groups.indices, id: \.self) { index in
                        let group = snapshot.groups[index]
                        DisclosureGroup {
                            ForEach(group.components) { item in
                                Label(item.name, systemImage: "puzzlepiece.extension").help(item.summary ?? item.name)
                            }
                            ForEach(group.templates) { item in
                                LabeledContent(item.name, value: "Template").help(item.summary)
                            }
                        } label: {
                            LabeledContent(group.name, value: String(group.components.count + group.templates.count))
                        }
                    }
                }
            }
            if !source.isBuiltIn {
                Section {
                    Button("Remove from Tango", role: .destructive) {
                        do {
                            try systems.remove(source)
                            selection = DesignSystems.builtin.id
                        } catch { problem = error.localizedDescription }
                    }.disabled(busy)
                } footer: { Text("Removing a library leaves the source and your prototypes intact.") }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(source.name)
        .id(source.id)
    }

    private func open(_ url: URL) {
        NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, error in
            if let error { NSApp.presentError(error) }
        }
    }

    private func choose(replacing id: UUID? = nil) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.tangoLibrary]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            do {
                try await systems.add(url, replacing: id)
                selection = systems.sources.first { $0.local == url }?.id
            } catch { problem = error.localizedDescription }
        }
    }

    private func create(copy: LibrarySnapshot? = nil) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.tangoLibrary]
        panel.nameFieldStringValue = (copy.map { $0.name + " Copy" } ?? "Design System") + ".tangolibrary"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let name = url.deletingPathExtension().lastPathComponent
        do {
            guard !FileManager.default.fileExists(atPath: url.path),
                  !systems.sources.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
                throw DesignSystem.Problem.invalid("Choose an unused library name and location.")
            }
            let package = (copy?.package ?? DocumentPackage(document: .blank())).duplicatingLibrary(named: name)
            try package.libraryWrapper().write(to: url, options: .atomic, originalContentsURL: nil)
            let source = DesignSystems.Source(id: package.document.designSystem!.id, name: name, local: url)
            try systems.install(package, source: source)
            selection = source.id
            open(url)
        } catch { problem = error.localizedDescription }
    }
}

private struct ConnectRepository: View {
    let systems: DesignSystems
    let local: DesignSystems.Source?
    @Binding var selection: UUID?
    @Environment(\.dismiss) private var dismiss
    @State private var repo = ""
    @State private var branch = "main"
    @State private var path = ""
    @State private var token = ""
    @State private var problem: String?
    @State private var task: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Connect GitHub Repository").font(.title2.bold())
            if let local {
                Text("Tango will load \(local.name) from GitHub instead of the local folder. Your local files will stay in place. The package on GitHub must have the same library ID.")
                    .fixedSize(horizontal: false, vertical: true)
            }
            Form {
                TextField("Repository", text: $repo, prompt: Text("owner/repository"))
                TextField("Branch", text: $branch)
                TextField("Library path", text: $path, prompt: Text("Libraries/Market.tangolibrary"))
                SecureField("Access token", text: $token, prompt: Text("Optional for public repositories"))
            }.disabled(task != nil)
            Text("For private repositories, use a token with read access to repository contents. Tango stores it in Keychain and only downloads the library.")
                .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
            if let problem { Text(problem).foregroundStyle(.red) }
            HStack {
                if task != nil { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { task?.cancel(); dismiss() }.keyboardShortcut(.cancelAction)
                Button("Connect") {
                    problem = nil
                    task = Task {
                        defer { task = nil }
                        do {
                            let remote = try GitHubLibrary(repository: repo, branch: branch, path: path)
                            try await systems.connect(remote, token: token.isEmpty ? nil : token, replacing: local)
                            selection = systems.sources.first { $0.remote == remote }?.id
                            dismiss()
                        } catch { problem = error.localizedDescription }
                    }
                }.keyboardShortcut(.defaultAction).disabled(task != nil || repo.isEmpty || branch.isEmpty || path.isEmpty)
            }
        }.padding(24).frame(width: 490)
    }
}

struct LibraryReview: View {
    let store: DocumentStore
    let library: LibrarySnapshot
    @Environment(\.dismiss) private var dismiss
    @State private var error: String?

    var body: some View {
        let changes = library.changed(in: store)
        let blocked = changes.contains { library.conflict($0, store: store) != nil }
        VStack(alignment: .leading, spacing: 14) {
            Text("Update \(library.name)?").font(.title2.bold())
            Text("These changes apply together to this prototype. Your instance values and cables are preserved.")
                .fixedSize(horizontal: false, vertical: true)
            List(changes) { component in
                VStack(alignment: .leading) {
                    LabeledContent(component.name, value: "\(store.useCount(of: component.id)) uses")
                    if let conflict = library.conflict(component, store: store) {
                        Text(conflict).foregroundStyle(.orange)
                    } else if component.origin == nil {
                        Text("This older copy may contain local edits. Updating replaces its definition.").foregroundStyle(.orange)
                    } else if let new = library.offered.first(where: { $0.id == component.id }) {
                        Text(library.details(from: component, to: new, store: store)).foregroundStyle(.secondary)
                    }
                }.padding(.vertical, 4)
            }.frame(height: 190)
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Later") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply Update") {
                    do { try library.apply(to: store); dismiss() }
                    catch { self.error = error.localizedDescription }
                }.keyboardShortcut(.defaultAction).disabled(blocked || changes.isEmpty)
            }
        }.padding(24).frame(width: 480)
    }
}
