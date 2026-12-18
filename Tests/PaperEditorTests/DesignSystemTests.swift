import Foundation
import AppKit
import Testing
import PaperModel
import PaperGallery
import PaperEngine
@testable import PaperEditor

@MainActor
struct DesignSystemTests {
    private func install(_ package: DocumentPackage, in store: DocumentStore) throws -> LibrarySnapshot {
        let system = try #require(package.document.designSystem)
        try store.designSystems.install(package, source: .init(id: system.id, name: system.name))
        return try #require(store.designSystems.loaded[system.id])
    }

    @Test func duplicateIsAnEditableIndependentPackage() throws {
        let original = ComponentLibrary.bundled
        let duplicate = original.duplicatingLibrary(named: "Market")
        let wrapper = try duplicate.libraryWrapper()
        let loaded = try PaperDocument.package(from: wrapper, contentType: .tangoLibrary)
        #expect(loaded.document == duplicate.document)
        #expect(loaded.document.designSystem?.id != original.document.designSystem?.id)
        #expect(Set(original.document.components.map(\.id)).isDisjoint(with: loaded.document.components.map(\.id)))
        #expect(loaded.document.screen.flattened.compactMap(\.component).allSatisfy { loaded.document.component($0.id) != nil })
        let store = DocumentStore()
        store.designSystems = DesignSystems()
        let library = try install(loaded, in: store)
        #expect(library.offered.count == 23)
        #expect(library.templates.count == 5)
        let template = try #require(library.templates.first { $0.name == "List Section" })
        let section = try #require(store.insertTemplate(template))
        let row = try #require(store.fullDocument.layer(section)?.children[1].children.first?.component)
        #expect(store.fullDocument.component(row.id)?.library == "Market")
        let tools = AssistantToolbox(store: store)
        func add(_ name: String) -> AssistantToolResult {
            tools.call("edit_document", input: ["operations": [["op": "insert_component", "component": name]]])
        }
        #expect(add("Button").isError)
        #expect(!add("Market/Button").isError)
        #expect(!add("iOS/Button").isError)
        let buttons = store.fullDocument.components.filter { $0.name == "Button" }
        #expect(buttons.count == 2)
        #expect(library.changed(in: store).isEmpty)
        store.designSystems.enable(library.id, false)
        #expect(store.componentShelves.map(\.name) == ["iOS"])
        #expect(store.fullDocument.components.contains { $0.library == "Market" })
    }

    @Test func refreshWaitsForReviewAndUndoRestoresAssetsAndCables() throws {
        var source = ComponentLibrary.bundled.duplicatingLibrary(named: "Market")
        let index = try #require(source.document.components.firstIndex { $0.name == "Button" })
        var picture = Layer.new(.image, name: "Mark")
        picture.set(.image, .text("mark.png"))
        source.document.components[index].root.children.append(picture)
        source.assets["mark.png"] = Data([1])
        let button = source.document.components[index]
        var root = Layer.new(.view, name: "Row")
        root.children = [button.instance()]
        let row = ComponentDefinition(name: "Row", root: root)
        source.document.components.append(row)
        source.document.normalize()
        let store = DocumentStore()
        store.designSystems = DesignSystems()
        store.assets["mark.png"] = Data([0])
        let old = try install(source, in: store)
        let rowDefinition = try #require(old.offered.first { $0.id == row.id })
        let rowUse = try #require(store.insertComponent(rowDefinition))
        let buttonDefinition = try #require(old.offered.first { $0.id == button.id })
        let buttonUse = try #require(store.insertComponent(buttonDefinition))
        let title = try #require(button.input(named: "Title"))
        store.setComponentInput(title, of: buttonUse, to: .text("Pay $24"))
        let tap = try #require(button.output(named: "Tap"))
        let patch = try #require(store.componentPatch(for: buttonUse))
        let toggle = store.addPatch("switch")
        let destination = PortRef(node: toggle, port: "flip")
        #expect(store.connect(from: PortRef(node: patch.id, port: tap), to: destination))
        let before = store.snapshot
        let files = store.assets
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        source.assets["mark.png"] = Data([2])
        source.document.components[index].summary = "Faster press"
        let next = try install(source, in: store)
        #expect(store.fullDocument == before.wholeDocument)
        #expect(store.assets == files)
        #expect(next.changed(in: store).map(\.id) == [button.id])
        #expect(next.changed(in: DocumentStore(package: store.package)).count == 1)
        undo.beginUndoGrouping()
        try next.apply(to: store)
        undo.endUndoGrouping()
        #expect(next.changed(in: store).isEmpty)
        #expect(store.fullDocument.layer(buttonUse)?.component?.inputs[title] == .text("Pay $24"))
        #expect(store.fullDocument.graph.connection(into: destination)?.from.port == tap)
        #expect(store.assets["mark.png"] == Data([0]))
        #expect(store.assets.values.contains(Data([2])))
        let archive = try store.package.archived()
        let shared = try DocumentPackage(archive: archive)
        let runtime = Runtime(document: shared.document)
        runtime.tick(dt: 0)
        #expect(runtime.resolved.find(rowUse)?.children.first?.children.count == button.root.children.count)
        undo.undo()
        #expect(store.fullDocument == before.wholeDocument)
        #expect(store.assets == files)
        #expect(next.changed(in: store).count == 1)
        undo.redo()
        #expect(next.changed(in: store).isEmpty)
        source.document.components[index].graph.nodes.removeAll { $0.id.uuidString == tap }
        let broken = try install(source, in: store)
        let unchanged = store.fullDocument
        #expect(throws: DesignSystem.Problem.self) { try broken.apply(to: store) }
        #expect(store.fullDocument == unchanged)
    }

    @Test func githubFetchIsPinnedAndRejectsInvalidFiles() async throws {
        let remote = try GitHubLibrary(repository: "https://github.com/example/team.git", branch: "design/main", path: "Shared/Our Kit.tangolibrary")
        let sha = String(repeating: "a", count: 40)
        let ref = Data("{\"object\":{\"sha\":\"\(sha)\"}}".utf8)
        var source = PaperModel.Document.blank()
        source.designSystem = DesignSystem(name: "Test")
        source.components = [ComponentDefinition(name: "A", root: Layer.new(.view, name: "Root"))]
        source.normalize()
        let package = DocumentPackage(document: source, assets: ["dot.png": Data([1,2])])
        let files = try #require(try package.libraryWrapper().fileWrappers)
        let contents: [String: Data] = files.reduce(into: [:]) { all, pair in
            if pair.value.isDirectory {
                for (name, file) in pair.value.fileWrappers ?? [:] { all[pair.key + "/" + name] = file.regularFileContents }
            } else { all[pair.key] = pair.value.regularFileContents }
        }
        let fetched = try await remote.fetch(after: nil, token: nil) { request, _ in
            let url = try #require(request.url)
            if url.host == "api.github.com" {
                #expect(url.path == "/repos/example/team/git/ref/heads/design/main")
                return ref
            }
            #expect(url.host == "raw.githubusercontent.com")
            let prefix = "/example/team/\(sha)/Shared/Our Kit.tangolibrary/"
            #expect(url.path.hasPrefix(prefix))
            return try #require(contents[String(url.path.dropFirst(prefix.count))])
        }
        #expect(fetched?.1.document.components == source.components)
        #expect(fetched?.1.assets == package.assets)
        let privateCopy = try await remote.fetch(after: nil, token: "test-token") { request, _ in
            let url = try #require(request.url)
            #expect(url.host == "api.github.com")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-token")
            if url.path == "/repos/example/team/git/ref/heads/design/main" { return ref }
            let prefix = "/repos/example/team/contents/Shared/Our Kit.tangolibrary/"
            #expect(url.path.hasPrefix(prefix))
            #expect(url.query == "ref=" + sha)
            #expect(request.value(forHTTPHeaderField: "Accept") == "application/vnd.github.raw+json")
            return try #require(contents[String(url.path.dropFirst(prefix.count))])
        }
        #expect(privateCopy?.1.document == fetched?.1.document)
        #expect(privateCopy?.1.assets == package.assets)
        let unchanged = try await remote.fetch(after: sha, token: nil) { _, _ in ref }
        #expect(unchanged == nil)
        #expect(throws: DesignSystem.Problem.self) {
            try GitHubLibrary(repository: "owner/repo", branch: "main", path: "../bad.tangolibrary")
        }
        var malformed = try #require(contents["library.json"])
        malformed = Data(String(decoding: malformed, as: UTF8.self).replacingOccurrences(of: "dot.png", with: "../dot.png").utf8)
        #expect(throws: DesignSystem.Problem.self) { try DesignSystem.Manifest.read(malformed) }
    }
}

extension DesignSystemTests {
    @Test func localReloadKeepsLastGoodVersionAndProtectsLocalEdits() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "Market.tangolibrary")
        var source = PaperModel.Document.blank()
        let system = DesignSystem(name: "Market")
        source.designSystem = system
        let first = ComponentDefinition(name: "Badge", root: Layer.new(.view, name: "Body"))
        source.components = [first]
        source.normalize()
        func save() throws {
            try DocumentPackage(document: source).libraryWrapper().write(to: url, options: .atomic, originalContentsURL: nil)
        }
        try save()
        let store = DocumentStore()
        let catalog = DesignSystems()
        store.designSystems = catalog
        try await catalog.add(url)
        let initial = try #require(catalog.loaded[system.id]?.offered.first)
        #expect(store.insertComponent(initial) != nil)
        store.renameComponent(first.id, to: "My local version")
        source.components[0].summary = "New from team"
        try save()
        await catalog.reload(system.id)
        let updated = try #require(catalog.loaded[system.id])
        #expect(updated.changed(in: store).count == 1)
        #expect(throws: DesignSystem.Problem.self) { try updated.apply(to: store) }
        #expect(store.fullDocument.component(first.id)?.name == "My local version")
        try Data("bad json".utf8).write(to: url.appending(path: "library.json"))
        await catalog.reload(system.id)
        #expect(catalog.issues[system.id] != nil)
        #expect(catalog.loaded[system.id]?.offered.first?.summary == "New from team")
        let registration = try #require(catalog.sources.first { $0.id == system.id })
        let remote = try GitHubLibrary(repository: "example/team", branch: "main", path: "Market.tangolibrary")
        #expect(throws: DesignSystem.Problem.self) {
            try catalog.subscription(to: DesignSystem(name: system.name), remote: remote, sha: "revision",
                                     authenticated: false, replacing: registration)
        }
        let linked = try catalog.subscription(to: system, remote: remote, sha: "revision",
                                              authenticated: false, replacing: registration)
        #expect(linked.local == nil)
        #expect(linked.id == system.id)
        #expect(linked.remote == remote)
        try catalog.remove(registration)
        #expect(FileManager.default.fileExists(atPath: url.path))
        #expect(store.fullDocument.component(first.id) != nil)
    }

    @Test func libraryTokensTravelWithInstances() throws {
        var source = PaperModel.Document.blank()
        source.designSystem = DesignSystem(name: "Numbers")
        let name: Value = .text("Radius")
        source.graph.add(PatchNode(kind: "broadcast", inputs: ["name": name, "value": .number(13)], valueType: .number))
        let root = Layer.new(.view, name: "Pill")
        let receiver = PatchNode(kind: "receive", inputs: ["name": name], valueType: .number)
        let view = PatchNode.view(of: root.id)
        var graph = Graph(nodes: [view, receiver])
        graph.connect(from: PortRef(node: receiver.id, port: "value"), to: PortRef(node: view.id, port: "cornerRadius"))
        source.components = [ComponentDefinition(name: "Pill", root: root, graph: graph)]
        let stored = try DocumentPackage(document: source).libraryWrapper()
        let package = try DocumentPackage(library: stored)
        let store = DocumentStore()
        store.designSystems = DesignSystems()
        let library = try install(package, in: store)
        let item = try #require(library.offered.first)
        let instance = try #require(store.insertComponent(item))
        let runtime = Runtime(document: store.fullDocument)
        runtime.tick(dt: 0)
        #expect(runtime.resolved.find(instance)?.value(.cornerRadius) == .number(13))
    }
}

extension DesignSystemTests {
    @Test func sizeLimitIncludesMetadataBeforeSaving() throws {
        var doc = PaperModel.Document.blank()
        doc.designSystem = DesignSystem(name: "Size")
        let data = Data(count: 1 << 20)
        let assets = Dictionary(uniqueKeysWithValues: (0..<256).map { (String($0), data) })
        let package = DocumentPackage(document: doc, assets: assets)
        #expect(throws: DesignSystem.Problem.self) { try package.libraryWrapper() }
    }

    @Test func nestedImageOverrideTracksBytesWithoutRenamingText() throws {
        var source = PaperModel.Document.blank()
        source.designSystem = DesignSystem(name: "Photos")
        let image = Layer.new(.image, name: "Photo")
        let view = PatchNode.view(of: image.id)
        let photo = PatchNode(kind: PatchKind.componentInput, name: "Photo", valueType: .text)
        let label = PatchNode(kind: PatchKind.componentInput, name: "Label", valueType: .text)
        var graph = Graph(nodes: [view, photo, label])
        graph.connect(from: PortRef(node: photo.id, port: "value"), to: PortRef(node: view.id, port: "image"))
        let avatar = ComponentDefinition(name: "Avatar", root: Layer(name: "Avatar", kind: .view, children: [image]), graph: graph)
        let use = avatar.instance(inputs: [photo.id.uuidString: .text("avatar.png"), label.id.uuidString: .text("avatar.png")])
        let row = ComponentDefinition(name: "Row", root: Layer(name: "Row", kind: .view, children: [use]))
        source.components = [row, avatar]
        source.normalize()
        let store = DocumentStore()
        store.designSystems = DesignSystems()
        store.assets["avatar.png"] = Data([0])
        var package = DocumentPackage(document: source, assets: ["avatar.png": Data([1])])
        let library = try install(package, in: store)
        _ = try #require(store.insertComponent(library.offered[0]))
        func override(_ node: PatchNode) -> Value? {
            store.fullDocument.component(row.id)?.root.find(use.id)?.component?.inputs[node.id.uuidString]
        }
        #expect(override(photo) == .text("avatar 2.png"))
        #expect(override(label) == .text("avatar.png"))
        #expect(store.assets["avatar 2.png"] == Data([1]))
        package.assets["avatar.png"] = Data([2])
        let next = try install(package, in: store)
        #expect(next.changed(in: store).map(\.id) == [row.id])
        try next.apply(to: store)
        #expect(override(photo) == .text("avatar 3.png"))
        #expect(override(label) == .text("avatar.png"))
        #expect(store.assets["avatar 3.png"] == Data([2]))
        #expect(store.assets["avatar.png"] == Data([0]))
        #expect(next.changed(in: store).isEmpty)
    }

    @Test func privateDependencyUpdatesThroughItsWrappingLibrary() throws {
        var source = PaperModel.Document.blank()
        source.designSystem = DesignSystem(name: "Team")
        var inner = ComponentDefinition(name: "Pill", root: Layer.new(.view, name: "Pill"))
        inner.library = "Base"
        inner.origin = LibraryOrigin(libraryID: UUID(), revision: "original", localRevision: "original")
        let row = ComponentDefinition(name: "Row", root: Layer(name: "Row", kind: .view, children: [inner.instance()]))
        source.components = [row, inner]
        source.normalize()
        let store = DocumentStore()
        store.designSystems = DesignSystems()
        let library = try install(DocumentPackage(document: source), in: store)
        #expect(library.offered.map(\.id) == [row.id])
        _ = try #require(store.insertComponent(library.offered[0]))
        source.components[1].root.set(.cornerRadius, .number(27))
        let next = try install(DocumentPackage(document: source), in: store)
        #expect(next.changed(in: store).map(\.id) == [inner.id])
        #expect(store.fullDocument.component(inner.id)?.root.value(.cornerRadius) != .number(27))
        try next.apply(to: store)
        #expect(store.fullDocument.component(inner.id)?.root.value(.cornerRadius) == .number(27))
        #expect(next.changed(in: store).isEmpty)
    }

    @Test func imageDefaultsAreCopiedRenamedAndTracked() throws {
        var source = PaperModel.Document.blank()
        source.designSystem = DesignSystem(name: "Photos")
        let img = Layer.new(.image, name: "Photo")
        let root = Layer(name: "Avatar", kind: .view, children: [img])
        let view = PatchNode.view(of: img.id)
        let input = PatchNode(kind: PatchKind.componentInput, inputs: ["value": .text("avatar.png")], valueType: .text)
        var graph = Graph(nodes: [view, input])
        graph.connect(from: PortRef(node: input.id, port: "value"), to: PortRef(node: view.id, port: "image"))
        source.components = [ComponentDefinition(name: "Avatar", root: root, graph: graph)]
        source.normalize()
        let store = DocumentStore()
        store.designSystems = DesignSystems()
        store.assets["avatar.png"] = Data([0])
        var package = DocumentPackage(document: source, assets: ["avatar.png": Data([1])])
        let lib = try install(package, in: store)
        let instance = try #require(store.insertComponent(lib.offered[0]))
        let run = Runtime(document: store.fullDocument)
        run.tick(dt: 0)
        #expect(run.resolved.find(instance)?.children.first?.value(.image) == .text("avatar 2.png"))
        #expect(store.assets["avatar.png"] == Data([0]))
        #expect(store.assets["avatar 2.png"] == Data([1]))
        package.assets["avatar.png"] = Data([2])
        let next = try install(package, in: store)
        #expect(next.changed(in: store).count == 1)
        try next.apply(to: store)
        #expect(store.assets["avatar 3.png"] == Data([2]))
        #expect(next.changed(in: store).isEmpty)
    }

    @Test func nestedBroadcastOverridesTheLibraryDefault() throws {
        var source = PaperModel.Document.blank()
        source.designSystem = DesignSystem(name: "Numbers")
        let name: Value = .text("Radius")
        source.graph.add(PatchNode(kind: "broadcast", inputs: ["name": name, "value": .number(13)], valueType: .number))
        let root = Layer.new(.view, name: "Pill")
        let receiver = PatchNode(kind: "receive", inputs: ["name": name], valueType: .number)
        let view = PatchNode.view(of: root.id)
        var graph = Graph(nodes: [view, receiver])
        graph.connect(from: PortRef(node: receiver.id, port: "value"), to: PortRef(node: view.id, port: "cornerRadius"))
        source.components = [ComponentDefinition(name: "Pill", root: root, graph: graph)]
        let local = PatchNode(kind: "broadcast", inputs: ["name": name, "value": .number(27)], valueType: .number)
        let row = Layer(name: "Row", kind: .view, children: [source.components[0].instance()])
        let outer = ComponentDefinition(name: "Row", root: row, graph: Graph(nodes: [local]))
        source.components.append(outer)
        let example = outer.instance()
        source.screen.children.append(example)
        source.normalize()
        let before = Runtime(document: source)
        for _ in 0..<3 { before.tick(dt: 0.01) }
        #expect(before.resolved.find(example.id)?.children.first?.value(.cornerRadius) == .number(27))
        let stored = try DocumentPackage(document: source).libraryWrapper()
        let package = try DocumentPackage(library: stored)
        let store = DocumentStore()
        store.designSystems = DesignSystems()
        let library = try install(package, in: store)
        let item = try #require(library.offered.last)
        let instance = try #require(store.insertComponent(item))
        let direct = try #require(store.insertComponent(library.offered[0]))
        let runtime = Runtime(document: try DocumentPackage(archive: store.package.archived()).document)
        for _ in 0..<3 { runtime.tick(dt: 0.01) }
        #expect(runtime.resolved.find(instance)?.children.first?.value(.cornerRadius) == .number(27))
        #expect(runtime.resolved.find(direct)?.value(.cornerRadius) == .number(13))
    }

    @Test func newParentRequiresReviewOfPendingDependency() throws {
        var source = PaperModel.Document.blank()
        source.designSystem = DesignSystem(name: "Team")
        let pill = Layer.new(.view, name: "Pill")
        let inner = ComponentDefinition(name: "Pill", root: pill)
        source.components = [inner]
        source.normalize()
        let store = DocumentStore()
        store.designSystems = DesignSystems()
        let old = try install(DocumentPackage(document: source), in: store)
        _ = try #require(store.insertComponent(old.offered[0]))
        let input = PatchNode(kind: PatchKind.componentInput, inputs: ["value": .number(16)], valueType: .number)
        let view = try #require(source.components[0].graph.nodes.first { $0.layerID == pill.id })
        source.components[0].graph.add(input)
        source.components[0].graph.connect(from: PortRef(node: input.id, port: "value"), to: PortRef(node: view.id, port: "cornerRadius"))
        let use = inner.instance(inputs: [input.id.uuidString: .number(27)])
        let parent = ComponentDefinition(name: "Row", root: Layer(name: "Row", kind: .view, children: [use]))
        source.components.append(parent)
        let sample = parent.instance()
        source.screen.children.append(sample)
        let template = DesignSystem.Template(root: sample.id, summary: "Example", placement: nil, contentName: nil)
        source.designSystem?.sections = [.init(name: "Templates", components: [], templates: [template])]
        source.normalize()
        func radius(_ doc: PaperModel.Document, _ id: UUID) -> Value? {
            let run = Runtime(document: doc)
            for _ in 0..<3 { run.tick(dt: 0.01) }
            return run.resolved.find(id)?.children.first?.value(.cornerRadius)
        }
        #expect(radius(source, sample.id) == .number(27))
        let next = try install(DocumentPackage(document: source), in: store)
        #expect(next.changed(in: store).count == 1)
        let latest = try #require(next.offered.last)
        let before = store.fullDocument
        let example = try #require(next.templates.first)
        #expect(store.insertTemplate(example) == nil)
        #expect(store.reviewingLibrary?.id == next.id)
        store.reviewingLibrary = nil
        #expect(store.insertComponent(latest) == nil)
        #expect(store.reviewingLibrary?.id == next.id)
        store.reviewingLibrary = nil
        #expect(store.fullDocument == before)
        try next.apply(to: store)
        let row = try #require(store.insertComponent(latest))
        #expect(radius(store.fullDocument, row) == .number(27))
    }
}

extension DesignSystemTests {
    @Test func pastedGitHubFolderLinksKeepEditableFields() throws {
        let url = "https://github.com/example/design/tree/main/Team%20UI/Market.tangolibrary/?tab=readme"
        let folder = try #require(GitHubLibrary.folderLink(url, branch: "main"))
        #expect(folder.repository == "example/design")
        #expect(folder.branch == "main")
        #expect(folder.path == "Team UI/Market.tangolibrary")
        let feature = url.replacingOccurrences(of: "/main/", with: "/feature/controls/")
        #expect(GitHubLibrary.folderLink(feature, branch: "feature/controls")?.path == folder.path)
        #expect(GitHubLibrary.folderLink("https://github.com/example/design", branch: "main") == nil)
        #expect(GitHubLibrary.folderLink(url.replacingOccurrences(of: "github.com", with: "example.org"), branch: "main") == nil)
    }

    @Test func catalogSearchIncludesTemplatesAndMatchesAcrossGroupAndName() throws {
        let store = DocumentStore()
        let library = try #require(store.designLibraries.first { $0.id == DesignSystems.builtin.id })
        func results(_ query: String) -> [PaperEditor.LibraryItem] {
            library.groups.flatMap { library.items(in: $0, matching: query) }
        }
        #expect(results("  ").count == 28)
        #expect(results("BUTTON controls").contains { $0.name == "Button" })
        #expect(results("template sheet").contains { $0.name == "Sheet" })
        #expect(results("unmatched123").isEmpty)
    }
}

extension DesignSystemTests {
    @Test func installLinksRoundTripAndRejectUnexpectedFields() throws {
        let remote = try GitHubLibrary(repository: "example/team", branch: "design/v2",
                                       path: "A + B/Color (#1)&é.tangolibrary")
        #expect(try GitHubLibrary(installURL: #require(URL(string: remote.deepLink))) == remote)
        #expect(remote.badge.contains(remote.installLink))
        #expect(remote.installLink.contains("%2B"))
        #expect(remote.installLink.contains("%26"))
        let basic = "tango://install?repo=heyadam/tango-ios&path=iOS.tangolibrary"
        #expect(try GitHubLibrary(installURL: #require(URL(string: basic))) == .official)
        for invalid in [basic + "&token=secret", basic + "&path=other.tangolibrary", basic + "#other",
                        basic + "&branch=..", basic.replacingOccurrences(of: "install?", with: "other?"),
                        basic.replacingOccurrences(of: "iOS.", with: "%2E%2E%2FiOS.")] {
            let url = try #require(URL(string: invalid))
            #expect(throws: DesignSystem.Problem.self) { try GitHubLibrary(installURL: url) }
        }
    }

    @Test func officialSourceRetainsItsIdentityAndHonorsManualSync() throws {
        let store = DocumentStore()
        let systems = DesignSystems()
        store.designSystems = systems
        let source = try #require(systems.sources.first)
        #expect(source.remote == .official)
        #expect(source.commit == ComponentLibrary.bundledCommit)
        #expect(source.checksAutomatically)
        systems.setAutomatic(source.id, false)
        #expect(!systems.sources[0].checksAutomatically)
        #expect(store.designLibraries.count == 1)
        var impostor = source
        impostor.remote = try GitHubLibrary(repository: "someone/clone", branch: "main", path: "iOS.tangolibrary")
        #expect(throws: DesignSystem.Problem.self) { try systems.install(ComponentLibrary.bundled, source: impostor) }
        try systems.install(ComponentLibrary.bundled, source: systems.sources[0])
        #expect(store.designLibraries.count == 1)
        #expect(store.insertComponent(DesignSystems.builtin.offered[0]) != nil)
    }

    /// Optional integration check against a freshly generated template and the public mirror.
    @Test func liveStarterWhenRequested() async throws {
        guard let path = ProcessInfo.processInfo.environment["TANGO_TEST_STARTER"] else { return }
        let package = try DocumentPackage(libraryAt: URL(fileURLWithPath: path))
        let store = DocumentStore()
        store.designSystems = DesignSystems()
        let installed = try install(package, in: store)
        #expect(installed.offered.count == 23)
        #expect(installed.templates.count == 5)
        #expect(store.insertComponent(installed.offered[0]) != nil)
        let result = try await GitHubLibrary.official.fetch(after: nil, token: nil)
        let (_, live) = try #require(result)
        #expect(live.document.designSystem?.id == ComponentLibrary.bundled.document.designSystem?.id)
        #expect(live.document.components.count >= 23)
        try store.designSystems.install(live, source: store.designSystems.sources[0])
        #expect(store.designLibraries.count == 2)
    }
}
