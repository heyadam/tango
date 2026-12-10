import AppKit
import Foundation
import PaperEngine
import Testing
import PaperModel
@testable import PaperEditor

/// Device templates size the screen for a phone or a laptop; Resizable lets the Viewer
/// window size it.
@Suite struct DeviceTemplateTests {
    @Test func templatesHaveTheirSizes() {
        #expect(DeviceTemplate.iPhone18Pro.size == Size2(width: 402, height: 874))
        #expect(DeviceTemplate.macBookPro.size == Size2(width: 1440, height: 900))
        // 16:10.
        #expect(DeviceTemplate.macBookPro.size.width / DeviceTemplate.macBookPro.size.height == 1.6)
        #expect(DeviceTemplate.matching(Size2(width: 1440, height: 900)) == .macBookPro)
        #expect(DeviceTemplate.matching(Size2(width: 390, height: 844)) == nil)
    }

    @Test func devicesAreFoundByTheirNamesAndOldOnes() {
        #expect(DeviceTemplate.named("MacBook Pro") == .macBookPro)
        #expect(DeviceTemplate.named("Desktop") == .macBookPro)
        #expect(DeviceTemplate.named("macbook-pro") == .macBookPro)
        #expect(DeviceTemplate.named("iphone") == .iPhone18Pro)
        #expect(DeviceTemplate.named("watch") == nil)
        #expect(DeviceTemplate.named(" ") == nil)
    }

    @Test func resizableIsKeptInTheFileOnlyWhenOn() throws {
        var document = Document.blank()
        let plain = String(decoding: try JSONEncoder().encode(document), as: UTF8.self)
        #expect(!plain.contains("resizable"))
        document.resizable = true
        let read = try JSONDecoder().decode(Document.self, from: JSONEncoder().encode(document))
        #expect(read.resizable)
        #expect(try !JSONDecoder().decode(Document.self, from: Data(plain.utf8)).resizable)
    }

    @Test func draggingTheResizableViewerSizesTheScreenInOneUndoStep() {
        let store = DocumentStore(package: DocumentPackage(document: .blank()))
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo

        // Not resizable: the window's size is not the screen's.
        undo.beginUndoGrouping()
        store.resizeScreen(to: Size2(width: 500, height: 500), live: false)
        undo.endUndoGrouping()
        #expect(store.document.screen.value(.size).sizeValue == DeviceTemplate.iPhone18Pro.size)

        undo.beginUndoGrouping()
        store.setResizable()
        undo.endUndoGrouping()
        #expect(store.fullDocument.resizable)
        // Choosing Resizable keeps the size until the window is dragged.
        #expect(store.document.screen.value(.size).sizeValue == DeviceTemplate.iPhone18Pro.size)

        undo.beginUndoGrouping()
        store.resizeScreen(to: Size2(width: 600.4, height: 700), live: true)
        store.resizeScreen(to: Size2(width: 820.6, height: 512), live: true)
        store.endScreenResize()
        undo.endUndoGrouping()
        #expect(store.document.screen.value(.size).sizeValue == Size2(width: 821, height: 512))

        undo.undo()
        #expect(store.document.screen.value(.size).sizeValue == DeviceTemplate.iPhone18Pro.size)
        #expect(store.fullDocument.resizable)

        // A device ends Resizable.
        undo.beginUndoGrouping()
        store.setDevice(.macBookPro)
        undo.endUndoGrouping()
        #expect(!store.fullDocument.resizable)
        #expect(store.document.screen.value(.size).sizeValue == DeviceTemplate.macBookPro.size)
    }

    @Test func theResizableViewerLeavesAnOpenComponentAlone() throws {
        let store = DocumentStore(package: DocumentPackage(document: .blank()))
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        undo.beginUndoGrouping()
        let box = try #require(store.addView(.view, name: "Box"))
        store.selectedLayers = [box]
        let component = try #require(store.createComponentFromSelection(named: "Box"))
        store.setResizable()
        undo.endUndoGrouping()
        let before = store.fullDocument

        store.enterComponent(component)
        undo.beginUndoGrouping()
        store.resizeScreen(to: Size2(width: 700, height: 500), live: true)
        store.endScreenResize()
        undo.endUndoGrouping()
        #expect(store.fullDocument == before)
    }

    /// A color picker's change still waiting to end when a drag of the Viewer starts is
    /// undone apart from the resize.
    @Test func aResizeIsItsOwnUndoStepAfterAPendingChange() throws {
        let store = DocumentStore(package: DocumentPackage(document: .blank()))
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        undo.beginUndoGrouping()
        let box = try #require(store.addView(.view, name: "Box"))
        store.setResizable()
        undo.endUndoGrouping()

        undo.beginUndoGrouping()
        store.setProperty(.opacity, of: box, to: .number(0.5), interactive: true)
        store.endInteractiveSoon("Change Opacity")
        undo.endUndoGrouping()

        undo.beginUndoGrouping()
        store.beginGesture()
        store.resizeScreen(to: Size2(width: 640, height: 480), live: true)
        store.endScreenResize()
        undo.endUndoGrouping()
        #expect(store.document.screen.value(.size).sizeValue == Size2(width: 640, height: 480))

        undo.undo()
        #expect(store.document.screen.value(.size).sizeValue == DeviceTemplate.iPhone18Pro.size)
        #expect(store.document.layer(box)?.value(.opacity) == .number(0.5))
        undo.undo()
        #expect(store.document.layer(box)?.value(.opacity) != .number(0.5))
    }

    @Test func anAgentCanPickResizable() {
        let store = DocumentStore(package: DocumentPackage(document: .blank()))
        let res = AssistantToolbox(store: store).call("edit_document", input: ["operations": [
            ["op": "set_device", "device": "Resizable"],
        ]])
        #expect(!res.isError, "\(res.text)")
        #expect(store.fullDocument.resizable)
    }

    /// An agent is told what the screen is sized for, so it knows when the person drags it.
    @Test func anAgentIsToldTheDevice() throws {
        let store = DocumentStore(package: DocumentPackage(document: .blank()))
        let toolbox = AssistantToolbox(store: store)
        #expect((toolbox.describe()["device"] as? String)?.hasPrefix("iPhone 18 Pro, ") == true)
        store.setResizable()
        let resizable = try #require(toolbox.describe()["device"] as? String)
        #expect(resizable.hasPrefix("Resizable"))
        #expect(resizable.contains("any size"))
    }

    /// `view_prototype` with a size draws the screen at that size and leaves the document alone.
    @Test func anAgentLooksAtAnotherSizeWithoutChangingIt() {
        let store = DocumentStore(package: DocumentPackage(document: .blank()))
        let before = store.fullDocument
        let toolbox = AssistantToolbox(store: store)
        let look = toolbox.call("view_prototype", input: ["size": ["width": 700, "height": 500]])
        #expect(!look.isError, "\(look.text)")
        #expect(look.text.contains("700 × 500"))
        #expect(look.image.flatMap { NSBitmapImageRep(data: $0) }.map { NSSize(width: $0.pixelsWide, height: $0.pixelsHigh) } == NSSize(width: 700, height: 500))
        #expect(store.fullDocument == before)
        #expect(toolbox.call("view_prototype", input: ["size": ["width": 0, "height": 500]]).isError)
        #expect(toolbox.call("view_prototype", input: ["size": ["width": 3001, "height": 500]]).isError)
        #expect(toolbox.call("view_prototype", input: ["size": "large"]).isError)
    }

    @Test func choosingADeviceSizesTheScreenAsOneUndoStep() {
        let store = DocumentStore()
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        let before = store.document.screen.value(.size).sizeValue

        undo.beginUndoGrouping()
        store.setDevice(.macBookPro)
        undo.endUndoGrouping()
        #expect(store.document.screen.value(.size).sizeValue == DeviceTemplate.macBookPro.size)

        undo.beginUndoGrouping()
        store.setDevice(.iPhone18Pro)
        undo.endUndoGrouping()
        #expect(DeviceTemplate.matching(store.document.screen.value(.size).sizeValue) == .iPhone18Pro)

        undo.undo()
        undo.undo()
        #expect(store.document.screen.value(.size).sizeValue == before)
    }

    @Test func aNewDocumentIsSizedForTheIPhone18Pro() {
        let store = DocumentStore(package: DocumentPackage(document: .blank()))
        #expect(DeviceTemplate.matching(store.document.screen.value(.size).sizeValue) == .iPhone18Pro)
        // A document that never stored a size keeps the one it was made with.
        #expect(Document().screen.value(.size).sizeValue == Size2(width: 390, height: 844))
    }

    @Test func thePromptNamesTheDevices() {
        #expect(AssistantPrompt.reference(registry: .standard, components: []).contains("iPhone 18 Pro 402 × 874"))
    }
}
