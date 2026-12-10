import AppKit
import SwiftUI
import Foundation
import Testing
import PaperEngine
import PaperGallery
import PaperModel
import PaperRender
@testable import PaperEditor

/// Templates from the library: containers that are copied into the document as plain views.
@Suite struct LibraryTemplateTests {
    func makeStore() -> (DocumentStore, UndoManager) {
        let store = DocumentStore()
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        return (store, undo)
    }

    func step(_ undo: UndoManager, _ body: () -> Void) {
        undo.beginUndoGrouping()
        body()
        undo.endUndoGrouping()
    }

    @Test func aTemplateIsCopiedInAsPlainViewsWithItsPorts() throws {
        let (store, undo) = makeStore()
        let template = try #require(ComponentLibrary.template("List Section"))
        var first: LayerID?, second: LayerID?
        step(undo) { first = store.insertTemplate(template) }
        let firstID = try #require(first)
        let section = try #require(store.document.layer(firstID))
        #expect(section.name == "List Section")
        #expect(section.kind == .view)
        #expect(section.id != template.root.id)
        #expect(section.children.map(\.name) == ["Header Row", "Rows", "Footer Row"])
        #expect(section.children[1].children.map(\.kind) == [.component, .component])
        #expect(store.fullDocument.components.map(\.name) == ["List Row"])

        // What the root publishes is on its patch, and setting it reaches the text inside.
        let patch = try #require(store.viewNode(for: section.id))
        let ports = store.visiblePorts(for: patch)
        #expect(ports.inputs.map(\.name).suffix(5) == ["Header", "Shows Header", "Footer", "Shows Footer", "Dark"])
        let header = try #require(ports.inputs.first { $0.name == "Header" })
        step(undo) { store.setLiteral(.text("Network"), node: patch.id, port: header.id) }
        #expect(store.document.layer(section.children[0].children[0].id)?.value(.text) == .text("Network"))

        // A second copy shares nothing with the first but the component.
        step(undo) { second = store.insertTemplate(template) }
        let secondID = try #require(second)
        let other = try #require(store.document.layer(secondID))
        #expect(other.name == "List Section 2")
        #expect(Set(other.flattened.map(\.id)).isDisjoint(with: section.flattened.map(\.id)))
        #expect(store.document.layer(other.children[0].children[0].id)?.value(.text) == .text("Section"))
        #expect(store.fullDocument.components.count == 1)

        // Each insert is one undo step.
        undo.undo()
        #expect(store.document.layer(other.id) == nil)
        undo.undo()
        undo.undo()
        #expect(store.document.screen.children.isEmpty)
        #expect(store.fullDocument.components.isEmpty)
    }

    @Test func photoPickerTapSelectsOnceAndCancelKeepsThePicture() throws {
        let store = DocumentStore()
        let template = try #require(ComponentLibrary.groups.first { $0.name == "Presentations" }?.templates.first { $0.name == "Photo Picker" })
        let image = store.addLayer(.image, frame: CGRect(x: 32, y: 78, width: 256, height: 230), name: "Selected Photo")
        let trigger = try #require(store.insertTemplate(template, into: store.document.screen.id))
        let patch = try #require(store.viewNode(for: trigger))
        let ports = store.visiblePorts(for: patch)
        let photo = try #require(ports.outputs.first { $0.name == "Photo" })
        let selected = try #require(ports.outputs.first { $0.name == "Selected" })
        #expect(store.connect(from: PortRef(node: patch.id, port: photo.id), toProperty: .image, of: image))
        if let path = ProcessInfo.processInfo.environment["TANGO_PHOTO_PICKER_DEMO"] {
            try store.package.write(to: URL(fileURLWithPath: path))
        }
        let runtime = Runtime(document: store.fullDocument, registry: store.runtimeRegistry)
        var previews: [UUID] = []
        var native: [UUID] = []
        runtime.previewPhotoSheet = { request, _ in previews.append(request) }
        runtime.pickPhoto = { native.append($0) }
        runtime.tick(dt: 0)
        let button = try #require(store.document.layer(trigger))
        let origin = button.value(.position).pointValue
        let point = Point2(x: origin.x + 40, y: origin.y + 24)
        func tap() {
            runtime.send(.touchDown(point))
            runtime.tick(dt: 1 / 60)
            runtime.send(.touchUp(point))
            runtime.tick(dt: 1 / 60)
        }
        tap()
        let first = try #require(previews.first)
        #expect(native.isEmpty && previews.count == 1)
        runtime.finishPickingPhoto(first, name: "library:sample")
        runtime.tick(dt: 1 / 60)
        #expect(runtime.resolved.find(image)?.value(.image) == .text("library:sample"))
        #expect(runtime.outputValue(PortRef(node: patch.id, port: selected.id)) == .pulse(true))
        tap()
        let second = try #require(previews.last)
        #expect(second != first)
        runtime.finishPickingPhoto(second, name: nil)
        runtime.tick(dt: 1 / 60)
        #expect(runtime.resolved.find(image)?.value(.image) == .text("library:sample"))
        #expect(runtime.outputValue(PortRef(node: patch.id, port: selected.id)) == .pulse(false))
        runtime.previewPhotoSheet = nil
        tap()
        #expect(native.count == 1 && previews.count == 2)
    }

    @Test func photoPickerShowsFirstPageBeforeIndexAndReusesLoads() async {
        let indexing = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        var calls: [MacPickerLibrary.Part] = []
        let source = MacPickerSource { part, _ in
            calls.append(part)
            if part == .photos {
                indexing.continuation.yield(())
                for await _ in release.stream { break }
            }
            return MacPickerLibrary(photos: .pictures([]))
        }
        let first = Task { await source.open(collections: false) }
        for await _ in indexing.stream { break }
        #expect(source.snapshots[.firstPage] != nil)
        #expect(source.snapshots[.photos] == nil)
        let second = Task { await source.open(collections: false) }
        release.continuation.finish()
        await first.value
        await second.value
        await source.open(collections: false)
        #expect(calls.first == .firstPage && calls.count == 3 && Set(calls) == [.firstPage, .photos, .pinned])
        await source.open(collections: true)
        await source.open(collections: true)
        #expect(calls.count == 4 && calls.last == .collections)
        let oldThumbnails = source.thumbnails
        source.invalidate()
        #expect(source.snapshots.isEmpty && oldThumbnails !== source.thumbnails)
        await source.open(collections: false)
        #expect(calls.count == 7 && Set(calls.suffix(3)) == [.firstPage, .pinned, .photos])
    }

    @Test func dateIndexStopsReadingAssetsWhenCancelled() async throws {
        let order = try MacPickerLibrary.newestFirst(count: 3) { Date(timeIntervalSince1970: [2, 4, 1][$0]) }
        #expect(order == [1, 0, 2])
        let reads = await Task {
            var count = 0
            do {
                _ = try MacPickerLibrary.newestFirst(count: 1_000) { index in
                    count += 1
                    if index == 3 { withUnsafeCurrentTask { $0?.cancel() } }
                    return .distantPast
                }
                Issue.record("A cancelled date index finished")
            } catch { #expect(error is CancellationError) }
            return count
        }.value
        #expect(reads == 4)
    }

    @Test func lastSheetClosingOrLibraryChangingCancelsPendingIndex() async {
        for invalidate in [false, true] {
            let started = AsyncStream<Void>.makeStream()
            let pending = AsyncStream<Void>.makeStream()
            let source = MacPickerSource { part, publish in
                let snapshot = MacPickerLibrary(photos: .pictures([]))
                if part == .photos {
                    started.continuation.yield(())
                    for await _ in pending.stream { break }
                    #expect(Task.isCancelled)
                    publish(snapshot)
                }
                return snapshot
            }
            let first = UUID(), second = UUID()
            source.sheetClosed(UUID())
            source.sheetOpened(first)
            source.sheetOpened(first)
            source.sheetOpened(second)
            let opening = Task { await source.open(collections: false) }
            for await _ in started.stream { break }
            source.sheetClosed(first)
            source.sheetClosed(first)
            #expect(source.revision == 0 && source.snapshots[.firstPage] != nil)
            if invalidate { source.invalidate() }
            source.sheetClosed(second)
            await opening.value
            #expect(source.snapshots[.photos] == nil)
            #expect((source.snapshots[.firstPage] == nil) == invalidate)
        }
    }

    @Test func recentlySavedReusesTheKnownNewestPhotoOnlyWhenItBelongsToTheAlbum() async {
        let photo = PreviewPhoto(title: "New", album: "Photos", source: .reference("new", { _ in nil }))
        let recent = MacPickerLibrary.Album(id: "recent", name: "Recently Saved", pictures: [photo])
        let other = MacPickerLibrary.Album(id: "other", name: "Other", pictures: [])
        var covers: [MacPickerLibrary.Album] = []
        let source = MacPickerSource { part, publish in
            switch part {
            case .firstPage: return MacPickerLibrary(photos: .pictures([photo]), recentAlbumID: recent.id)
            case .photos: return MacPickerLibrary(photos: .pictures([photo]))
            case let .cover(album):
                covers.append(album)
                return await MacPickerLibrary.fetch(part, publish: publish)
            default: return MacPickerLibrary(photos: .pictures([]))
            }
        }
        await source.open(collections: false)
        await source.loadAlbum(.cover(recent), revision: source.revision)
        await source.loadAlbum(.cover(other), revision: source.revision)
        #expect(covers == [other])
        #expect(source.snapshots[.cover(recent)]?.photos.first?.id == photo.id)
        #expect(source.snapshots[.cover(other)]?.photos.isEmpty == true)
    }

    @Test func collectionsShowsShelvesBeforeScanFinishesAndLoadsAlbumsOnDemand() async {
        let scanned = AsyncStream<Void>.makeStream()
        let resume = AsyncStream<Void>.makeStream()
        let photo = PreviewPhoto(title: "Cover", album: "Weekend", source: .reference("cover", { _ in nil }))
        let album = MacPickerLibrary.Album(id: "weekend", name: "Weekend", pictures: [photo])
        let listed = MacPickerLibrary(photos: .pictures([]), albums: [album])
        var calls: [MacPickerLibrary.Part] = []
        let source = MacPickerSource { part, publish in
            calls.append(part)
            if part == .collections {
                publish(listed)
                scanned.continuation.yield(())
                for await _ in resume.stream { break }
                return listed
            }
            if part == .pinned { return MacPickerLibrary(photos: .pictures([]), pinned: [album]) }
            return await MacPickerLibrary.fetch(part, publish: publish)
        }
        let opening = Task { await source.open(collections: true) }
        for await _ in scanned.stream { break }
        #expect(source.snapshots[.collections]?.albums.first == album)
        #expect(!source.collectionsComplete && !calls.contains(.album(album)) && !calls.contains(.cover(album)))
        let revision = source.revision
        await source.loadAlbum(.cover(album), revision: revision)
        await source.loadAlbum(.cover(album), revision: revision)
        #expect(calls.filter { $0 == .cover(album) }.count == 1 && !calls.contains(.album(album)))
        #expect(source.snapshots[.cover(album)]?.photos.first?.id == photo.id)
        await source.loadAlbum(.album(album), revision: revision)
        #expect(source.snapshots[.album(album)]?.photos.first?.id == photo.id)
        resume.continuation.finish()
        await opening.value
        #expect(source.collectionsComplete && source.snapshots[.pinned]?.pinned.first == album)
        source.invalidate()
        await source.loadAlbum(.cover(album), revision: revision)
        #expect(source.snapshots.isEmpty && !source.collectionsComplete)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["TANGO_TEST_PICKER_WINDOW"] != nil))
    func photoPickerOpensInsideTheViewerOnlyForLocalTouches() async throws {
        let store = DocumentStore()
        let template = try #require(ComponentLibrary.template("Photo Picker"))
        let root = try #require(store.insertTemplate(template))
        let patch = try #require(store.viewNode(for: root))
        let photo = try #require(store.visiblePorts(for: patch).outputs.first { $0.name == "Photo" })
        let multiple = try #require(store.visiblePorts(for: patch).inputs.first { $0.name == "Select Multiple" })
        store.setLiteral(.bool(true), node: patch.id, port: multiple.id)
        let view = ViewerView(store: store)
        let pixels = try #require(NSImage(systemSymbolName: "photo", accessibilityDescription: nil)?.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let picture = try await view.host.photoPicker.keepLibraryImage(pixels)
        let fixture = PreviewPhoto(title: "Test photo", album: "Test", source: .reference(picture, { [weak view] size in
            view?.host.photoPicker.image(named: picture, maxPixels: size)
        }))
        // A populated library makes both tabs measurable without asking for the tester's photos.
        let pictures = (0..<21).map { index in
            let color = NSColor(calibratedHue: CGFloat(index % 9) / 9, saturation: 0.38, brightness: 0.85, alpha: 1)
            let tile = NSImage(size: NSSize(width: 120, height: 120), flipped: false) { bounds in
                color.setFill()
                bounds.fill()
                return true
            }
            let image = tile.cgImage(forProposedRect: nil, context: nil, hints: nil)
            return PreviewPhoto(title: "Photo \(index)", album: "Test", source: .reference("test:\(index)", { _ in image }))
        }
        func albums(_ titles: [String]) -> [MacPickerLibrary.Album] {
            titles.enumerated().map { index, title in
                MacPickerLibrary.Album(id: title, name: title, pictures: [pictures[index]])
            }
        }
        let library = MacPickerLibrary(photos: .pictures(pictures),
            pinned: albums(["Favorites", "Recently Saved", "Screenshots"]), albums: albums(["Travel", "Garden", "Family", "Beach"]),
            shared: albums(["Weekend", "Holidays", "Friends"]), people: albums(["Sam", "Alex", "Scout"]))
        var libraryLoads = 0
        view.macPickerSource = MacPickerSource(fetch: { part, publish in
            libraryLoads += 1
            switch part {
            case .cover, .album: return await MacPickerLibrary.fetch(part, publish: publish)
            default: break
            }
            return library
        })
        view.usesDevice = true
        view.fillsWindow = true
        let screen = view.host.screenSize
        // The test runner can sit behind the editor even while its test window is ordered front.
        final class VisibleWindow: NSWindow {
            override var occlusionState: NSWindow.OcclusionState { .visible }
        }
        let window = VisibleWindow(contentRect: CGRect(origin: .zero, size: screen), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        window.orderFrontRegardless()
        defer { view.stop(); window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(250))
        view.layoutSubtreeIfNeeded()
        let location = try #require(store.document.layer(root)).value(.position).pointValue
        let point = Point2(x: location.x + 40, y: location.y + 24)
        func sheet() -> NSHostingView<ViewerPhotoPicker>? {
            view.subviews.compactMap { $0 as? NSHostingView<ViewerPhotoPicker> }.first
        }
        var requests = 0
        let present = view.runtime.previewPhotoSheet
        view.runtime.previewPhotoSheet = { request, dark in
            requests += 1
            present?(request, dark)
        }
        view.receivePhone(.touchBegan(id: 1000, point), onScreenOf: screen)
        view.advance(by: 1 / 60)
        view.receivePhone(.touchEnded(id: 1000, point), onScreenOf: screen)
        view.advance(by: 1 / 60)
        #expect(sheet() == nil && requests == 1)
        func tap() {
            view.runtime.send(.touchDown(point))
            view.advance(by: 1 / 60)
            view.runtime.send(.touchUp(point))
            view.advance(by: 1 / 60)
        }
        tap()
        let picker = try #require(sheet(), "Expected a local presentation after \(requests) requests at \(point)")
        if let path = ProcessInfo.processInfo.environment["TANGO_TEST_PICKER_PICTURE"] {
            // Let the sheet finish entering and visible thumbnails load before taking its picture.
            try await Task.sleep(for: .seconds(1))
            let bitmap = try #require(picker.bitmapImageRepForCachingDisplay(in: picker.bounds))
            picker.cacheDisplay(in: picker.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            let model = picker.rootView
            for (suffix, collections) in [("collections", true), ("selected", false)] {
                let capture = NSHostingView(rootView: ViewerPhotoPicker(photos: model.photos, screenWidth: model.screenWidth,
                    dark: false, multiple: true, close: {}, choose: { _, _ in }, source: view.macPickerSource,
                    importPhotos: { _, _ in }, collections: collections, selection: collections ? [] : Array(pictures.prefix(2))))
                capture.frame = picker.frame
                view.addSubview(capture)
                capture.layoutSubtreeIfNeeded()
                capture.rootView.presentation.present()
                try await Task.sleep(for: .milliseconds(500))
                let shot = try #require(capture.bitmapImageRepForCachingDisplay(in: capture.bounds))
                capture.cacheDisplay(in: capture.bounds, to: shot)
                let output = URL(fileURLWithPath: path).deletingPathExtension().appendingPathExtension(suffix + ".png")
                try shot.representation(using: .png, properties: [:])?.write(to: output)
                capture.removeFromSuperview()
            }
        }
        try await Task.sleep(for: .milliseconds(50))
        #expect(libraryLoads >= 1)
        #expect(picker.rootView.presentation.shown)
        // A populated sheet keeps the photo grid in a viewport smaller than its content.
        func verticalScrollView(in node: NSView) -> NSScrollView? {
            if let scroll = node as? NSScrollView, let document = scroll.documentView,
               document.frame.height > scroll.contentView.bounds.height + 20 { return scroll }
            return node.subviews.lazy.compactMap { verticalScrollView(in: $0) }.first
        }
        for _ in 0..<60 {
            picker.layoutSubtreeIfNeeded()
            if verticalScrollView(in: picker) != nil { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let scroll = try #require(verticalScrollView(in: picker))
        // The viewport extends under the header. Its initial top spacing scrolls with the photos.
        let viewport = scroll.convert(scroll.bounds, to: picker)
        #expect(viewport.height > picker.bounds.height * 0.90)
        try await picker.rootView.choose([fixture]) { _ in }
        #expect(picker.rootView.presentation.dismissing)
        for _ in 0..<60 where sheet() != nil { try await Task.sleep(for: .milliseconds(20)) }
        view.advance(by: 1 / 60)
        let name = try #require(view.runtime.outputValue(PortRef(node: patch.id, port: photo.id))?.textValue)
        #expect(view.host.renderer.imageProvider?(name) != nil)
        #expect(sheet() == nil)
        tap()
        try #require(sheet()).rootView.close()
        for _ in 0..<60 where sheet() != nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(sheet() == nil)
        view.advance(by: 1 / 60)
        #expect(view.runtime.outputValue(PortRef(node: patch.id, port: photo.id)) == .text(name))
    }

    @Test func framedViewerRoutesMouseEventsToTheInsertedPhotoPicker() async throws {
        let store = DocumentStore(package: DocumentPackage(document: .blank(for: .iPhone18Pro)))
        let template = try #require(ComponentLibrary.template("Photo Picker"))
        let button = try #require(store.insertTemplate(template))
        let view = ViewerView(store: store)
        view.usesDevice = true
        view.fillsWindow = true
        view.macPickerSource = MacPickerSource(fetch: { _, _ in MacPickerLibrary(photos: .pictures([])) })
        let cell = ViewerDeckCell(id: nil, viewer: view, documentStore: store)
        cell.setDocumentFrame(document: store.fullDocument, scope: nil, showsDeviceFrame: true, showsDynamicIsland: true)
        final class VisibleWindow: NSWindow {
            override var occlusionState: NSWindow.OcclusionState { .visible }
        }
        let window = VisibleWindow(contentRect: CGRect(x: 0, y: 0, width: 360, height: 720), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = cell
        window.orderFrontRegardless()
        defer { view.stop(); window.orderOut(nil) }
        cell.layoutSubtreeIfNeeded()
        let origin = try #require(store.document.layer(button)).value(.position).pointValue
        let point = Point2(x: origin.x + 40, y: origin.y + 24)
        view.advance(by: 1 / 60)
        view.runtime.send(.touchDown(point))
        view.advance(by: 1 / 60)
        view.runtime.send(.touchUp(point))
        view.advance(by: 1 / 60)
        let sheet = try #require(view.subviews.compactMap { $0 as? NSHostingView<ViewerPhotoPicker> }.first)
        cell.layoutSubtreeIfNeeded()
        let tilt = DeviceOrientation3D(pitch: 12, yaw: 22)
        for tilting in [false, true] {
            cell.isTiltMode = tilting
            if tilting { cell.setOrientation(tilt) }
            #expect(CATransform3DIsIdentity(cell.screenTransform))
            for fraction in [0.15, 0.5, 0.92] {
                let point = sheet.convert(NSPoint(x: sheet.bounds.midX, y: sheet.bounds.height * fraction), to: cell.superview)
                let hit = try #require(cell.hitTest(point))
                #expect(hit === sheet || hit.isDescendant(of: sheet))
            }
        }
        sheet.rootView.close()
        for _ in 0..<60 where view.hasPhotoSheet { try await Task.sleep(for: .milliseconds(20)) }
        #expect(!view.hasPhotoSheet)
        #expect(cell.orientation == tilt)
        #expect(!CATransform3DIsIdentity(cell.screenTransform))
    }

    @Test func everyTemplateInsertsAndRuns() throws {
        for template in ComponentLibrary.templates {
            let (store, undo) = makeStore()
            var made: LayerID?
            step(undo) { made = store.insertTemplate(template) }
            let madeID = try #require(made, "\(template.name)")
            let layer = try #require(store.document.layer(madeID), "\(template.name)")
            // Nothing it published was dropped on the way in.
            let published = store.viewNode(for: layer.id)?.published ?? []
            #expect(Set(published.map(\.name)) == Set((template.publishedInputs + template.publishedOutputs).map(\.name)), "\(template.name)")
            if let content = template.contentName {
                #expect(layer.flattened.contains { $0.name == content && $0.kind.canHaveChildren }, "\(template.name)")
            }
            let runtime = Runtime(document: store.fullDocument, registry: store.runtimeRegistry)
            runtime.advance(seconds: 0.5)
            #expect(!runtime.needsAnotherFrame, "\(template.name) never comes to rest")
        }
    }

    @Test func anAgentAddsATemplateAndFillsIt() throws {
        let store = DocumentStore()
        let result = AssistantToolbox(store: store).call("edit_document", input: ["operations": [
            ["op": "insert_template", "template": "list section", "name": "Network", "ref": "section", "properties": ["x": 16, "y": 120]],
            ["op": "set_inputs", "patch": "section", "inputs": ["Header": "Network", "Footer": "Known networks are joined automatically.", "Shows Footer": true]],
            ["op": "insert_component", "component": "List Row", "parent": "Rows", "name": "Third Row", "inputs": ["Title": "Other…"],
             "properties": ["widthMode": "Grow"]],
        ] as [[String: Any]]])
        let answer = (try? JSONSerialization.jsonObject(with: Data(result.text.utf8))) as? [String: Any] ?? [:]
        #expect(!result.isError)
        #expect(answer["errors"] == nil, "\(answer["errors"] ?? "")")

        let section = try #require(store.document.screen.children.first)
        #expect(section.name == "Network")
        #expect(section.value(.position) == .point(Point2(x: 16, y: 120)))
        #expect(section.children[0].children[0].value(.text) == .text("Network"))
        #expect(section.children[2].children[0].value(.text) == .text("Known networks are joined automatically."))
        // The footer is there once it is shown; until then it takes no room.
        #expect(section.children[2].value(.visible) == .bool(true))
        #expect(ComponentLibrary.template("List Section")!.root.children[2].value(.visible) == .bool(false))
        #expect(section.children[1].children.map(\.name) == ["First Row", "Second Row", "Third Row"])

        // An input it does not publish is said to be missing, with what it does publish.
        let wrong = AssistantToolbox(store: store).call("edit_document", input: ["operations": [
            ["op": "set_inputs", "patch": "Network", "inputs": ["Title": "x"]],
        ] as [[String: Any]]])
        #expect(wrong.text.contains("Header, Shows Header, Footer, Shows Footer, Dark"))
        // The prompt lists every template.
        for template in ComponentLibrary.templates {
            #expect(AssistantPrompt.reference(registry: store.runtimeRegistry, components: []).contains("- \(template.name) ("))
        }
    }

    @Test func everyShelfItemHasAPictureForThePatchLibrary() {
        let items = ComponentLibrary.iOS.map { LibraryItem.component($0, shelf: "iOS") } + ComponentLibrary.templates.map(LibraryItem.template)
        for item in items {
            let picture = LibraryPreview.shared.picture(of: item)
            #expect((picture?.size.width ?? 0) > 40, "\(item.name)")
            // `TANGO_LIBRARY_PICTURES_OUT=<folder>` keeps them, to look at the shelf.
            if let folder = ProcessInfo.processInfo.environment["TANGO_LIBRARY_PICTURES_OUT"],
               let data = picture?.representations.compactMap({ $0 as? NSBitmapImageRep }).first?.representation(using: .png, properties: [:]) {
                try? data.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(item.name).png"))
            }
        }
    }

    @Test func aSheetIsDraggedAwayAndBroughtBack() throws {
        let (store, undo) = makeStore()
        let template = try #require(ComponentLibrary.template("Sheet"))
        var made: LayerID?
        step(undo) { made = store.insertTemplate(template) }
        let id = try #require(made)
        let board = store.document.screen.value(.size).sizeValue
        // It covers the screen, whatever device the template was drawn for.
        #expect(store.document.layer(id)?.value(.size) == .size(board))
        #expect(store.document.layer(id)?.value(.position) == .point(.zero))
        let patch = try #require(store.viewNode(for: id))
        let ports = store.visiblePorts(for: patch)
        #expect(ports.inputs.map(\.name).suffix(4) == ["Presented", "Present", "Sheet Height", "Dark"])
        #expect(ports.outputs.map(\.name) == ["Showing", "Progress", "Dismissed"])

        let runtime = Runtime(document: store.fullDocument, registry: store.runtimeRegistry)
        runtime.advance(seconds: 1)
        func find(_ name: String) -> ResolvedLayer? {
            func walk(_ layer: ResolvedLayer) -> ResolvedLayer? { layer.name == name ? layer : layer.children.lazy.compactMap(walk).first }
            return walk(runtime.resolved)
        }
        func output(_ name: String) -> Value? {
            ports.outputs.first { $0.name == name }.flatMap { runtime.outputValue(PortRef(node: patch.id, port: $0.id)) }
        }
        #expect(abs(find("Panel")!.position.y - (board.height - 520)) < 0.5)
        // It floats in from the sides and the bottom, as iOS 26 shows a sheet that is not full height.
        let inset = SystemStyle.sheetInset
        #expect(abs(find("Panel")!.position.x - inset) < 0.5)
        #expect(find("Content")!.size == Size2(width: board.width - 2 * inset, height: 520 - inset - 28))
        #expect(output("Showing") == .bool(true))
        #expect(abs((output("Progress")?.numberValue ?? 0) - 1) < 0.01)
        #expect(!runtime.needsAnotherFrame)

        // A short pull springs back; a long one sends it away.
        func pull(by distance: Double) {
            let start = Point2(x: 200, y: board.height - 500)
            runtime.send(.touchDown(start))
            runtime.tick(dt: 1 / 60)
            for step in 1...10 {
                runtime.send(.touchMoved(Point2(x: start.x, y: start.y + distance * Double(step) / 10)))
                runtime.tick(dt: 1 / 60)
            }
            runtime.send(.touchUp(Point2(x: start.x, y: start.y + distance)))
            runtime.advance(seconds: 2)
        }
        pull(by: 80)
        #expect(output("Showing") == .bool(true))
        #expect(abs(find("Panel")!.position.y - (board.height - 520)) < 0.5)
        pull(by: 300)
        #expect(output("Showing") == .bool(false))
        #expect(abs(find("Panel")!.position.y - board.height) < 0.5)
        #expect(find("Dim") == nil)
        #expect(!runtime.needsAnotherFrame)

        // Its height is an input: a taller sheet rests higher.
        let height = try #require(ports.inputs.first { $0.name == "Sheet Height" })
        step(undo) { store.setLiteral(.number(700), node: patch.id, port: height.id) }
        let taller = Runtime(document: store.fullDocument, registry: store.runtimeRegistry)
        taller.advance(seconds: 1)
        let panel = taller.resolved.find(id)?.children.last
        #expect(abs((panel?.position.y ?? 0) - (board.height - 700)) < 0.5)
    }

    /// A port a template's root publishes is beside the view's own inputs on one patch, and
    /// is found by name: a second "Height" there would never be the one that is meant. (A
    /// component's ports are looked up in its definition, so they may share a name.)
    @Test func noShelfPortIsNamedLikeAViewsOwnInput() {
        let own = Set(ViewInput.all.map { $0.name.lowercased() } + ViewInput.all.map { $0.id.lowercased() })
        for template in ComponentLibrary.templates {
            for port in template.publishedInputs + template.publishedOutputs {
                #expect(!own.contains(port.name.lowercased()), "\(template.name): \(port.name)")
            }
        }
    }
}
