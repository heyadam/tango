import AppKit
import Foundation
import Testing
import PaperEngine
import PaperGallery
import PaperModel
@testable import PaperEditor

/// Drags and the surfaces that show them: a step of a drag that only moves values is not
/// settled, the Canvas and the Patch Editor do only the work a change asks for, and what
/// they hold on to is let go of. Each of these must leave the document, and what is drawn,
/// exactly as doing all the work every time did.
@Suite struct EditorDragTests {
    @Test func componentNavigationCentersOnceAndRestoresBothGraphs() throws {
        let store = DocumentStore()
        let parent = store.addView(.view)
        store.open(parent)
        let button = ComponentLibrary.iOS("Button")
        store.insertComponent(button)
        let rootSelection = store.selectedNodes
        let editor = PatchEditorView(store: store)
        editor.frame = CGRect(x: 0, y: 0, width: 640, height: 480)
        func update() {
            editor.update(graph: store.levelGraph, selection: store.selectedNodes, reveal: store.revealNode)
        }
        let parentPan = CGPoint(x: 183, y: -71)
        editor.panOffset = parentPan
        store.enterComponent(button.id)
        update()
        editor.rememberViewport()
        let first = try #require(store.patchViewports[store.patchLocation])
        let frames = store.levelGraph.nodes.compactMap { editor.layoutFrame(of: $0.id) }
        let content = frames.reduce(CGRect.null) { $0.union($1) }
        #expect(abs(first.center.x - content.midX) < 1)
        #expect(abs(first.center.y - content.midY) < 1)

        let node = try #require(store.levelGraph.nodes.first)
        store.selectedNodes = [node.id]
        let wheel = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
            wheel1: 30, wheel2: 0, wheel3: 0))
        wheel.flags = .maskCommand
        editor.scrollWheel(with: try #require(NSEvent(cgEvent: wheel)))
        let componentPan = CGPoint(x: -73, y: 219)
        editor.panOffset = componentPan
        editor.rememberViewport()
        let savedZoom = store.patchViewports[store.patchLocation]?.zoom
        #expect(savedZoom != first.zoom)
        store.exitComponent()
        update()
        #expect(store.openView == parent)
        #expect(store.selectedNodes == rootSelection)
        #expect(abs(editor.panOffset.x - parentPan.x) < 0.001)
        #expect(abs(editor.panOffset.y - parentPan.y) < 0.001)

        store.enterComponent(button.id)
        update()
        editor.layout()
        #expect(store.selectedNodes == [node.id])
        #expect(abs(editor.panOffset.x - componentPan.x) < 0.001)
        #expect(abs(editor.panOffset.y - componentPan.y) < 0.001)
        editor.rememberViewport()
        #expect(store.patchViewports[store.patchLocation]?.zoom == savedZoom)
        let reopened = PatchEditorView(store: store)
        reopened.frame = editor.frame
        #expect(reopened.panOffset == editor.panOffset)
    }

    /// A small random number source, so a failure names its seed.
    struct Dice {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state >> 33
        }
        mutating func below(_ n: Int) -> Int { Int(next() % UInt64(max(n, 1))) }
        mutating func number() -> Double {
            switch below(12) {
            case 0: .nan
            case 1: .infinity
            default: Double(below(800)) - 200 + Double(below(4)) / 4
            }
        }
    }

    /// Two stores of one document: one that settles every step of a drag, as every edit was
    /// settled before, and one that leaves out what settling would not change.
    func pair(_ id: String) -> (settling: DocumentStore, light: DocumentStore) {
        let first = DocumentStore(package: Gallery.item(id)!.package())
        first.settlesEveryInteractiveStep = true
        // The second starts from the first's settled document, so their view patches share ids.
        let second = DocumentStore(package: first.package)
        return (first, second)
    }

    /// One step of a drag, made the same way on a store.
    enum Step {
        case property(LayerProperty, LayerID, Value)
        case literal(NodeID, String, Value)
        case place(NodeID, Point2)
        case comment(UUID, Point2)
        case nothing
    }

    static func randomStep(in document: Document, registry: PatchRegistry, dice: inout Dice) -> Step {
        let layers = document.screen.flattened
        switch dice.below(6) {
        case 0, 1:
            let layer = layers[dice.below(layers.count)]
            return .property(.position, layer.id, .point(Point2(x: dice.number(), y: dice.number())))
        case 2:
            let layer = layers[dice.below(layers.count)]
            let properties: [LayerProperty] = [.size, .opacity, .cornerRadius, .padding, .spacing, .rotation]
            let property = properties[dice.below(properties.count)]
            let value: Value = switch property.type {
            case .size: .size(Size2(width: abs(dice.number()), height: abs(dice.number())))
            default: .number(dice.number())
            }
            return .property(property, layer.id, value)
        case 3:
            let patches = document.graph.nodes.filter { $0.kind != PatchKind.view }
            guard !patches.isEmpty else { return .nothing }
            let node = patches[dice.below(patches.count)]
            let numbers = registry.ports(for: node).inputs.filter { $0.type == .number }
            guard !numbers.isEmpty else { return .nothing }
            return .literal(node.id, numbers[dice.below(numbers.count)].id, .number(dice.number()))
        case 4:
            let nodes = document.graph.nodes
            guard !nodes.isEmpty else { return .nothing }
            return .place(nodes[dice.below(nodes.count)].id, Point2(x: dice.number(), y: dice.number()))
        default:
            let comments = document.graph.comments
            guard !comments.isEmpty else { return .nothing }
            return .comment(comments[dice.below(comments.count)].id, Point2(x: dice.number(), y: dice.number()))
        }
    }

    static func make(_ step: Step, on store: DocumentStore) {
        switch step {
        case let .property(property, layer, value):
            store.setProperty(property, of: layer, to: value, interactive: true)
        case let .literal(node, port, value):
            store.setLiteral(value, node: node, port: port, interactive: true)
        case let .place(node, point):
            store.interactive { $0.graph.update(node) { $0.position = point } }
        case let .comment(id, point):
            store.interactive { document in
                guard let index = document.graph.comments.firstIndex(where: { $0.id == id }) else { return }
                document.graph.comments[index].origin = point
            }
        case .nothing:
            break
        }
    }

    /// Every step of a drag, and its end and its undo, gives the same document whether or not
    /// each step was settled: over the whole gallery, with numbers that are not finite and
    /// properties that settling has to see (padding) mixed in.
    @Test(arguments: Gallery.items.map(\.id))
    func aLightDragEndsExactlyAsASettledOneDoes(_ id: String) throws {
        let (settling, light) = pair(id)
        #expect(settling.fullDocument == light.fullDocument)
        let undoA = UndoManager(), undoB = UndoManager()
        for undo in [undoA, undoB] { undo.groupsByEvent = false }
        settling.undoManager = undoA
        light.undoManager = undoB
        var dice = Dice(state: UInt64(abs(id.hashValue % 10_000)) &+ 7)
        let before = settling.fullDocument
        for drag in 0..<3 {
            undoA.beginUndoGrouping()
            undoB.beginUndoGrouping()
            for _ in 0..<12 {
                let step = Self.randomStep(in: settling.fullDocument, registry: settling.registry, dice: &dice)
                Self.make(step, on: settling)
                Self.make(step, on: light)
                #expect(settling.fullDocument == light.fullDocument, "\(id), drag \(drag): \(step)")
            }
            settling.endInteractive("Drag")
            light.endInteractive("Drag")
            undoA.endUndoGrouping()
            undoB.endUndoGrouping()
            #expect(settling.fullDocument == light.fullDocument, "\(id), end of drag \(drag)")
            // What the light store ends with is settled: settling it again changes nothing.
            var again = light.fullDocument
            again.normalize(measure: light.registry.height)
            light.runtimeRegistry.settlePublished(in: &again)
            #expect(again == light.fullDocument, "\(id), drag \(drag) settles to itself")
        }
        while undoA.canUndo { undoA.undo() }
        while undoB.canUndo { undoB.undo() }
        #expect(settling.fullDocument == before)
        #expect(light.fullDocument == before)
    }

    @Test func onlyValueChangesAreTakenAsLight() throws {
        let document = Gallery.item("kit")!.make()
        let store = DocumentStore(package: DocumentPackage(document: document))
        let settled = store.fullDocument
        let layer = try #require(settled.screen.flattened.last)
        func light(_ change: (inout Document) -> Void) -> Bool {
            var after = settled
            change(&after)
            return DocumentStore.changesOnlyValues(from: settled, to: after)
        }
        #expect(light { $0.screen.update(layer.id) { $0.properties[.position] = .point(Point2(x: 3, y: 4)) } })
        #expect(light { $0.screen.update(layer.id) { $0.properties[.opacity] = .number(0.5) } })
        // Settling has to see these.
        #expect(!light { $0.screen.update(layer.id) { $0.properties[.opacity] = .number(.nan) } })
        #expect(!light { $0.screen.update(layer.id) { $0.properties[.padding] = .number(4) } })
        #expect(!light { $0.screen.update(layer.id) { $0.properties[.layout] = .text("Stack") } })
        #expect(!light { $0.screen.update(layer.id) { $0.name = "Renamed" } })
        if let stored = layer.properties.keys.first {
            #expect(!light { $0.screen.update(layer.id) { $0.properties[stored] = nil } })
        }
        #expect(!light { _ = $0.graph.add(PatchNode(kind: "counter")) })
        #expect(!light { $0.screen.children.removeLast() })
        if let node = settled.graph.nodes.first {
            #expect(light { $0.graph.update(node.id) { $0.position = Point2(x: 12, y: 24) } })
            #expect(!light { $0.graph.update(node.id) { $0.position = Point2(x: .nan, y: 24) } })
            #expect(!light { $0.graph.update(node.id) { $0.name = "Other" } })
        }
    }

    /// A drag tells the document's file of its change once, at its end, not on every step.
    @Test func aDragIsSavedOnceAtItsEnd() throws {
        let store = DocumentStore(package: Gallery.item("card")!.package())
        let saved = Saved()
        store.onPackageChange = { package in MainActor.assumeIsolated { saved.packages.append(package) } }
        let layer = try #require(store.document.screen.children.first)
        for step in 1...20 {
            store.setProperty(.position, of: layer.id, to: .point(Point2(x: Double(step), y: 0)), interactive: true)
        }
        #expect(saved.packages.isEmpty)
        store.endInteractive("Move")
        #expect(saved.packages.count == 1)
        #expect(saved.packages.last?.document == store.fullDocument)
        // An ordinary edit is told of at once, as before.
        store.setProperty(.opacity, of: layer.id, to: .number(0.5))
        #expect(saved.packages.count == 2)
        // And a drag step settling has to see is too.
        store.setProperty(.padding, of: layer.id, to: .number(3), interactive: true)
        #expect(saved.packages.count == 3)
        store.endInteractive("Pad")
    }

    final class Saved: @unchecked Sendable { var packages: [DocumentPackage] = [] }

    @Test func outlineAndComponentCountsAgreeWithAScan() throws {
        for item in Gallery.items {
            let store = DocumentStore(package: item.package())
            for component in store.fullDocument.components {
                #expect(store.componentUseCounts[component.id, default: 0] == store.useCount(of: component.id), "\(item.id)")
            }
            let scanned = Set(store.document.graph.nodes.filter { DocumentStore.touchPatchKinds.contains($0.kind) }.compactMap(\.layerID))
            #expect(store.layersWithTouchPatches == scanned, "\(item.id)")
        }
        // And they follow the document.
        let store = DocumentStore(package: Gallery.item("kit")!.package())
        let component = try #require(store.fullDocument.components.first)
        let uses = store.componentUseCounts[component.id, default: 0]
        store.insertComponent(component)
        #expect(store.componentUseCounts[component.id, default: 0] == uses + 1)
        let layer = try #require(store.document.screen.children.first)
        store.addTouchPatch("tap", for: layer.id, at: Point2(x: 0, y: 0))
        #expect(store.layersWithTouchPatches.contains(layer.id))
    }

    @Test func openingADocumentOfScreensShowsTheCanvasWithoutMakingItTheDefault() {
        let defaults = UserDefaults.standard
        let saved = defaults.object(forKey: DocumentStore.showsCanvasKey)
        defer { defaults.set(saved, forKey: DocumentStore.showsCanvasKey) }
        defaults.set(false, forKey: DocumentStore.showsCanvasKey)
        let store = DocumentStore(package: Gallery.item("flow")!.package())
        store.showCanvasForThisDocument()
        #expect(store.showsCanvas)
        #expect(defaults.bool(forKey: DocumentStore.showsCanvasKey) == false)
        // The person's own choice is still remembered.
        store.showsCanvas = false
        store.showsCanvas = true
        #expect(defaults.bool(forKey: DocumentStore.showsCanvasKey) == true)
    }

    @Test func theCanvasAndPatchesHideOneAtATimeAndTheGraphReturnsWhenNeeded() {
        let defaults = UserDefaults.standard
        let savedCanvas = defaults.object(forKey: DocumentStore.showsCanvasKey)
        let savedPatches = defaults.object(forKey: DocumentStore.showsPatchesKey)
        defer {
            defaults.set(savedCanvas, forKey: DocumentStore.showsCanvasKey)
            defaults.set(savedPatches, forKey: DocumentStore.showsPatchesKey)
        }
        let store = DocumentStore()
        store.showsCanvas = true
        store.showsPatches = false
        #expect(store.showsCanvas && !store.showsPatches)
        // Hiding the canvas too leaves the graph rather than nothing.
        store.showsCanvas = false
        #expect(store.showsPatches)
        // Hiding the graph with the canvas hidden shows the canvas.
        store.showsPatches = false
        #expect(store.showsCanvas && !store.showsPatches)
        // Something that needs the graph in Design mode brings it back.
        #expect(store.bringGraphIntoView())
        #expect(store.showsPatches)
        #expect(!store.bringGraphIntoView())

        // Showing a property's cable in the graph opens a hidden graph on it.
        store.showsCanvas = true
        store.showsPatches = false
        let layer = store.addLayer(.view, frame: CGRect(x: 0, y: 0, width: 40, height: 40))
        let node = store.revealPropertyPatch(.opacity, of: layer)
        #expect(node != nil)
        #expect(store.showsPatches)
    }

    @Test func aWindowOnlyCanvasNeverLeavesNewWindowsWithNeither() {
        let defaults = UserDefaults.standard
        let savedCanvas = defaults.object(forKey: DocumentStore.showsCanvasKey)
        let savedPatches = defaults.object(forKey: DocumentStore.showsPatchesKey)
        defer {
            defaults.set(savedCanvas, forKey: DocumentStore.showsCanvasKey)
            defaults.set(savedPatches, forKey: DocumentStore.showsPatchesKey)
        }
        defaults.set(false, forKey: DocumentStore.showsCanvasKey)
        defaults.set(true, forKey: DocumentStore.showsPatchesKey)
        // A document of several screens shows the canvas for its window only; the person
        // then hides the graph, which is saved.
        let store = DocumentStore()
        store.showCanvasForThisDocument()
        store.showsPatches = false
        #expect(defaults.bool(forKey: DocumentStore.showsPatchesKey) == false)
        #expect(defaults.bool(forKey: DocumentStore.showsCanvasKey) == false)
        // The next window opens with the graph rather than empty.
        let next = DocumentStore()
        #expect(!next.showsCanvas)
        #expect(next.showsPatches)

        // Hiding the canvas for this window only brings the graph back without saving it.
        store.setShowsCanvasForThisWindow(false)
        #expect(store.showsPatches)
        #expect(defaults.bool(forKey: DocumentStore.showsPatchesKey) == false)
        // And the graph hidden for this window only shows the canvas, saving neither.
        store.setShowsPatchesForThisWindow(false)
        #expect(store.showsCanvas && !store.showsPatches)
        #expect(defaults.bool(forKey: DocumentStore.showsCanvasKey) == false)
    }

    @Test func aModelsProblemIsAskedOnceUntilTheAssetsChange() throws {
        let store = DocumentStore()
        let object = SceneObject(name: "Model", shape: .model, model: "missing.usdz", values: [:])
        let problem = try #require(SceneSections.problem(with: object, in: LayerID(), store: store))
        #expect(problem.contains("missing.usdz"))
        #expect(store.modelProblems["missing.usdz"] != nil)
        _ = store.addAsset(Data("v 0 0 0\n".utf8), named: "other.obj")
        #expect(store.modelProblems.isEmpty)
    }

    // MARK: The Canvas

    /// A view moved in a document with components is moved in the picture rather than the
    /// picture made again, and the two are the same.
    @Test func aMovedPictureIsThePictureMadeAgain() throws {
        let document = DocumentStore(package: Gallery.item("kit")!.package()).fullDocument
        #expect(document.screen.flattened.contains { $0.kind == .component })
        let free = try #require(document.screen.flattened.first { layer in
            guard let parent = document.screen.parent(of: layer.id) else { return false }
            return layer.component == nil && !layer.isPage && (parent.arrangement == .view || layer.value(.absolute).boolValue)
        })
        var moved = document
        moved.screen.update(free.id) { $0.properties[.position] = .point(Point2(x: 37, y: 91)) }
        let changes = try #require(CanvasView.movedViews(from: document, to: moved))
        #expect(changes.keys.sorted() == [free.id])
        var picture = CanvasView.resolve(document)
        CanvasView.move(&picture, changes)
        let made = CanvasView.resolve(moved)
        func frames(_ tree: ResolvedLayer, into list: inout [String]) {
            list.append("\(tree.id) \(tree.instance) \(tree.frame) \(tree.opacity) \(tree.children.count)")
            for child in tree.children { frames(child, into: &list) }
        }
        var a: [String] = [], b: [String] = []
        frames(picture, into: &a)
        frames(made, into: &b)
        #expect(a == b)

        // A use of a component, a view its stack places, or anything else changed is made again.
        if let instance = document.screen.flattened.first(where: { $0.kind == .component }) {
            var other = document
            other.screen.update(instance.id) { $0.properties[.position] = .point(Point2(x: 1, y: 2)) }
            #expect(CanvasView.movedViews(from: document, to: other) == nil)
        }
        var renamed = moved
        renamed.screen.update(free.id) { $0.name = "Elsewhere" }
        #expect(CanvasView.movedViews(from: document, to: renamed) == nil)
    }

    @Test func aNewSelectionDrawsOnlyWhatIsOverTheScreens() throws {
        let bench = CanvasInteractionTests.Bench(Gallery.item("flow")!.make())
        let drawn = bench.canvas.screenDrawings
        let layer = try #require(bench.store.document.screen.flattened.last)
        bench.store.selectedLayers = [layer.id]
        bench.sync()
        bench.store.tool = .text
        bench.sync()
        bench.sync()
        #expect(bench.canvas.screenDrawings == drawn)
        // A change of the document draws them again.
        bench.store.setProperty(.opacity, of: layer.id, to: .number(0.25))
        bench.sync()
        #expect(bench.canvas.screenDrawings == drawn + 1)
    }

    @Test func theSpaceBarIsLetGoOfWhenTheKeyboardGoesElsewhere() {
        let bench = CanvasInteractionTests.Bench(Gallery.item("flow")!.make())
        bench.window.makeFirstResponder(bench.canvas)
        bench.key(49, " ")
        #expect(bench.canvas.holdsSpace)
        bench.window.makeFirstResponder(nil)
        #expect(!bench.canvas.holdsSpace)
        bench.window.makeFirstResponder(bench.canvas)
        bench.key(49, " ")
        #expect(bench.canvas.holdsSpace)
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: bench.window)
        #expect(!bench.canvas.holdsSpace)
        // A context menu takes the keyboard, so the space bar's release never arrives.
        bench.window.makeFirstResponder(bench.canvas)
        bench.key(49, " ")
        _ = bench.canvas.menu(for: NSEvent.mouseEvent(
            with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 1,
            windowNumber: bench.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        )!)
        #expect(!bench.canvas.holdsSpace)
    }

    @Test func whatGoneRenderersDrewIsForgotten() throws {
        let store = DocumentStore(package: Gallery.item("flow")!.package())
        try autoreleasepool {
        var canvas: CanvasView? = CanvasView(store: store)
        canvas?.frame = CGRect(x: 0, y: 0, width: 1200, height: 700)
        canvas?.layoutSubtreeIfNeeded()
        let renderers = try #require(canvas?.rendererIDs)
        #expect(renderers.count > 1)
        for id in renderers { store.setDrawnWebAssets(["web.font.ABeeZee.regular.ttf"], by: id) }
        #expect(store.drawnWebAssets.count == renderers.count)
        // A screen goes: its renderer does, and what it drew.
        let last = try #require(store.screens.last)
        store.selectedLayers = [last.id]
        store.deleteSelectedLayers()
        canvas?.update(document: store.document, selection: [], tool: .select)
        #expect(store.drawnWebAssets.count == renderers.count - 1)
        // The Canvas goes: everything it drew does.
        canvas = nil
        }
        #expect(store.drawnWebAssets.isEmpty)
    }

    // MARK: The Patch Editor

    func scroll(_ editor: PatchEditorView, by delta: CGPoint) {
        let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: Int32(delta.y), wheel2: Int32(delta.x), wheel3: 0)!
        editor.scrollWheel(with: NSEvent(cgEvent: event)!)
    }

    func picture(of editor: PatchEditorView) -> NSBitmapImageRep {
        let rep = editor.bitmapImageRepForCachingDisplay(in: editor.bounds)!
        editor.cacheDisplay(in: editor.bounds, to: rep)
        return rep
    }

    /// Whether two pictures of the graph agree away from its patches (in view points, y down).
    func sameGrid(_ a: NSBitmapImageRep, _ b: NSBitmapImageRep, away from: [CGRect]) -> Bool {
        let scale = CGFloat(a.pixelsWide) / a.size.width
        var differing = 0
        var y: CGFloat = 2
        while y < a.size.height - 2 {
            var x: CGFloat = 2
            while x < a.size.width - 2 {
                if !from.contains(where: { $0.insetBy(dx: -24, dy: -24).contains(CGPoint(x: x, y: y)) }),
                   a.colorAt(x: Int(x * scale), y: Int(y * scale)) != b.colorAt(x: Int(x * scale), y: Int(y * scale)) {
                    differing += 1
                }
                x += 1
            }
            y += 1
        }
        return differing == 0
    }

    /// Panning draws the grid's one picture in another place; a pan of exactly one repeat of
    /// the grid looks the same, and the picture is made again only for a new size or zoom.
    @Test func panningDoesNotMakeTheGridAgain() {
        let store = DocumentStore()
        let editor = PatchEditorView(store: store)
        editor.frame = CGRect(x: 0, y: 0, width: 700, height: 500)
        // Where the screen's own patch is drawn at a pan: the grid is compared away from it.
        let patches = store.levelGraph.nodes.compactMap { editor.layoutFrame(of: $0.id) }
        func drawn(at pan: CGPoint) -> [CGRect] { patches.map { $0.offsetBy(dx: pan.x, dy: pan.y) } }
        let first = picture(of: editor)
        let origin = editor.panOffset
        #expect(editor.gridPicturesMade == 1)
        // Dots every two grid units at zoom 1, larger ones every fourth: one repeat is 96.
        let period = CGFloat(PatchGrid.unit) * 2 * 4
        for _ in 0..<7 { scroll(editor, by: CGPoint(x: 5, y: 3)) }
        let moved = picture(of: editor)
        #expect(!sameGrid(moved, first, away: drawn(at: origin) + drawn(at: editor.panOffset)))
        let shifted = CGPoint(x: origin.x + period, y: origin.y - period * 2)
        editor.panOffset = shifted
        #expect(sameGrid(picture(of: editor), first, away: drawn(at: origin) + drawn(at: shifted)))
        #expect(editor.gridPicturesMade == 1)
        editor.frame = CGRect(x: 0, y: 0, width: 720, height: 500)
        _ = picture(of: editor)
        #expect(editor.gridPicturesMade == 2)
    }

    /// Holding the space bar, a drag anywhere moves the graph, even one that starts on a
    /// patch, and moves no patch; letting go of the space bar ends it.
    @Test func theSpaceBarHeldDragsTheGraph() throws {
        let store = DocumentStore()
        let layer = store.addView(.view, patchAt: Point2(x: 48, y: 48))
        let node = try #require(store.viewNode(for: layer))
        let editor = PatchEditorView(store: store)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 700, height: 500), styleMask: [.titled], backing: .buffered, defer: true)
        editor.frame = CGRect(x: 0, y: 0, width: 700, height: 500)
        window.contentView = editor
        editor.update(graph: store.levelGraph, selection: [], reveal: nil, layers: store.document.screen)
        window.makeFirstResponder(editor)
        func key(_ type: NSEvent.EventType) -> NSEvent {
            NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49
            )!
        }
        func mouse(_ type: NSEvent.EventType, _ point: CGPoint, _ time: TimeInterval) -> NSEvent {
            NSEvent.mouseEvent(
                with: type, location: editor.convert(point, to: nil), modifierFlags: [], timestamp: time,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            )!
        }
        let frame = try #require(editor.layoutFrame(of: node.id))
        let position = store.levelGraph.nodes.first { $0.id == node.id }?.position
        let origin = editor.panOffset
        // On the patch's header, in the view's coordinates.
        let start = CGPoint(x: origin.x + frame.midX, y: origin.y + frame.minY + 8)
        editor.keyDown(with: key(.keyDown))
        #expect(editor.holdsSpace)
        editor.mouseDown(with: mouse(.leftMouseDown, start, 1))
        editor.mouseDragged(with: mouse(.leftMouseDragged, CGPoint(x: start.x + 40, y: start.y + 25), 1.1))
        editor.mouseUp(with: mouse(.leftMouseUp, CGPoint(x: start.x + 40, y: start.y + 25), 1.2))
        #expect(editor.panOffset == CGPoint(x: origin.x + 40, y: origin.y + 25))
        #expect(store.levelGraph.nodes.first { $0.id == node.id }?.position == position)
        editor.keyUp(with: key(.keyUp))
        #expect(!editor.holdsSpace)
        editor.keyDown(with: key(.keyDown))
        window.makeFirstResponder(nil)
        #expect(!editor.holdsSpace)
    }

    @Test func theColorPanelIsLetGoOfWithThePatch() throws {
        let store = DocumentStore()
        let layer = store.addView(.view, patchAt: Point2(x: 48, y: 48))
        let node = try #require(store.viewNode(for: layer))
        let editor = PatchEditorView(store: store)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 700, height: 500), styleMask: [.titled], backing: .buffered, defer: true)
        editor.frame = CGRect(x: 0, y: 0, width: 700, height: 500)
        window.contentView = editor
        store.selectedNodes = [node.id]
        editor.update(graph: store.levelGraph, selection: store.selectedNodes, reveal: nil, layers: store.document.screen)
        let port = try #require(store.visiblePorts(for: node).inputs.first { $0.type == .color })
        let point = try #require(editor.valuePoint(PortRef(node: node.id, port: port.id)))
        editor.mouseDown(with: NSEvent.mouseEvent(
            with: .leftMouseDown, location: editor.convert(point, to: nil), modifierFlags: [], timestamp: 1,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        )!)
        #expect(editor.colorPanelTarget?.node == node.id)
        // Selecting something else lets the panel go.
        store.selectedNodes = []
        editor.update(graph: store.levelGraph, selection: store.selectedNodes, reveal: nil, layers: store.document.screen)
        #expect(editor.colorPanelTarget == nil)
        NSColorPanel.shared.orderOut(nil)
    }

    @Test func valuesOfPatchesThatAreGoneAreForgotten() throws {
        let store = DocumentStore()
        store.addPatch("counter", at: Point2(x: 48, y: 48))
        let editor = PatchEditorView(store: store)
        editor.frame = CGRect(x: 0, y: 0, width: 700, height: 500)
        let window = NSWindow(contentRect: editor.frame, styleMask: [.titled], backing: .buffered, defer: true)
        window.contentView = editor
        let viewer = ViewerView(store: store)
        defer { _ = viewer }
        editor.update(graph: store.levelGraph, selection: [], reveal: nil, layers: store.document.screen)
        store.frameDidTick()
        #expect(editor.rememberedOutputs > 0)
        store.selectedNodes = Set(store.document.graph.nodes.filter { $0.kind == "counter" }.map(\.id))
        store.deleteSelectedPatches()
        editor.update(graph: store.levelGraph, selection: [], reveal: nil, layers: store.document.screen)
        #expect(editor.rememberedOutputs == 0)
    }

    /// The patches are laid out again only when what they are drawn from changed.
    @Test func theGraphIsLaidOutAgainOnlyWhenItChanged() throws {
        let store = DocumentStore()
        let id = store.addView(.view, patchAt: Point2(x: 48, y: 48))
        let editor = PatchEditorView(store: store)
        editor.frame = CGRect(x: 0, y: 0, width: 900, height: 700)
        func update() {
            editor.update(
                graph: store.levelGraph, selection: store.selectedNodes, reveal: nil,
                layers: store.document.screen, components: store.document.components, registryRevision: store.registryRevision
            )
        }
        update()
        let layer = try #require(store.document.layer(id))
        let node = try #require(store.viewNode(for: layer.id))
        let before = try #require(editor.layoutFrame(of: node.id))
        store.selectedNodes = [node.id]
        update()
        #expect(editor.layoutFrame(of: node.id) == before)
        // A patch moved is laid out where it went.
        store.interactive { $0.graph.update(node.id) { $0.position = Point2(x: $0.position.x + 120, y: $0.position.y) } }
        store.endInteractive("Move")
        update()
        #expect(editor.layoutFrame(of: node.id)?.minX == before.minX + 120)
        // A view made a stack shows a stack's ports, though its patch is as it was.
        let shown = try #require(editor.shownOutputCount(of: node.id))
        #expect(store.viewNode(for: layer.id)?.shownPorts == nil)
        store.convert(layer.id, to: .scrollView)
        update()
        #expect(editor.shownOutputCount(of: node.id) == store.visiblePorts(for: try #require(store.viewNode(for: layer.id))).outputs.count)
        #expect(editor.shownOutputCount(of: node.id) != shown)
    }
}

// MARK: Extensions being written

@Suite struct LinkedExtensionScanTests {
    @Test func aLinkedFolderIsWalkedAwayFromTheMainThread() async throws {
        let folder = Fixture.Folder()
        let source = folder.url.appendingPathComponent("Counter.tangoextension")
        try Fixture.package(script: "function evaluate(i, o) { o.total = 1; }").write(to: source)
        let store = ExtensionStore(directory: folder.url.appendingPathComponent("Installed"))
        try store.link(source)
        let revision = store.revision
        await store.refreshLinkedInBackground()
        #expect(store.revision == revision)
        try Data("function evaluate(i, o) { o.total = 22; } // edited".utf8).write(to: source.appendingPathComponent("patches/count.js"))
        await store.refreshLinkedInBackground()
        #expect(store.revision == revision + 1)
        await store.refreshLinkedInBackground()
        #expect(store.revision == revision + 1)
    }
}
