import Foundation
import Testing
import PaperEngine
import PaperGallery
import PaperHost
import PaperModel
@testable import PaperEditor

/// Inserting a gallery pattern into an open document (spec 7.11): every pattern, into a
/// blank document and into one that already holds views, patches, files and a tool.
@MainActor
@Suite struct PatternInsertTests {
    nonisolated static let patterns = Gallery.items.filter { $0.section == .patterns }.map(\.id)

    func makeStore(_ package: DocumentPackage = DocumentPackage()) -> (DocumentStore, UndoManager) {
        let store = DocumentStore(package: package)
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        return (store, undo)
    }

    func step(_ undo: UndoManager, _ body: () throws -> Void) rethrows {
        undo.beginUndoGrouping()
        defer { undo.endUndoGrouping() }
        try body()
    }

    /// A document someone has been working in: a view showing a picture, one whose movie
    /// has the name of the Video Scrubbing clip but other bytes, a patch, a comment and a
    /// tool with a control.
    func busyStore() -> (DocumentStore, UndoManager) {
        let (store, undo) = makeStore()
        step(undo) {
            let photo = store.addLayer(.view, frame: CGRect(x: 20, y: 40, width: 120, height: 80), name: "Photo")
            let picture = store.addAsset(Data("not a picture".utf8), named: "photo.png")
            store.setProperty(.image, of: photo, to: .text(picture))
            let clip = store.addAsset(Data("another clip".utf8), named: "Sunset.mov")
            let movie = store.addLayer(.view, frame: CGRect(x: 20, y: 200, width: 120, height: 80), name: "Movie")
            store.setProperty(.video, of: movie, to: .text(clip))
            let spring = store.addPatch("spring", home: nil)
            _ = store.addComment(at: Point2(x: 40, y: 40), text: "Mine")
            let tool = store.addTool(named: "Card")
            store.addControl(PatchKind.slider, to: tool, label: "Bounce", drives: [PortRef(node: spring, port: "response")])
        }
        return (store, undo)
    }

    @Test(arguments: patterns) func insertsIntoABlankDocument(_ id: String) throws {
        let item = try #require(Gallery.item(id))
        let (store, undo) = makeStore()
        try checkInsert(item, into: store, undo: undo)
        // No id of the pattern's own views, patches, comments or tools is left anywhere.
        let pattern = item.make()
        let ids = pattern.screen.flattened.map(\.id.uuidString) + pattern.graph.nodes.map(\.id.uuidString)
            + pattern.graph.comments.map(\.id.uuidString) + pattern.graph.tools.map(\.id.uuidString)
        let json = try #require(String(data: JSONEncoder().encode(store.fullDocument), encoding: .utf8))
        #expect(ids.filter { json.contains($0) }.isEmpty)
    }

    /// Into a copy of itself, as Open Copy makes one: its screens, components and files are
    /// already there, and undo leaves them be.
    @Test(arguments: patterns) func insertsIntoACopyOfItself(_ id: String) throws {
        let item = try #require(Gallery.item(id))
        let (store, undo) = makeStore(item.package())
        try checkInsert(item, into: store, undo: undo)
    }

    @Test(arguments: patterns) func insertsIntoADocumentWithWorkInIt(_ id: String) throws {
        let item = try #require(Gallery.item(id))
        let (store, undo) = busyStore()
        let before = store.fullDocument
        try checkInsert(item, into: store, undo: undo)
        // What was there is all still there, in a screen of its own.
        let mine = before.screen.flattened.filter { $0.id != before.screen.id }.map(\.id)
        #expect(mine.allSatisfy { store.document.layer($0) != nil })
        #expect(before.graph.nodes.allSatisfy { store.document.graph.node($0.id) != nil })
        #expect(store.document.graph.tools.first?.id == before.graph.tools.first?.id)
        #expect(store.document.graph.comments.contains { $0.text == "Mine" })
    }

    /// Inserts `item`, checks the result holds together and runs, then that undo takes all of
    /// it away (files too) and redo brings it back.
    func checkInsert(_ item: GalleryItem, into store: DocumentStore, undo: UndoManager) throws {
        let package = item.package()
        let pattern = package.document
        let before = store.fullDocument
        let beforeAssets = store.assets
        var screens: [LayerID] = []
        try step(undo) { screens = try store.insertPattern(item) }

        let expected = pattern.screen.pages.isEmpty ? 1 : pattern.screen.pages.count
        #expect(screens.count == expected)
        #expect(store.selectedLayers == Set(screens))
        let document = store.fullDocument
        #expect(screens.allSatisfy { document.layer($0)?.isPage == true })
        if pattern.screen.pages.isEmpty {
            #expect(document.layer(screens[0])?.name.hasPrefix(item.title) == true)
            #expect(document.layer(screens[0])?.value(.fill) == pattern.screen.value(.fill))
        }
        // Every view, patch, cable, comment and tool of the pattern came, under fresh ids.
        let made = screens.compactMap { document.layer($0) }
        let viewCount = made.reduce(0) { $0 + $1.flattened.count - 1 }
        let patternViews = pattern.screen.pages.isEmpty
            ? pattern.screen.flattened.count - 1
            : pattern.screen.pages.reduce(0) { $0 + $1.flattened.count - 1 }
        #expect(viewCount == patternViews)
        #expect(document.graph.nodes.count >= before.graph.nodes.count + pattern.graph.nodes.count - 1)
        #expect(document.graph.connections.count == before.graph.connections.count + pattern.graph.connections.count)
        #expect(document.graph.comments.count == before.graph.comments.count + pattern.graph.comments.count)
        #expect(document.graph.tools.count == before.graph.tools.count + pattern.graph.tools.count)
        for tool in pattern.graph.tools {
            let copy = try #require(document.graph.tools.first { $0.name.hasPrefix(tool.name) && !before.graph.tools.map(\.id).contains($0.id) })
            #expect(copy.controls.count == tool.controls.count)
            #expect(copy.originals.count == tool.originals.count)
        }
        #expect(Set(pattern.components.map(\.id)).isSubset(of: Set(document.components.map(\.id))))
        checkHoldsTogether(store)
        checkFiles(of: package, in: store)
        checkRuns(store)

        let after = store.fullDocument
        let afterAssets = store.assets
        undo.undo()
        #expect(store.fullDocument == before)
        #expect(store.assets == beforeAssets)
        undo.redo()
        #expect(store.fullDocument == after)
        #expect(store.assets == afterAssets)
    }

    /// No id twice, nothing pointing at what is not there, and settling changes nothing.
    func checkHoldsTogether(_ store: DocumentStore) {
        let document = store.fullDocument
        var settled = document
        settled.normalize()
        #expect(settled == document)
        let layers = document.screen.flattened
        let layerIDs = Set(layers.map(\.id))
        #expect(layerIDs.count == layers.count)
        let nodeIDs = Set(document.graph.nodes.map(\.id))
        #expect(nodeIDs.count == document.graph.nodes.count)
        #expect(Set(document.graph.comments.map(\.id)).count == document.graph.comments.count)
        #expect(Set(document.graph.tools.map(\.id)).count == document.graph.tools.count)
        for connection in document.graph.connections {
            #expect(nodeIDs.contains(connection.from.node) && nodeIDs.contains(connection.to.node))
        }
        for node in document.graph.nodes {
            if let layer = node.layerID { #expect(layerIDs.contains(layer)) }
            if let home = node.home { #expect(document.layer(home)?.kind.canHaveChildren == true) }
            for port in node.published ?? [] { #expect(nodeIDs.contains(port.inner.node)) }
        }
        for comment in document.graph.comments {
            if let home = comment.home { #expect(layerIDs.contains(home)) }
        }
        for tool in document.graph.tools {
            #expect(tool.controls.allSatisfy(nodeIDs.contains))
            #expect(Set(tool.originals.keys).isSubset(of: Set(tool.controls)))
        }
        for layer in layers {
            if let use = layer.component { #expect(document.component(use.id) != nil) }
        }
    }

    /// Each of the pattern's files is here, and each view showing one names a file here.
    func checkFiles(of package: DocumentPackage, in store: DocumentStore) {
        for data in package.assets.values {
            #expect(store.assets.values.contains(data))
        }
        let names = Set(store.assets.keys)
        let shown = DocumentFragment.assetNames(in: [store.fullDocument.screen], among: Set(package.assets.keys).union(names))
        #expect(shown.isSubset(of: names))
    }

    /// A few frames run, and every frame laid out is a finite one.
    func checkRuns(_ store: DocumentStore) {
        let runtime = Runtime(document: store.document, registry: store.runtimeRegistry)
        for _ in 0..<3 { runtime.tick(dt: 1.0 / 60.0) }
        func check(_ layer: ResolvedLayer) {
            let frame = layer.frame
            #expect([frame.minX, frame.minY, frame.width, frame.height].allSatisfy { $0.isFinite })
            layer.children.forEach(check)
        }
        check(runtime.resolved)
    }

    /// Into a blank document of the same size a one-screen pattern lays out as it does on its
    /// own: views kept their places (nothing nudged them), only the screen around them is new.
    @Test(arguments: patterns.filter { $0 != "flow" }) func viewsKeepTheirPlaces(_ id: String) throws {
        let item = try #require(Gallery.item(id))
        let (store, undo) = makeStore()
        let size = item.make().screen.value(.size)
        step(undo) { store.setProperty(.size, of: store.document.screen.id, to: size) }
        var screens: [LayerID] = []
        try step(undo) { screens = try store.insertPattern(item) }
        let own = Runtime(document: item.make(), registry: store.runtimeRegistry)
        let inserted = Runtime(document: store.document, registry: store.runtimeRegistry)
        own.tick(dt: 1.0 / 60.0)
        inserted.tick(dt: 1.0 / 60.0)
        let screen = try #require(inserted.resolved.find(screens[0]))
        #expect(screen.children.map(\.frame) == own.resolved.children.map(\.frame))
        #expect(screen.children.map(\.name) == own.resolved.children.map(\.name))
    }

    /// The pattern's screens come as screens, the flows between them still go, and the
    /// work already in the document is put in a screen of its own first.
    @Test func screensAndFlowsBringTheirScreens() throws {
        let item = try #require(Gallery.item("flow"))
        let (store, undo) = busyStore()
        var screens: [LayerID] = []
        try step(undo) { screens = try store.insertPattern(item) }
        let pages = store.document.screen.pages
        #expect(pages.count == 5)
        #expect(Array(pages.dropFirst().map(\.id)) == screens)
        #expect(pages.dropFirst().map(\.name) == item.make().screen.pages.map(\.name))
        #expect(store.document.screen.children.allSatisfy { $0.isPage })
        let flows = store.document.graph.nodes.filter { $0.kind == PatchKind.navigate }
        #expect(flows.count == item.make().graph.nodes.filter { $0.kind == PatchKind.navigate }.count)
        #expect(flows.allSatisfy { $0.layerID.map(screens.contains) == true })
        // At the top of the graph the new screens' patches and flows sit under what was there.
        let level = store.document.levelGraph(of: nil).nodes
        let inserted = level.filter { $0.layerID.map(screens.contains) == true }
        let others = level.filter { $0.layerID.map(screens.contains) != true }
        let bottom = try #require(others.map(\.position.y).max())
        #expect(inserted.allSatisfy { $0.position.y > bottom })
    }

    /// A pattern inserted into a copy of itself, as Open Copy makes one, or twice over:
    /// nothing is shared but the components, and the tool's name is told apart.
    @Test func insertsTwiceIntoACopyOfItself() throws {
        let item = try #require(Gallery.item("card"))
        let (store, undo) = makeStore(item.package())
        let before = store.fullDocument
        try step(undo) { try store.insertPattern(item) }
        try step(undo) { try store.insertPattern(item) }
        checkHoldsTogether(store)
        let document = store.fullDocument
        #expect(document.graph.tools.map(\.name) == ["Card", "Card 2", "Card 3"])
        #expect(before.graph.nodes.allSatisfy { document.graph.node($0.id) != nil })
        #expect(store.screens.map(\.name).suffix(2) == ["Card That Opens", "Card That Opens 2"])
        checkRuns(store)
    }

    /// Inside a component the editor goes back out, and the pattern goes into the document.
    @Test func leavesAnOpenComponentFirst() throws {
        let (store, undo) = makeStore()
        var component: ComponentID?
        step(undo) {
            let view = store.addLayer(.view, frame: CGRect(x: 0, y: 0, width: 50, height: 50))
            store.selectedLayers = [view]
            component = store.createComponentFromSelection(named: "Box")
        }
        store.enterComponent(try #require(component))
        #expect(store.scope != nil)
        var screens: [LayerID] = []
        try step(undo) { screens = try store.insertPattern(try #require(Gallery.item("pinch"))) }
        #expect(store.scope == nil)
        #expect(screens.count == 1)
        #expect(store.fullDocument.screen.pages.map(\.id).contains(screens[0]))
        checkHoldsTogether(store)
    }

    /// The clip whose name is taken here by other bytes comes under a new name, and the
    /// inserted video view shows that one.
    @Test func aTakenFileNameIsRenamed() throws {
        let item = try #require(Gallery.item("video"))
        let (store, undo) = busyStore()
        let mine = store.assets["Sunset.mov"]
        try step(undo) { try store.insertPattern(item) }
        #expect(store.assets["Sunset.mov"] == mine)
        #expect(store.assets["Sunset 2.mov"] == item.package().assets["Sunset.mov"])
        let videos = store.document.screen.flattened.compactMap { layer -> String? in
            if case let .text(name)? = layer.properties[.video] { return name }
            return nil
        }
        #expect(videos.contains("Sunset.mov"))
        #expect(videos.contains("Sunset 2.mov"))
    }

    /// Wrapping a single-screen document into Screen 1 moves cables driving migrated screen
    /// properties (such as Fill) onto Screen 1 so dynamic behavior keeps running.
    @Test func preservesCablesDrivingRootFillWhenWrappingFirstScreen() throws {
        let (store, undo) = makeStore()
        var rootPatch: NodeID!
        var valuePatch: NodeID!
        step(undo) {
            _ = store.addLayer(.view, frame: CGRect(x: 10, y: 10, width: 40, height: 40), name: "Box")
            rootPatch = store.viewNode(for: store.document.screen.id)?.id
            valuePatch = store.addPatch("value", home: nil)
            store.setValueType(.color, node: valuePatch)
            store.setLiteral(.color(ColorValue(red: 0.2, green: 0.8, blue: 0.4)), node: valuePatch, port: "value")
            store.connect(from: PortRef(node: valuePatch, port: "value"), toProperty: .fill, of: store.document.screen.id)
        }
        let runtimeBefore = Runtime(document: store.document, registry: store.runtimeRegistry)
        runtimeBefore.tick(dt: 1.0 / 60.0)
        let beforeFill = runtimeBefore.resolved.value(.fill).colorValue

        try step(undo) { try store.insertPattern(try #require(Gallery.item("card"))) }
        let firstScreen = try #require(store.screens.first)
        let firstNode = try #require(store.viewNode(for: firstScreen.id))
        #expect(store.document.graph.connection(into: PortRef(node: firstNode.id, port: "fill"))?.from.node == valuePatch)
        #expect(store.document.graph.connection(into: PortRef(node: rootPatch, port: "fill")) == nil)

        step(undo) {
            store.setLiteral(.color(ColorValue(red: 0.9, green: 0.1, blue: 0.2)), node: valuePatch, port: "value")
        }
        let runtimeAfter = Runtime(document: store.document, registry: store.runtimeRegistry)
        runtimeAfter.tick(dt: 1.0 / 60.0)
        let screenLayer = try #require(runtimeAfter.resolved.find(firstScreen.id))
        #expect(screenLayer.value(.fill).colorValue != beforeFill)
        #expect(screenLayer.value(.fill).colorValue == ColorValue(red: 0.9, green: 0.1, blue: 0.2))
    }

    /// In Agents mode, inserting a pattern summons the Canvas pane framing the inserted screens.
    @Test func opensCanvasPaneInAgentMode() throws {
        let (store, undo) = makeStore()
        store.setViewMode(.agent)
        #expect(store.agentPane == nil)
        var screens: [LayerID] = []
        try step(undo) { screens = try store.insertPattern(try #require(Gallery.item("card"))) }
        #expect(store.agentPane?.surface == .canvas)
        #expect(store.agentPane?.layerIDs == Set(screens))
    }

    /// Case-colliding `web.` assets (e.g. `Web.polyhaven...` vs canonical `web.polyhaven...`)
    /// relocate existing colliding keys so inserted scenes resolve bundled models offline and undo
    /// restores original keys and layer references cleanly.
    @Test func handlesCaseCollidingWebAssetsSafelyOnSaveAndReopen() throws {
        let item = try #require(Gallery.item("product"))
        let sourcePackage = try item.load()
        let sourceModelKey = "web.polyhaven.horse_statue_01.1k.usdz"
        let sourceModelBytes = try #require(sourcePackage.assets[sourceModelKey])
        let (store, undo) = makeStore()
        let existingKey = "Web.polyhaven.horse_statue_01.1k.usdz"
        let collidingData = Data("different-bytes".utf8)
        var existingImageID = LayerID()
        step(undo) {
            _ = store.addAsset(collidingData, named: existingKey)
            existingImageID = store.addLayer(.image, frame: CGRect(x: 0, y: 0, width: 100, height: 100), name: "Existing")
            store.setProperty(.image, of: existingImageID, to: .text(existingKey))
        }
        var screens: [LayerID] = []
        try step(undo) { screens = try store.insertPattern(item) }
        let keys = Array(store.assets.keys)
        #expect(Set(keys.map { $0.lowercased() }).count == keys.count)

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("PatternCase-\(UUID().uuidString)")
        let fileURL = dir.appendingPathComponent("CaseCheck.\(DocumentPackage.fileExtension)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try store.package.write(to: fileURL)
        let reopened = try DocumentPackage(contentsOf: fileURL)
        #expect(reopened.assets.count == store.assets.count)

        let reopenedImage = try #require(reopened.document.layer(existingImageID))
        let relocatedKey = try #require(reopenedImage.properties[.image]?.textValue)
        #expect(relocatedKey != existingKey)
        #expect(reopened.assets[relocatedKey] == collidingData)

        let insertedScreen = try #require(reopened.document.layer(screens[0]))
        let modelValue = try #require(
            insertedScreen.flattened
                .compactMap(\.scene)
                .flatMap(\.objects)
                .compactMap(\.modelName)
                .first
        )
        let poly = try #require(PolyHaven.Name(modelValue))
        let offlinePoly = PolyHavenFiles(folder: nil)
        let modelURL = try #require(offlinePoly.model(poly, assets: reopened.assets, fetches: false))
        #expect(try Data(contentsOf: modelURL) == sourceModelBytes)
        let modelMaps = offlinePoly.texture(poly, as: .model, assets: reopened.assets, fetches: false)
        #expect(modelMaps.normal != nil)
        #expect(modelMaps.arm != nil)

        undo.undo()
        #expect(store.assets[existingKey] == collidingData)
        #expect(store.assets[sourceModelKey] == nil)
        #expect(store.assets.count == 1)
        #expect(store.document.layer(existingImageID)?.properties[.image] == .text(existingKey))

        undo.redo()
        #expect(store.assets[sourceModelKey] == sourceModelBytes)
        #expect(store.assets[relocatedKey] == collidingData)
    }

    /// Inserting ScreenFlow brings working Navigate flows that switch screens in Runtime.
    @Test func insertedScreenFlowNavigatesInRuntime() throws {
        let (store, undo) = makeStore()
        var screens: [LayerID] = []
        try step(undo) { screens = try store.insertPattern(try #require(Gallery.item("flow"))) }
        let flow = try #require(store.flows.first { flow in
            guard let source = flow.source, let target = flow.target else { return false }
            return store.screen(holding: source)?.id == screens[0] && screens.dropFirst().contains(target)
        })
        let sourceID = try #require(flow.source)
        let targetScreen = try #require(flow.target)
        let runtime = Runtime(document: store.document, registry: store.runtimeRegistry)
        runtime.startPage = screens[0]
        runtime.restart()
        runtime.tick(dt: 1.0 / 60.0)
        #expect(runtime.navigation.current == screens[0])
        let sourceFrame = try #require(runtime.resolved.find(sourceID)?.frame)
        let tapPoint = Point2(x: sourceFrame.midX, y: sourceFrame.midY)
        runtime.send(.touchBegan(id: 0, tapPoint))
        runtime.tick(dt: 1.0 / 60.0)
        runtime.send(.touchEnded(id: 0, tapPoint))
        for _ in 0..<120 where runtime.needsAnotherFrame { runtime.tick(dt: 1.0 / 60.0) }
        #expect(runtime.navigation.current == targetScreen)
    }

    /// Inserting a 402x874 pattern (such as kit) into an unsized blank document adopts its
    /// device size so views near the bottom edge fit inside the screen cleanly.
    @Test func unsizedBlankDocumentAdoptsPatternDeviceSize() throws {
        let item = try #require(Gallery.item("kit"))
        let (store, undo) = makeStore()
        var screens: [LayerID] = []
        try step(undo) { screens = try store.insertPattern(item) }
        #expect(store.document.screen.value(.size) == item.make().screen.value(.size))
        let runtime = Runtime(document: store.document, registry: store.runtimeRegistry)
        runtime.tick(dt: 1.0 / 60.0)
        let screen = try #require(runtime.resolved.find(screens[0]))
        let maxY = screen.children.map(\.frame.maxY).max() ?? 0
        #expect(maxY <= runtime.resolved.frame.height + 0.5)
        undo.undo()
        #expect(store.document.screen.properties[.size] == nil)
    }

    /// If allocating screens stops partway through a multi-screen pattern, partial screens
    /// are removed cleanly, no assets or size changes remain, and `insertPattern` returns `[]`.
    @Test func abortsCleanlyWithNoStrayScreensWhenMakeScreenFailsMidPattern() throws {
        let item = try #require(Gallery.item("flow"))
        let package = try item.load()
        #expect(package.document.screen.pages.count > 1)
        let (store, undo) = makeStore()
        var calls = 0
        var screens: [LayerID] = [LayerID()]
        step(undo) {
            screens = store.insertPattern(package, title: item.title) { name in
                calls += 1
                return calls == 1 ? store.makeScreen(name: name) : nil
            }
        }
        #expect(screens.isEmpty)
        #expect(store.document.screen.pages.isEmpty)
        #expect(store.assets.isEmpty)
    }

    /// Case-colliding `web.` assets with identical bytes collapse onto the canonical lowercase
    /// key, and non-colliding `web.` assets restore cleanly across undo, redo, and undo again.
    @Test func normalizesSameBytesCaseCollidingWebAssetAndRestoresAcrossUndoRedo() throws {
        let item = try #require(Gallery.item("product"))
        let sourcePackage = try item.load()
        let sourceModelKey = "web.polyhaven.horse_statue_01.1k.usdz"
        let sourceModelBytes = try #require(sourcePackage.assets[sourceModelKey])
        let extraWebKey = try #require(
            sourcePackage.assets.keys.sorted().first { WebAssetNames.isWebAsset($0) && $0 != sourceModelKey }
        )
        let extraWebBytes = try #require(sourcePackage.assets[extraWebKey])

        let (store, undo) = makeStore()
        let existingKey = "Web.polyhaven.horse_statue_01.1k.usdz"
        var existingImageID = LayerID()
        step(undo) {
            _ = store.addAsset(sourceModelBytes, named: existingKey)
            existingImageID = store.addLayer(.image, frame: CGRect(x: 0, y: 0, width: 100, height: 100), name: "Existing")
            store.setProperty(.image, of: existingImageID, to: .text(existingKey))
        }

        try step(undo) { _ = try store.insertPattern(item) }
        #expect(store.assets[existingKey] == nil)
        #expect(store.assets[sourceModelKey] == sourceModelBytes)
        #expect(store.assets[extraWebKey] == extraWebBytes)
        #expect(store.document.layer(existingImageID)?.properties[.image] == .text(sourceModelKey))

        undo.undo()
        #expect(store.assets[existingKey] == sourceModelBytes)
        #expect(store.assets[sourceModelKey] == nil)
        #expect(store.assets[extraWebKey] == nil)
        #expect(store.document.layer(existingImageID)?.properties[.image] == .text(existingKey))

        undo.redo()
        #expect(store.assets[existingKey] == nil)
        #expect(store.assets[sourceModelKey] == sourceModelBytes)
        #expect(store.assets[extraWebKey] == extraWebBytes)
        #expect(store.document.layer(existingImageID)?.properties[.image] == .text(sourceModelKey))

        undo.undo()
        #expect(store.assets[existingKey] == sourceModelBytes)
        #expect(store.assets[sourceModelKey] == nil)
        #expect(store.assets[extraWebKey] == nil)
        #expect(store.document.layer(existingImageID)?.properties[.image] == .text(existingKey))
    }

    /// Aborting partway through a multi-screen insert on a non-empty unpaged document leaves no
    /// partial `wrapRootInScreen()` restructuring, stray screens, or canvas state changes.
    @Test func abortsCleanlyOnBusyDocumentWithoutWrappingRootWhenMakeScreenFailsMidPattern() throws {
        let item = try #require(Gallery.item("flow"))
        let package = try item.load()
        let (store, undo) = busyStore()
        store.showsCanvas = false
        let beforeDocument = store.fullDocument
        let beforeAssets = store.assets
        var calls = 0
        var screens: [LayerID] = [LayerID()]
        step(undo) {
            screens = store.insertPattern(package, title: item.title) { name in
                calls += 1
                return calls == 1 ? store.makeScreen(name: name) : nil
            }
        }
        #expect(screens.isEmpty)
        #expect(store.fullDocument == beforeDocument)
        #expect(store.assets == beforeAssets)
        #expect(!store.showsCanvas)
    }

    /// When inserting a paged pattern, an existing cable into the destination device root is kept
    /// intact rather than overwritten by a conflicting cable into the pattern's device root.
    @Test func preservesExistingDestinationRootCableWhenInsertingPagedPattern() {
        let (store, undo) = makeStore()
        var hostValue: NodeID!
        step(undo) {
            _ = store.addScreen(name: "Host")
            hostValue = store.addPatch("value", home: nil)
            store.setValueType(.color, node: hostValue)
            store.setLiteral(.color(ColorValue(red: 0.1, green: 0.2, blue: 0.9)), node: hostValue, port: "value")
            store.connect(from: PortRef(node: hostValue, port: "value"), toProperty: .fill, of: store.document.screen.id)
        }
        let hostRootNode = store.viewNode(for: store.document.screen.id)!.id

        var patternDoc = PaperModel.Document()
        var page = Layer.newPage(name: "Imported Page")
        page.children = [Layer.new(.view, name: "Child")]
        patternDoc.screen.children = [page]
        patternDoc.normalize()
        let patternRootNode = patternDoc.graph.viewNode(layer: patternDoc.screen.id)!.id
        var patternValue = PatchNode(kind: "value")
        patternValue.inputs["value"] = .color(ColorValue(red: 0.9, green: 0.1, blue: 0.1))
        patternDoc.graph.add(patternValue)
        patternDoc.graph.connect(
            from: PortRef(node: patternValue.id, port: "value"),
            to: PortRef(node: patternRootNode, port: "fill")
        )

        var screens: [LayerID] = []
        step(undo) {
            screens = store.insertPattern(DocumentPackage(document: patternDoc), title: "Paged Conflict")
        }
        #expect(screens.count == 1)
        #expect(store.screens.map(\.name).contains("Imported Page"))
        let fillConnections = store.document.graph.connections.filter {
            $0.to == PortRef(node: hostRootNode, port: "fill")
        }
        #expect(fillConnections.count == 1)
        #expect(fillConnections.first?.from.node == hostValue)
    }

    /// Multiple case-colliding `web.` assets and a colliding non-web asset in one insert receive
    /// distinct names and restore cleanly across undo and redo.
    @Test func relocatesMultipleCollidingWebAssetsAlongsideNonWebRenameAcrossUndoRedo() throws {
        let item = try #require(Gallery.item("product"))
        var sourcePackage = try item.load()
        let webKeys = sourcePackage.assets.keys.filter { WebAssetNames.isWebAsset($0) }.sorted()
        let keyA = try #require(webKeys.first)
        let keyB = try #require(webKeys.dropFirst().first)
        let bytesA = try #require(sourcePackage.assets[keyA])
        let bytesB = try #require(sourcePackage.assets[keyB])
        let nonWebKey = "shared.png"
        let patternNonWebBytes = Data("pattern-non-web".utf8)
        let patternMedia = Layer.new(.view, name: "PatternMedia")
        var doc = sourcePackage.document
        var page = doc.screen.pages.first ?? doc.screen
        var mediaCopy = patternMedia
        mediaCopy.set(.image, .text(nonWebKey))
        if doc.screen.pages.isEmpty {
            doc.screen.children.append(mediaCopy)
        } else {
            page.children.append(mediaCopy)
            doc.screen.children[0] = page
        }
        doc.normalize()
        var assets = sourcePackage.assets
        assets[nonWebKey] = patternNonWebBytes
        sourcePackage = DocumentPackage(document: doc, assets: assets)

        let upperA = keyA.uppercased()
        let upperB = keyB.uppercased()
        let diffA = Data("existing-a".utf8)
        let diffB = Data("existing-b".utf8)
        let existingNonWebBytes = Data("existing-non-web".utf8)
        let (store, undo) = makeStore()
        var layerA = LayerID(), layerB = LayerID(), layerNonWeb = LayerID()
        step(undo) {
            _ = store.addAsset(diffA, named: upperA)
            _ = store.addAsset(diffB, named: upperB)
            _ = store.addAsset(existingNonWebBytes, named: nonWebKey)
            layerA = store.addLayer(.image, frame: CGRect(x: 0, y: 0, width: 20, height: 20), name: "A")
            store.setProperty(.image, of: layerA, to: .text(upperA))
            layerB = store.addLayer(.image, frame: CGRect(x: 30, y: 0, width: 20, height: 20), name: "B")
            store.setProperty(.image, of: layerB, to: .text(upperB))
            layerNonWeb = store.addLayer(.image, frame: CGRect(x: 60, y: 0, width: 20, height: 20), name: "C")
            store.setProperty(.image, of: layerNonWeb, to: .text(nonWebKey))
        }

        step(undo) { _ = store.insertPattern(sourcePackage, title: "Product Combined") }
        let relocatedA = try #require(store.document.layer(layerA)?.properties[.image]?.textValue)
        let relocatedB = try #require(store.document.layer(layerB)?.properties[.image]?.textValue)
        let insertedMediaKey = try #require(store.document.layer(patternMedia.id)?.properties[.image]?.textValue ?? store.document.screen.flattened.first { $0.name == "PatternMedia" }?.properties[.image]?.textValue)
        #expect(relocatedA != upperA && relocatedB != upperB && relocatedA != relocatedB)
        #expect(store.assets[relocatedA] == diffA)
        #expect(store.assets[relocatedB] == diffB)
        #expect(store.assets[keyA] == bytesA)
        #expect(store.assets[keyB] == bytesB)
        #expect(store.assets[nonWebKey] == existingNonWebBytes)
        #expect(insertedMediaKey != nonWebKey)
        #expect(store.assets[insertedMediaKey] == patternNonWebBytes)

        undo.undo()
        #expect(store.assets[upperA] == diffA)
        #expect(store.assets[upperB] == diffB)
        #expect(store.assets[nonWebKey] == existingNonWebBytes)
        #expect(store.assets[keyA] == nil && store.assets[keyB] == nil)
        #expect(store.assets[relocatedA] == nil && store.assets[relocatedB] == nil)
        #expect(store.assets[insertedMediaKey] == nil)
        #expect(store.document.layer(layerA)?.properties[.image] == .text(upperA))
        #expect(store.document.layer(layerB)?.properties[.image] == .text(upperB))

        undo.redo()
        #expect(store.assets[keyA] == bytesA && store.assets[keyB] == bytesB)
        #expect(store.assets[relocatedA] == diffA && store.assets[relocatedB] == diffB)
        #expect(store.assets[insertedMediaKey] == patternNonWebBytes)
        #expect(store.document.layer(layerA)?.properties[.image] == .text(relocatedA))
        #expect(store.document.layer(layerB)?.properties[.image] == .text(relocatedB))
    }
}
