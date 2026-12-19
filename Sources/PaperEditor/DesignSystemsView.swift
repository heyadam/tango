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
    private struct Install: Identifiable {
        let id = UUID()
        let remote: GitHubLibrary
    }
    @State private var install: Install?
    @State private var connection: Connection?
    @State private var query = ""
    @State private var removing: DesignSystems.Source?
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
                .badge(source.enabled ? (systems.issues[source.id] == nil ? nil : Text("!")) : Text("Off"))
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
        .searchable(text: $query, placement: .toolbar, prompt: "Search this library")
        .onChange(of: selection) { query = "" }
        .confirmationDialog("Remove \(removing?.name ?? "library") from Tango?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), titleVisibility: .visible, presenting: removing) { source in
            Button("Remove from Tango", role: .destructive) {
                do {
                    try systems.remove(source)
                    selection = DesignSystems.builtin.id
                } catch { problem = error.localizedDescription }
            }
        } message: { source in
            Text(source.remote == nil
                 ? "The library file and your prototypes will stay on disk."
                 : "Tango will delete its cached copy and any saved token. Your prototypes and repository will stay intact.")
        }
        .onChange(of: systems.pendingLink, initial: true) { _, url in
            guard let url else { return }
            systems.pendingLink = nil
            do {
                let remote = try GitHubLibrary(installURL: url)
                if let existing = systems.sources.first(where: { $0.remote == remote }) {
                    selection = existing.id
                    query = ""
                    Task { await systems.reload(existing.id) }
                } else if install == nil {
                    install = Install(remote: remote)
                }
            } catch { problem = error.localizedDescription }
        }
        .sheet(item: $install) { link in
            InstallLibrarySheet(systems: systems, remote: link.remote, selection: $selection)
        }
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
        let updates = OpenDocuments.shared.all.filter { snapshot?.changed(in: $0.store).isEmpty == false }
        return Form {
            if let snapshot, !updates.isEmpty {
                Section("Updates for open prototypes") {
                    ForEach(updates, id: \.entry.id) { open in
                        LabeledContent(open.entry.name) {
                            Button("Update Available…") {
                                reviewingStore = open.store
                                review = snapshot
                            }
                        }
                    }
                }
            }
            Section {
                Toggle("Show in component pickers", isOn: Binding(
                    get: { source.enabled }, set: { systems.enable(source.id, $0) }
                ))
                if let remote = source.remote {
                    LabeledContent("Repository") {
                        Text(remote.repository).textSelection(.enabled)
                        ShareLibraryMenu(remote: remote).fixedSize()
                    }
                    Toggle("Automatically sync with GitHub", isOn: Binding(
                        get: { source.automatic != false }, set: { systems.setAutomatic(source.id, $0) }
                    )).disabled(!source.enabled)
                    LabeledContent("Branch", value: remote.branch)
                    LabeledContent("Library path") { Text(remote.path).textSelection(.enabled) }
                } else if let url = source.local {
                    LabeledContent("Location") {
                        Button(url.lastPathComponent) {
                            NSWorkspace.shared.activateFileViewerSelecting([url])
                        }.buttonStyle(.link).help("Show in Finder — " + url.path)
                    }
                }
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
                    if snapshot != nil { Text("Showing the last successful copy.").foregroundStyle(.secondary) }
                } else if let date = systems.lastChecked[source.id] {
                    LabeledContent(source.remote == nil ? "Reloaded" : "Last checked") {
                        Text(date.formatted(date: .abbreviated, time: .standard))
                    }
                }
                HStack {
                    if let url = source.local {
                        Button("Open in Tango") { open(url) }
                        Button("Locate…") { choose(replacing: source.id) }
                    }
                    Button(source.remote == nil ? "Reload Library" : "Check for Updates") {
                        Task { await systems.reload(source.id) }
                    }.disabled(busy)
                    if busy { ProgressView().controlSize(.small) }
                    Spacer()
                    Button("Duplicate Library…") { create(copy: snapshot) }.disabled(snapshot == nil)
                }
            } footer: {
                if !source.enabled { Text("This library is hidden. Automatic checks are paused. Existing components still work.") }
                else if source.checksAutomatically { Text("Tango checks GitHub every 15 minutes. You choose when to update each prototype.") }
                else if source.remote != nil { Text("Use Check for Updates to sync manually.") }
                else { Text("Save edits in Tango, then reload to refresh the library.") }
            }
            if let snapshot {
                LibraryContents(snapshot: snapshot, query: query)
            }
            if !source.isBuiltIn {
                Section {
                    Button("Remove from Tango…", role: .destructive) { removing = source }.disabled(busy)
                }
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

extension LibrarySnapshot {
    func items(in group: ComponentLibrary.Group, matching query: String) -> [LibraryItem] {
        let all = group.components.map { LibraryItem.component($0, shelf: name) } + group.templates.map(LibraryItem.template)
        let words = query.split(whereSeparator: \.isWhitespace)
        return all.filter { item in
            let text = [group.name, item.name, item.summary, item.categoryName].joined(separator: " ")
            return words.allSatisfy { text.localizedStandardContains(String($0)) }
        }
    }
}

private struct LibraryContents: View {
    let snapshot: LibrarySnapshot
    let query: String
    @State private var expanded: Set<Int> = [0]

    var body: some View {
        let searching = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let rows = snapshot.groups.map { snapshot.items(in: $0, matching: query) }
        let count = rows.reduce(0) { $0 + $1.count }
        Section {
            if rows.isEmpty {
                Label("Select views in the library document, press ⌥⌘K, then save and reload.",
                      systemImage: "puzzlepiece.extension").foregroundStyle(.secondary)
            } else if count == 0 {
                ContentUnavailableView.search(text: query)
            }
            ForEach(rows.indices, id: \.self) { i in
                if !rows[i].isEmpty {
                    if searching {
                        ForEach(rows[i]) { LibraryEntry(item: $0) }
                    } else {
                        DisclosureGroup(isExpanded: Binding(
                            get: { expanded.contains(i) },
                            set: { if $0 { expanded.insert(i) } else { expanded.remove(i) } }
                        )) {
                            ForEach(rows[i]) { LibraryEntry(item: $0) }
                        } label: {
                            LabeledContent(snapshot.groups[i].name, value: String(rows[i].count))
                        }
                    }
                }
            }
        } header: {
            if searching {
                Text(count == 1 ? "1 result" : "\(count) results")
            } else {
                let components = snapshot.offered.count
                let templates = snapshot.templates.count
                Text("\(components) \(components == 1 ? "component" : "components") · \(templates) \(templates == 1 ? "template" : "templates")")
            }
        }
    }
}

private struct LibraryEntry: View {
    let item: LibraryItem
    @State private var preview = false

    var body: some View {
        Button {
            preview = true
        } label: {
            HStack {
                if case .template = item {
                    Label(item.name, systemImage: "rectangle.3.group")
                    Text("Template").foregroundStyle(.secondary).font(.caption)
                } else {
                    Label(item.name, systemImage: "puzzlepiece.extension")
                }
                Spacer()
                Image(systemName: "eye").foregroundStyle(.secondary)
            }
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Preview \(item.name)")
        .help("Preview \(item.name) and inspect its ports")
        .popover(isPresented: $preview) {
            ScrollView {
                LibraryDetail(item: item).frame(maxWidth: .infinity, alignment: .leading).padding(20)
            }.frame(width: 390, height: 420)
        }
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
    @State private var authenticate = false
    @State private var problem: String?
    @State private var task: Task<Void, Never>?

    private var hasLibraryPath: Bool {
        path.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix(".tangolibrary")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Connect GitHub Repository").font(.title2.bold())
            if let local {
                Text("Tango will follow the GitHub copy of \(local.name). Your local files stay in place. Both copies must have the same library ID.")
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("Paste the GitHub link to a .tangolibrary folder, or enter the repository, branch and path separately.")
                .fixedSize(horizontal: false, vertical: true)
            Form {
                TextField("Repository", text: $repo, prompt: Text("owner/repository or GitHub link"))
                    .onChange(of: repo) { _, value in
                        guard let link = GitHubLibrary.folderLink(value, branch: branch) else { return }
                        repo = link.repository
                        branch = link.branch
                        path = link.path
                    }
                TextField("Branch", text: $branch)
                TextField("Library path", text: $path, prompt: Text("Libraries/Market.tangolibrary"))
                Toggle("Use an access token", isOn: $authenticate)
                if authenticate {
                    SecureField("Access token", text: $token)
                }
            }
            .disabled(task != nil)
            .onAppear { if path.isEmpty { path = local?.local?.lastPathComponent ?? "" } }
            Text(authenticate
                 ? "Use a token with read access to repository contents. Tango saves it in Keychain."
                 : "Private repositories require an access token. Tango only downloads the library. You approve changes to each prototype.")
                .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            } else if !path.isEmpty && !hasLibraryPath {
                Text("The path must end with .tangolibrary.").foregroundStyle(.orange)
            }
            HStack {
                if task != nil { ProgressView("Downloading library…").controlSize(.small) }
                Spacer()
                Button("Cancel") { task?.cancel(); dismiss() }.keyboardShortcut(.cancelAction)
                Button("Connect") {
                    problem = nil
                    task = Task {
                        defer { task = nil }
                        do {
                            let remote = try GitHubLibrary(repository: repo, branch: branch, path: path)
                            try await systems.connect(remote, token: authenticate ? token.trimmingCharacters(in: .whitespacesAndNewlines) : nil, replacing: local)
                            selection = systems.sources.first { $0.remote == remote }?.id
                            dismiss()
                        } catch { problem = error.localizedDescription }
                    }
                }.keyboardShortcut(.defaultAction)
                    .disabled(task != nil || repo.isEmpty || branch.isEmpty || !hasLibraryPath
                              || (authenticate && token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
            }
        }.padding(24).frame(width: 500)
            .onChange(of: [repo, branch, path, token]) { problem = nil }
            .interactiveDismissDisabled(task != nil)
    }
}

struct LibraryReview: View {
    let store: DocumentStore
    let library: LibrarySnapshot
    @Environment(\.dismiss) private var dismiss
    @State private var error: String?

    var body: some View {
        let changes = library.changed(in: store)
        let localPorts = LibraryAssetPorts(store.assets.isEmpty ? [] : store.fullDocument.components)
        let conflicts = changes.reduce(into: [ComponentID: String]()) { result, component in
            result[component.id] = library.conflict(component, store: store, localPorts: localPorts)
        }
        let prototype = OpenDocuments.shared.all.first { $0.store === store }?.entry.name ?? "this prototype"
        let count = changes.count
        VStack(alignment: .leading, spacing: 14) {
            Text("Update \(library.name)?").font(.title2.bold())
            Text("\(count) \(count == 1 ? "component" : "components") in \(prototype)")
                .font(.headline).foregroundStyle(.secondary)
            if !conflicts.isEmpty {
                Label("Resolve the highlighted conflicts before applying this update.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Your values and cables stay in place. You can undo the entire update in one step.")
                    .fixedSize(horizontal: false, vertical: true)
            }
            List(changes) { component in
                VStack(alignment: .leading) {
                    let uses = store.useCount(of: component.id)
                    LabeledContent(component.name, value: uses == 1 ? "1 use" : "\(uses) uses").fontWeight(.medium)
                    if let conflict = conflicts[component.id] {
                        Text(conflict).foregroundStyle(.orange)
                    } else if let new = library.definitions.first(where: { $0.id == component.id }) {
                        if component.origin == nil {
                            Text("This older copy may contain local edits. Updating replaces its definition.").foregroundStyle(.orange)
                        }
                        Text(library.details(from: component, to: new, store: store)).foregroundStyle(.secondary)
                    }
                }.padding(.vertical, 4)
            }.frame(height: min(320, max(100, CGFloat(count) * 90)))
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Later") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply Update") {
                    do { try library.apply(to: store); dismiss() }
                    catch { self.error = error.localizedDescription }
                }.keyboardShortcut(.defaultAction).disabled(!conflicts.isEmpty || changes.isEmpty)
            }
        }.padding(24).frame(width: 480)
    }
}
