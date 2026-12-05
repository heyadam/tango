import AppKit
import Foundation
import PaperEngine
import PaperModel
import PaperRender
import QuartzCore
import Testing
@testable import PaperEditor

@MainActor
@Suite struct ViewerPhoneFrameTests {
    @Test func iPhone18ProActivates3DFrameAcrossDockedFloatingAndVariations() {
        let store = DocumentStore(package: DocumentPackage(document: .blank(for: .iPhone18Pro)))
        let controller = ViewerPanelController(store: store, live: false)
        defer { controller.close() }
        controller.viewerView.usesDevice = false

        // Floating solo iPhone 18 Pro activates the 3D frame.
        controller.update(
            document: store.runtimeDocument, restartToken: store.restartToken,
            shown: false, docked: false, dockVisible: false,
            showsDeviceFrame: true, showsDynamicIsland: true
        )
        #expect(controller.deckView.hasFramedCell)
        #expect(controller.tiltState.hasFramedPhone)
        #expect(abs(controller.deckView.documentShape - CGFloat(PhoneFrameMetrics.stageAspect)) < 1e-4)

        // Switching to MacBook Pro turns the 3D iPhone frame off cleanly.
        store.setDevice(.macBookPro)
        controller.update(
            document: store.runtimeDocument, restartToken: store.restartToken,
            shown: false, docked: false, dockVisible: false,
            showsDeviceFrame: true, showsDynamicIsland: true
        )
        #expect(!controller.deckView.hasFramedCell)
        #expect(!controller.tiltState.hasFramedPhone)

        // Switching to Resizable turns it off too.
        store.setDevice(.iPhone18Pro)
        store.setResizable()
        controller.update(
            document: store.runtimeDocument, restartToken: store.restartToken,
            shown: false, docked: false, dockVisible: false,
            showsDeviceFrame: true, showsDynamicIsland: true
        )
        #expect(!controller.deckView.hasFramedCell)

        // Back to iPhone 18 Pro with variation slots: every variation cell is framed.
        store.setDevice(.iPhone18Pro)
        for id in ["v1", "v2"] {
            store.viewerDeck.add(ViewerSlot(
                id: id, title: id,
                store: DocumentStore(package: DocumentPackage(document: .blank(for: .iPhone18Pro)))
            ))
        }
        controller.update(
            document: store.runtimeDocument, restartToken: store.restartToken,
            shown: false, slots: store.viewerDeck.slots, docked: true, dockVisible: true,
            showsDeviceFrame: true, showsDynamicIsland: true
        )
        #expect(controller.deckView.allCells.count == 3)
        #expect(controller.deckView.allCells.allSatisfy { $0.frameKind == .iPhone18Pro })
        // ViewerView stays a direct subview of its ViewerDeckCell.
        #expect(controller.deckView.allCells.allSatisfy { $0.viewer.superview === $0 })

        // Toggling showsDeviceFrame off unframes every cell immediately.
        controller.update(
            document: store.runtimeDocument, restartToken: store.restartToken,
            shown: false, slots: store.viewerDeck.slots, docked: true, dockVisible: true,
            showsDeviceFrame: false, showsDynamicIsland: true
        )
        #expect(!controller.deckView.hasFramedCell)
        #expect(controller.deckView.allCells.allSatisfy { $0.frameKind == .none })
    }

    @Test func interactiveTiltTransformsLiveScreenAndHidesWhenFlippedToBack() {
        let store = DocumentStore(package: DocumentPackage(document: .blank(for: .iPhone18Pro)))
        let controller = ViewerPanelController(store: store, live: false)
        defer { controller.close() }
        controller.viewerView.usesDevice = false

        controller.update(
            document: store.runtimeDocument, restartToken: store.restartToken,
            shown: false, docked: false, dockVisible: false,
            showsDeviceFrame: true, showsDynamicIsland: true
        )
        controller.rowView.frame = NSRect(x: 0, y: 0, width: 360, height: 720)
        controller.rowView.layoutSubtreeIfNeeded()

        let cell = controller.deckView.allCells[0]
        #expect(CATransform3DIsIdentity(controller.viewerView.layer?.transform ?? CATransform3DIdentity))
        #expect(controller.viewerView.layer?.isHidden == false)

        // Toggling 3D Tilt mode tilts into the hero angle and transforms the live screen layer.
        controller.toggleTiltMode()
        #expect(controller.tiltState.isTiltMode)
        #expect(!cell.orientation.isIdentity)
        #expect(!CATransform3DIsIdentity(controller.viewerView.layer?.transform ?? CATransform3DIdentity))
        #expect(controller.viewerView.layer?.isHidden == false)

        // Flipping past 90° hides the front OLED screen so the 3D rear camera plateau shows cleanly.
        controller.deckView.setOrientation(DeviceOrientation3D(pitch: 10, yaw: 160))
        #expect(controller.viewerView.layer?.isHidden == true)

        // Toggling Tilt mode off returns to straight-on identity and restores front screen visibility.
        controller.toggleTiltMode()
        #expect(!controller.tiltState.isTiltMode)
        #expect(cell.orientation.isIdentity)
        #expect(controller.viewerView.layer?.isHidden == false)
        #expect(CATransform3DIsIdentity(controller.viewerView.layer?.transform ?? CATransform3DIdentity))
    }

    @Test func dynamicIslandTogglePreservesViewerLayoutAndUnprojectsTiltedPoint() throws {
        let store = DocumentStore(package: DocumentPackage(document: .blank(for: .iPhone18Pro)))
        let controller = ViewerPanelController(store: store, live: false)
        defer { controller.close() }
        controller.viewerView.usesDevice = false

        controller.update(
            document: store.runtimeDocument, restartToken: store.restartToken,
            shown: false, docked: false, dockVisible: false,
            showsDeviceFrame: true, showsDynamicIsland: true
        )
        controller.rowView.frame = NSRect(x: 0, y: 0, width: 340, height: 680)
        controller.rowView.layoutSubtreeIfNeeded()
        let frameWithIsland = controller.viewerView.frame

        controller.update(
            document: store.runtimeDocument, restartToken: store.restartToken,
            shown: false, docked: false, dockVisible: false,
            showsDeviceFrame: true, showsDynamicIsland: false
        )
        controller.rowView.layoutSubtreeIfNeeded()
        #expect(controller.viewerView.frame == frameWithIsland)

        // Verify tilted screen point unprojection wired onto ViewerView.
        let tilt = DeviceOrientation3D(pitch: -12, yaw: 24)
        controller.deckView.setOrientation(tilt)
        let cell = controller.deckView.allCells[0]
        let stageSize = cell.bounds.size
        let proj = PhoneFrameProjection(stageSize: stageSize, orientation: tilt)
        // Project model-space center (0, 0, 0) into stage coordinates and check unprojection lands at viewer center.
        let centerInStage = proj.project(SIMD3(0, 0, 0))
        let unproj = try #require(proj.unprojectToScreen(centerInStage))
        #expect(abs(unproj.x - controller.viewerView.bounds.midX) < 0.5)
        #expect(abs(unproj.y - controller.viewerView.bounds.midY) < 0.5)
    }
}
