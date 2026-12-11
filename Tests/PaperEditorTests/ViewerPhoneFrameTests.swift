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
        // Each Viewer sits in its cell's screen mount, which carries the 3D transform.
        #expect(controller.deckView.allCells.allSatisfy { $0.viewer.superview?.superview === $0 })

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
        let flatSize = controller.viewerView.bounds.size
        #expect(CATransform3DIsIdentity(cell.screenTransform))
        #expect(cell.showsScreen)

        // Toggling 3D Tilt mode tilts into the hero angle and transforms the live screen.
        controller.toggleTiltMode()
        #expect(controller.tiltState.isTiltMode)
        #expect(!cell.orientation.isIdentity)
        #expect(!CATransform3DIsIdentity(cell.screenTransform))
        #expect(cell.showsScreen)
        // AppKit's own transform on the Viewer's layer is never touched.
        #expect(CATransform3DIsIdentity(controller.viewerView.layer?.transform ?? CATransform3DIdentity))
        // Tilting does not resize the prototype (nor a recording of it).
        #expect(controller.viewerView.bounds.size == flatSize)

        // Flipping past 90° hides the front OLED screen so the 3D rear camera plateau shows cleanly.
        controller.deckView.setOrientation(DeviceOrientation3D(pitch: 10, yaw: 160))
        #expect(!cell.showsScreen)
        #expect(controller.viewerView.bounds.size == flatSize)

        // Toggling Tilt mode off returns to straight-on identity and restores front screen visibility.
        controller.toggleTiltMode()
        #expect(!controller.tiltState.isTiltMode)
        #expect(cell.orientation.isIdentity)
        #expect(cell.showsScreen)
        #expect(CATransform3DIsIdentity(cell.screenTransform))
    }

    @Test func dynamicIslandTogglePreservesViewerLayout() {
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
    }

    // MARK: Clicks

    private func mouse(_ type: NSEvent.EventType, at point: NSPoint, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: flags, timestamp: 0, windowNumber: 0,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        )!
    }

    /// Where `artboard` (an iPhone 18 Pro point, y down) is drawn, in `root`'s coordinates:
    /// the chassis' own projection, not the Viewer's.
    private func drawnPoint(of artboard: CGPoint, in cell: ViewerDeckCell, root: NSView) throws -> NSPoint {
        let stage = try #require(cell.stageRect)
        let projection = PhoneFrameProjection(stageSize: stage.size, orientation: cell.orientation)
        let model = SIMD3<Float>(
            Float(artboard.x - PhoneFrameMetrics.screenWidth / 2),
            Float(PhoneFrameMetrics.screenHeight / 2 - artboard.y),
            0
        )
        let inStage = projection.project(model)
        return cell.convert(NSPoint(x: inStage.x + stage.minX, y: inStage.y + stage.minY), to: root)
    }

    /// A click where the chassis draws `artboard` reaches the Viewer and touches that point of
    /// the prototype: through the row's `hitTest`, the cell's unprojection and the Viewer's own
    /// mapping, as a real click goes.
    private func expectClick(at artboard: CGPoint, on cell: ViewerDeckCell, root: NSView) throws {
        let point = try drawnPoint(of: artboard, in: cell, root: root)
        let hit = root.hitTest(point)
        #expect(hit === cell.viewer)
        let event = mouse(.leftMouseDown, at: point)
        let touched = cell.viewer.artboardPoint(view: cell.viewer.viewLocation(for: event))
        #expect(abs(touched.x - artboard.x) < 0.75, "x: \(touched.x) for \(artboard.x)")
        #expect(abs(touched.y - artboard.y) < 0.75, "y: \(touched.y) for \(artboard.y)")
    }

    @Test func clicksLandWhereTheFramedScreenIsDrawnStraightAndTilted() throws {
        let store = DocumentStore(package: DocumentPackage(document: .blank(for: .iPhone18Pro)))
        let controller = ViewerPanelController(store: store, live: false)
        defer { controller.close() }
        controller.viewerView.usesDevice = false
        controller.update(
            document: store.runtimeDocument, restartToken: store.restartToken,
            shown: false, docked: false, dockVisible: false,
            showsDeviceFrame: true, showsDynamicIsland: true
        )
        let root = controller.rowView
        root.frame = NSRect(x: 0, y: 0, width: 360, height: 720)
        root.layoutSubtreeIfNeeded()
        let cell = controller.deckView.allCells[0]
        let points = [CGPoint(x: 201, y: 437), CGPoint(x: 60, y: 120), CGPoint(x: 340, y: 780)]

        for point in points { try expectClick(at: point, on: cell, root: root) }
        for tilt in [DeviceOrientation3D(pitch: -12, yaw: 24), DeviceOrientation3D(pitch: 20, yaw: -35, roll: 6)] {
            controller.deckView.setOrientation(tilt)
            for point in points { try expectClick(at: point, on: cell, root: root) }
        }

        // A screen corner's square tip is outside the rounded screen: the click turns the phone
        // (the cell takes it), it does not touch the prototype.
        controller.deckView.setOrientation(.identity)
        let corner = try drawnPoint(of: CGPoint(x: 2, y: 2), in: cell, root: root)
        #expect(root.hitTest(corner) === cell)

        // Facing away there is no screen to hover: the Viewer is told nothing is under the pointer.
        controller.deckView.setOrientation(DeviceOrientation3D(pitch: 0, yaw: 170))
        let middle = cell.convert(NSPoint(x: cell.bounds.midX, y: cell.bounds.midY), to: root)
        #expect(cell.viewer.screenLocation(for: mouse(.mouseMoved, at: middle)) == nil)
    }

    @Test func clicksLandOnADockedVariationUnderItsCaption() throws {
        let store = DocumentStore(package: DocumentPackage(document: .blank(for: .iPhone18Pro)))
        store.viewerDeck.add(ViewerSlot(
            id: "v1", title: "v1",
            store: DocumentStore(package: DocumentPackage(document: .blank(for: .iPhone18Pro)))
        ))
        let controller = ViewerPanelController(store: store, live: false)
        defer { controller.close() }
        controller.viewerView.usesDevice = false
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 720),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        let stage = DockedViewerStageView(frame: NSRect(x: 0, y: 0, width: 760, height: 720))
        window.contentView = stage
        controller.attachDock(stage)
        defer {
            controller.detachDock(stage)
            window.contentView = nil
        }
        controller.update(
            document: store.runtimeDocument, restartToken: store.restartToken,
            shown: true, slots: store.viewerDeck.slots, docked: true, dockVisible: true,
            showsDeviceFrame: true, showsDynamicIsland: true
        )
        stage.layoutSubtreeIfNeeded()
        let variation = try #require(controller.deckView.allCells.last)
        #expect(variation.id == "v1")
        #expect(variation.frameKind == .iPhone18Pro)

        try expectClick(at: CGPoint(x: 120, y: 300), on: variation, root: stage)
        controller.deckView.setOrientation(DeviceOrientation3D(pitch: 10, yaw: -20))
        try expectClick(at: CGPoint(x: 120, y: 300), on: variation, root: stage)
    }

    @Test func tiltModePicksAViewWhenTheAssistantAsksForOne() throws {
        let store = DocumentStore(package: DocumentPackage(document: .blank(for: .iPhone18Pro)))
        let controller = ViewerPanelController(store: store, live: false)
        defer { controller.close() }
        controller.viewerView.usesDevice = false
        controller.update(
            document: store.runtimeDocument, restartToken: store.restartToken,
            shown: false, docked: false, dockVisible: false,
            showsDeviceFrame: true, showsDynamicIsland: true
        )
        let root = controller.rowView
        root.frame = NSRect(x: 0, y: 0, width: 360, height: 720)
        root.layoutSubtreeIfNeeded()
        let cell = controller.deckView.allCells[0]
        controller.setTiltMode(true)
        #expect(controller.viewerView.isTiltInspecting)

        // In 3D mode a drag turns the phone...
        let middle = try drawnPoint(of: CGPoint(x: 201, y: 437), in: cell, root: root)
        #expect(root.hitTest(middle) === cell)
        // ...unless a view is being picked: then the click goes to the screen.
        store.isPickingViewerView = true
        #expect(root.hitTest(middle) === controller.viewerView)
        store.isPickingViewerView = false
    }

    // MARK: Window and variations

    @Test func theFloatingWindowKeepsItsWidthAsTheFrameTurnsOnAndOff() {
        let store = DocumentStore(package: DocumentPackage(document: .blank(for: .iPhone18Pro)))
        let controller = ViewerPanelController(store: store, live: false)
        defer { controller.close() }
        controller.viewerView.usesDevice = false
        func update(frame: Bool) {
            controller.update(
                document: store.runtimeDocument, restartToken: store.restartToken,
                shown: false, docked: false, dockVisible: false,
                showsDeviceFrame: frame, showsDynamicIsland: true
            )
            controller.rowView.layoutSubtreeIfNeeded()
        }
        update(frame: true)
        let width = controller.panelFrame.width
        #expect(width > 0)
        for frame in [false, true, false, true] {
            update(frame: frame)
            #expect(abs(controller.panelFrame.width - width) <= 1, "\(controller.panelFrame.width) after frame \(frame)")
        }
        // Tilted too: the Viewer inside is drawn smaller, the window is not.
        controller.deckView.setOrientation(DeviceOrientation3D(pitch: 30, yaw: 50))
        update(frame: false)
        update(frame: true)
        #expect(abs(controller.panelFrame.width - width) <= 1)
    }

    /// A variation follows its store a turn of the main actor after a change.
    private func until(_ condition: () -> Bool) async {
        for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
    }

    @Test func aVariationThatGainsTheFrameTurnsWithItsSiblings() async {
        let store = DocumentStore(package: DocumentPackage(document: .blank(for: .iPhone18Pro)))
        let controller = ViewerPanelController(store: store, live: false)
        defer { controller.close() }
        controller.viewerView.usesDevice = false
        let variationStore = DocumentStore(package: DocumentPackage(document: .blank(for: .macBookPro)))
        store.viewerDeck.add(ViewerSlot(id: "v1", title: "v1", store: variationStore))
        controller.update(
            document: store.runtimeDocument, restartToken: store.restartToken,
            shown: false, slots: store.viewerDeck.slots, docked: false, dockVisible: false,
            showsDeviceFrame: true, showsDynamicIsland: true
        )
        controller.rowView.frame = NSRect(x: 0, y: 0, width: 760, height: 720)
        controller.rowView.layoutSubtreeIfNeeded()
        controller.setTiltMode(true)
        let documentCell = controller.deckView.allCells[0]
        let variation = controller.deckView.allCells[1]
        #expect(variation.frameKind == .none)
        // Centred by a double-click: still the angle the siblings share.
        controller.deckView.setOrientation(DeviceOrientation3D(pitch: 4, yaw: 12))

        variationStore.setDevice(.iPhone18Pro)
        await until { variation.frameKind == .iPhone18Pro }
        #expect(variation.frameKind == .iPhone18Pro)
        #expect(variation.orientation == documentCell.orientation)

        // Losing the frame puts it straight, lets its chassis go and squares its screen.
        variationStore.setDevice(.macBookPro)
        await until { variation.frameKind == .none }
        #expect(variation.frameKind == .none)
        #expect(variation.orientation.isIdentity)
        #expect(!variation.holdsPhoneSurface)
        #expect(variation.viewer.screenCornerRadius == 0)
    }

    @Test func turningTheFramedPhoneTiltsThePrototype() {
        let store = DocumentStore(package: DocumentPackage(document: .blank(for: .iPhone18Pro)))
        let controller = ViewerPanelController(store: store, live: false)
        defer { controller.close() }
        controller.viewerView.usesDevice = false
        controller.update(
            document: store.runtimeDocument, restartToken: store.restartToken,
            shown: false, docked: false, dockVisible: false,
            showsDeviceFrame: true, showsDynamicIsland: true
        )
        // The Viewer holds the angle the frame is turned to, for its Device Motion patches.
        let turned = DeviceOrientation3D(pitch: 10, yaw: 20, roll: 5)
        controller.deckView.setOrientation(turned)
        #expect(controller.viewerView.orbitTilt == turned)
        controller.deckView.setOrientation(.identity)
        #expect(controller.viewerView.orbitTilt == .identity)
    }

    @Test func aPairedPhonesTiltTurnsTheViewersPhoneAndBack() async {
        let store = DocumentStore(package: DocumentPackage(document: .blank(for: .iPhone18Pro)))
        let controller = ViewerPanelController(store: store, live: false)
        defer { controller.close() }
        controller.viewerView.usesDevice = false
        controller.update(
            document: store.runtimeDocument, restartToken: store.restartToken,
            shown: false, docked: false, dockVisible: false,
            showsDeviceFrame: true, showsDynamicIsland: true
        )
        // The phone's angles, as the 3D iPhone's: the inverse of what the patch reports.
        let turned = DeviceServices.orbit(pitch: 10, roll: -20, yaw: 5)
        #expect(turned == DeviceOrientation3D(pitch: 10, yaw: -20, roll: 5))
        let back = DeviceServices.motion(pitch: turned.pitch, yaw: turned.yaw, roll: turned.roll, enabled: true)
        #expect(back.map(\.1) == [.number(10), .number(-20), .number(5), .bool(true)])

        controller.followPhone(turned)
        #expect(controller.viewerView.orbitFollowsPhone)
        await until { controller.viewerView.orbitTilt == turned }
        #expect(controller.viewerView.orbitTilt == turned)

        controller.followPhone(nil)
        #expect(!controller.viewerView.orbitFollowsPhone)
        await until { controller.viewerView.orbitTilt == .identity }
        #expect(controller.viewerView.orbitTilt == .identity)
    }

    @Test func aPairedPhonesTiltTurnsOrbitModeOnAndOffAgain() async {
        let store = DocumentStore(package: DocumentPackage(document: .blank(for: .iPhone18Pro)))
        let controller = ViewerPanelController(store: store, live: false)
        defer { controller.close() }
        controller.viewerView.usesDevice = false
        controller.update(
            document: store.runtimeDocument, restartToken: store.restartToken,
            shown: false, docked: false, dockVisible: false,
            showsDeviceFrame: true, showsDynamicIsland: true
        )
        let turned = DeviceOrientation3D(pitch: -10, yaw: 20)
        #expect(!controller.tiltState.isTiltMode)

        // While it follows, the Viewer offers to recenter the phone's tilt.
        #expect(!controller.tiltState.followsPhone)
        controller.followPhone(turned)
        #expect(controller.tiltState.followsPhone)
        controller.followPhone(nil)
        #expect(!controller.tiltState.followsPhone)

        // The phone turns it on, and off when it stops. The phone here shows exactly the
        // phone's tilt, with no resting angle added: held as it began, it is straight on.
        controller.followPhone(.identity)
        #expect(controller.tiltState.isTiltMode)
        #expect(controller.deckView.isTiltMode)
        await until { controller.deckView.documentOrientation == .identity }
        #expect(controller.deckView.documentOrientation == .identity)
        #expect(controller.viewerView.orbitTilt == .identity)
        controller.followPhone(turned)
        await until { controller.deckView.documentOrientation == turned }
        #expect(controller.deckView.documentOrientation == turned)
        #expect(controller.viewerView.orbitTilt == turned)
        // Past what an orbit drag allows, the top stops tipping.
        #expect(ViewerDeckCell.drawn(DeviceOrientation3D(pitch: 120)).pitch == 82)
        controller.followPhone(turned)
        #expect(controller.tiltState.isTiltMode)
        controller.followPhone(nil)
        #expect(!controller.tiltState.isTiltMode)

        // Already on when the phone started: it stays on after.
        controller.toggleTiltMode()
        controller.followPhone(turned)
        controller.followPhone(nil)
        #expect(controller.tiltState.isTiltMode)
        controller.toggleTiltMode()

        // The person toggling it while the phone turns it: theirs is kept.
        controller.followPhone(turned)
        controller.toggleTiltMode()
        controller.toggleTiltMode()
        controller.followPhone(nil)
        #expect(controller.tiltState.isTiltMode)
        controller.toggleTiltMode()

        // Turned off while the phone goes on moving, it stays off.
        controller.followPhone(turned)
        #expect(controller.tiltState.isTiltMode)
        controller.toggleTiltMode()
        controller.followPhone(DeviceOrientation3D(pitch: 3, yaw: 5))
        controller.followPhone(turned)
        #expect(!controller.tiltState.isTiltMode)
        controller.followPhone(nil)
        #expect(!controller.tiltState.isTiltMode)
    }

    @Test func aPairedPhonesTouchIsPlayedWithItsFingerShown() {
        let store = DocumentStore(package: DocumentPackage(document: .blank(for: .iPhone18Pro)))
        let controller = ViewerPanelController(store: store, live: false)
        defer { controller.close() }
        controller.viewerView.usesDevice = false
        controller.update(
            document: store.runtimeDocument, restartToken: store.restartToken,
            shown: false, docked: false, dockVisible: false,
            showsDeviceFrame: true, showsDynamicIsland: true
        )
        let viewer = controller.viewerView
        let screen = viewer.host.screenSize
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 900), styleMask: [.borderless], backing: .buffered, defer: true)
        window.contentView?.addSubview(controller.deckView)
        defer { controller.deckView.removeFromSuperview() }
        controller.deckView.setActive(true)
        #expect(viewer.isPlaying)

        // A phone of another size: its point is scaled to this screen, so a finger at
        // twice the place there lands where one at the place here does.
        let phone = CGSize(width: screen.width * 2, height: screen.height * 2)
        controller.playPhoneInput(.touchBegan(id: 1000, Point2(x: 100, y: 200)), onScreenOf: phone)
        controller.playPhoneInput(.touchBegan(id: 1001, Point2(x: 50, y: 100)), onScreenOf: screen)
        let fingers = viewer.ghostFingerPositions
        #expect(fingers.count == 2)
        if fingers.count == 2 {
            #expect(abs(fingers[0].x - fingers[1].x) < 0.01 && abs(fingers[0].y - fingers[1].y) < 0.01)
        }

        // Letting go of what another Viewer mirrored leaves the phone's fingers and keys held.
        controller.playPhoneInput(.keyDown("a"), onScreenOf: screen)
        viewer.dropMirrored()
        #expect(viewer.mirroredFingers == [1000, 1001])
        #expect(viewer.phoneHeldKeys == ["a"])
        // Two phones holding a key: it is up only when both let go.
        controller.playPhoneInput(.keyDown("a"), onScreenOf: screen)
        controller.playPhoneInput(.keyUp("a"), onScreenOf: screen)
        #expect(viewer.phoneHeldKeys == ["a"])
        controller.playPhoneInput(.keyUp("a"), onScreenOf: screen)
        #expect(viewer.phoneHeldKeys.isEmpty)
        controller.playPhoneInput(.touchCancelled(id: 1000), onScreenOf: phone)
        controller.playPhoneInput(.touchCancelled(id: 1001), onScreenOf: phone)
        #expect(viewer.mirroredFingers.isEmpty)

        // A point that would scale past any screen is kept finite, not drawn at infinity.
        controller.playPhoneInput(.touchBegan(id: 1002, Point2(x: 1e300, y: 1e300)), onScreenOf: CGSize(width: 1e-300, height: 1e-300))
        #expect(viewer.ghostFingerPositions.allSatisfy { $0.x.isFinite && $0.y.isFinite })
        controller.playPhoneInput(.touchCancelled(id: 1002), onScreenOf: phone)

        // Paused, it starts nothing: a finger that came down meanwhile does not move later.
        controller.deckView.setActive(false)
        #expect(!viewer.isPlaying)
        controller.playPhoneInput(.touchBegan(id: 1003, Point2(x: 10, y: 10)), onScreenOf: screen)
        #expect(viewer.mirroredFingers.isEmpty)
        // What ends still goes through: a finger held when it paused lifts.
        controller.deckView.setActive(true)
        controller.playPhoneInput(.touchBegan(id: 1004, Point2(x: 10, y: 10)), onScreenOf: screen)
        controller.deckView.setActive(false)
        controller.playPhoneInput(.touchEnded(id: 1004, Point2(x: 10, y: 10)), onScreenOf: screen)
        #expect(viewer.mirroredFingers.isEmpty)
    }

    @Test func theTurnedPhoneReachesDeviceMotionUnlessTheSettingIsOff() {
        var graph = Graph()
        let motion = graph.add(PatchNode(kind: "deviceMotion"))
        let runtime = Runtime(document: PaperModel.Document(graph: graph))
        runtime.tick(dt: 1 / 60)
        func output(_ port: String) -> Value? { runtime.outputValue(PortRef(node: motion, port: port)) }
        let services = DeviceServices(runtime: runtime)
        var enabled = true
        services.orbitTiltsPrototype = { enabled }
        services.sync(runtime.capabilities)
        #expect(services.activeCapabilities == [.motion])

        // Straight on, it is there and flat.
        runtime.tick(dt: 1 / 60)
        #expect(output("available") == .bool(true))
        #expect(output("pitch") == .number(0))

        // iOS's axes: the top coming toward you is positive pitch, as the 3D iPhone's is
        // (`PhoneFrameTests`); turning right is roll, twisting counter-clockwise is yaw.
        services.orbit = (pitch: 10, yaw: 20, roll: 5)
        runtime.tick(dt: 1 / 60)
        #expect(output("pitch") == .number(10))
        #expect(output("roll") == .number(20))
        #expect(output("yaw") == .number(5))

        // With the setting off, nothing reports the tilt.
        enabled = false
        services.orbit = (pitch: 10, yaw: 20, roll: 5)
        runtime.tick(dt: 1 / 60)
        #expect(output("available") == .bool(false))
        #expect(output("roll") == .number(0))
        // A paired phone's own tilt is felt whatever the setting says.
        services.orbitFollowsPhone = true
        runtime.tick(dt: 1 / 60)
        #expect(output("available") == .bool(true))
        #expect(output("roll") == .number(20))
        services.stop()
        #expect(services.activeCapabilities.isEmpty)
    }

    @Test func anglesStayWithinATurnAndSpringTheShortWay() {
        // Huge angles wrap instead of becoming infinite Floats and NaN geometry.
        let huge = DeviceOrientation3D(pitch: 0, yaw: 1e300)
        #expect(huge.yaw.isFinite && abs(huge.yaw) <= 180)
        let projection = PhoneFrameProjection(stageSize: CGSize(width: 400, height: 800), orientation: huge)
        #expect(projection.scale.isFinite && projection.scale > 0)
        #expect(DeviceOrientation3D(yaw: 300).yaw == -60)
        #expect(DeviceOrientation3D(yaw: -540).yaw == 180)
        // From 170° to -170° is 20°, not 340°.
        #expect(DeviceOrientation3D.nearest(170, to: -170) == -190)
        #expect(DeviceOrientation3D.nearest(-60, to: 0) == -60)
    }

    @Test func unrelatedUserDefaultsChangeDoesNotWakeMotionServices() {
        var graph = Graph()
        graph.add(PatchNode(kind: "deviceMotion"))
        let runtime = Runtime(document: PaperModel.Document(graph: graph))
        runtime.tick(dt: 1 / 60)
        let services = DeviceServices(runtime: runtime)
        var enabled = true
        services.orbitTiltsPrototype = { enabled }
        var changes = 0
        services.onChange = { changes += 1 }

        services.sync(runtime.capabilities)
        #expect(changes == 1)

        // An unrelated UserDefaults change while effective availability stays true does not re-report.
        NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: nil)
        #expect(changes == 1)

        // Changing the effective toggle does re-report once.
        enabled = false
        NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: nil)
        #expect(changes == 2)

        NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: nil)
        #expect(changes == 2)

        enabled = true
        NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: nil)
        #expect(changes == 3)

        // Turning the 3D phone directly still delivers orbit angle updates while enabled is unchanged.
        services.orbit = (15, 20, 5)
        #expect(changes == 4)
        services.stop()
    }
}
