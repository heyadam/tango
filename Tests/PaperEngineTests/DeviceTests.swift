import Foundation
import Testing
import PaperModel
@testable import PaperEngine
@testable import PaperGallery
import PaperFixtures

@Suite struct DeviceTests {
    func press(_ runtime: Runtime, _ point: Point2) {
        runtime.send(.touchDown(point))
        runtime.tick(dt: 1 / 60)
        runtime.send(.touchUp(point))
        runtime.tick(dt: 1 / 60)
    }

    @Test func theShutterAsksForAPhotoAndGivesFeedback() {
        let example = Fixtures.camera()
        let runtime = Runtime(document: example.document)
        runtime.advance(seconds: 0.1)
        func layer(_ id: LayerID) -> ResolvedLayer { runtime.resolved.find(id)! }

        // The prototype says what it needs; with no camera yet, it says so on screen.
        #expect(runtime.capabilities == [.camera])
        #expect(layer(example.notice).opacity == 1)
        #expect(runtime.takeEffects().isEmpty)

        // A player with a camera reports it.
        runtime.setDevice("camera.available", .bool(true))
        runtime.advance(seconds: 0.1)
        #expect(layer(example.notice).opacity == 0)

        press(runtime, Point2(x: 195, y: 732))
        let effects = runtime.takeEffects()
        #expect(effects.contains(.capturePhoto))
        #expect(effects.contains(.sound(name: "Shutter", volume: 1)))
        #expect(effects.contains(.haptic(style: "Tap")))
        #expect(effects.count == 3)
        // The flash is at full strength and fades out on its own.
        #expect(layer(example.flash).opacity > 0.8)
        runtime.advance(seconds: 0.2)
        #expect(layer(example.flash).opacity > 0 && layer(example.flash).opacity < 0.5)
        runtime.advance(seconds: 1)
        #expect(layer(example.flash).opacity == 0)
        #expect(runtime.takeEffects().isEmpty)
        #expect(!runtime.needsAnotherFrame)

        // The photo arrives from the player and becomes the thumbnail.
        runtime.setDevice("camera.photo", .text("capture:1"))
        runtime.deviceEvent("camera.captured")
        #expect(runtime.needsAnotherFrame)
        runtime.tick(dt: 1 / 60)
        #expect(layer(example.thumbnail).value(.image) == .text("capture:1"))
        #expect(runtime.outputValue(PortRef(node: example.camera, port: "captured")) == .pulse(true))
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(PortRef(node: example.camera, port: "captured")) == .pulse(false))
        runtime.advance(seconds: 0.1)
        #expect(!runtime.needsAnotherFrame)
    }

    @Test func multiPhotoPickerPublishesAnOrderedArrayAndPopulatesAnotherPicker() throws {
        var b = SampleDocuments.Builder(screen: Layer(kind: .screen))
        let pick = b.add(PatchKind.button, at: .zero)
        let show = b.add(PatchKind.button, at: .zero)
        let source = b.add("photoLibrary", at: .zero, inputs: ["multiple": .bool(true)])
        let sheet = b.add("photoLibrary", at: .zero, inputs: ["presentation": .text("iOS Sheet")])
        b.connect(pick, "pressed", to: source, "choose")
        b.connect(show, "pressed", to: sheet, "choose")
        b.connect(source, "photos", to: sheet, "previewImages")
        let runtime = Runtime(document: b.document)
        var native: [UUID] = [], previews: [UUID] = []
        runtime.pickPhoto = { native.append($0) }
        runtime.previewPhotoSheet = { id, _ in previews.append(id) }
        func press(_ id: NodeID) {
            runtime.press(control: id)
            runtime.tick(dt: 1 / 60)
        }
        runtime.tick(dt: 0)
        press(pick)
        let first = try #require(native.last)
        #expect(runtime.optionsForPhotoRequest(first).multiple)
        let names = ["library:b", "library:a", "library:c"]
        runtime.finishPickingPhotos(first, names: names)
        runtime.tick(dt: 1 / 60)
        func value(_ port: String) -> Value? { runtime.outputValue(PortRef(node: source, port: port)) }
        #expect(value("photo") == .text(names[0]))
        #expect(value("photos") == .array(names.map(Value.text)))
        #expect(value("selected") == .pulse(true))
        press(show)
        let second = try #require(previews.last)
        #expect(runtime.optionsForPhotoRequest(second).previewImages == names)
        #expect(!runtime.optionsForPhotoRequest(second).multiple)
        press(pick)
        runtime.finishPickingPhotos(try #require(native.last), names: [])
        runtime.tick(dt: 1 / 60)
        #expect(value("photos") == .array(names.map(Value.text)) && value("selected") == .pulse(false))
    }

    @Test func photoLibraryUsesOnlyTheChosenPhotoInTheRequestingPatch() throws {
        let image = Layer(name: "Chosen photo", kind: .image)
        var b = SampleDocuments.Builder(screen: Layer(kind: .screen, children: [image]))
        let button = b.add(PatchKind.button, at: .zero)
        let picker = b.add("photoLibrary", at: .zero)
        let other = b.add("photoLibrary", at: .zero)
        b.connect(button, "pressed", to: picker, "choose")
        b.connect(picker, "photo", to: b.property(.image, of: image.id, at: .zero), "value")
        let runtime = Runtime(document: b.document)
        var requests: [UUID] = []
        runtime.pickPhoto = { requests.append($0) }
        func press() {
            runtime.press(control: button)
            runtime.tick(dt: 1 / 60)
        }

        runtime.tick(dt: 0)
        #expect(requests.isEmpty)
        press()
        let first = try #require(requests.first)
        press()
        #expect(requests == [first])
        runtime.finishPickingPhoto(first, name: "library:test")
        runtime.tick(dt: 1 / 60)
        #expect(runtime.resolved.find(image.id)?.value(.image) == .text("library:test"))
        #expect(runtime.outputValue(PortRef(node: picker, port: "selected")) == .pulse(true))
        #expect(runtime.outputValue(PortRef(node: other, port: "photo")) == .text(""))
        press()
        let second = try #require(requests.last)
        #expect(second != first)
        runtime.finishPickingPhoto(second, name: nil)
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(PortRef(node: picker, port: "selected")) == .pulse(false))
        #expect(runtime.resolved.find(image.id)?.value(.image) == .text("library:test"))
        press()
        let abandoned = try #require(requests.last)
        runtime.restart()
        runtime.finishPickingPhoto(abandoned, name: "library:late")
        runtime.tick(dt: 1 / 60)
        #expect(runtime.outputValue(PortRef(node: picker, port: "photo")) == .text(""))
    }

    @Test func deviceValuesFlowIntoTheGraph() {
        let bar = Layer(name: "Meter", kind: .view)
        var b = SampleDocuments.Builder(screen: Layer(kind: .screen, children: [bar]))
        let microphone = b.add("microphone", at: .zero)
        let clock = b.add("dateTime", at: .zero)
        let info = b.add("deviceInfo", at: .zero)
        b.connect(microphone, "level", to: b.property(.opacity, of: bar.id, at: .zero), "value")
        let runtime = Runtime(document: b.document)
        runtime.tick(dt: 1 / 60)
        #expect(runtime.capabilities == [.microphone, .clock, .appearance])
        #expect(runtime.resolved.find(bar.id)!.opacity == 0)
        #expect(!runtime.needsAnotherFrame)

        runtime.setDevice("microphone.level", .number(0.6))
        runtime.setDevice("clock.time", .text("9:41"))
        runtime.setDevice("device.dark", .bool(true))
        #expect(runtime.needsAnotherFrame)
        runtime.tick(dt: 1 / 60)
        #expect(runtime.resolved.find(bar.id)!.opacity == 0.6)
        #expect(runtime.outputValue(PortRef(node: clock, port: "time")) == .text("9:41"))
        #expect(runtime.outputValue(PortRef(node: info, port: "dark")) == .bool(true))
        // The same value again changes nothing.
        runtime.tick(dt: 1 / 60)
        runtime.setDevice("microphone.level", .number(0.6))
        #expect(!runtime.needsAnotherFrame)
    }

    @Test func audioEnvelopeBridgesPausesAndRestsAtBothEnds() {
        var b = SampleDocuments.Builder(screen: Layer(kind: .screen))
        let mic = b.add("microphone", at: .zero)
        let envelope = b.add("audioEnvelope", at: .zero, inputs: [
            "attack": .number(0.05), "release": .number(0.1), "hold": .number(0.2),
        ])
        b.connect(mic, "level", to: envelope, "level")
        let runtime = Runtime(document: b.document)
        func output(_ port: String) -> Value { runtime.outputValue(PortRef(node: envelope, port: port))! }
        func level(_ number: Double) { runtime.setDevice("microphone.level", .number(number)) }
        runtime.tick(dt: 0)
        #expect(!output("ended").pulseValue)
        level(1)
        runtime.tick(dt: 0.05)
        #expect(abs(output("value").numberValue - (1 - exp(-1.0))) < 1e-6)
        #expect(output("started").pulseValue)
        #expect(runtime.settle(within: 1))
        #expect(output("value") == .number(1) && !output("started").pulseValue)
        level(0)
        runtime.advance(seconds: 0.25)
        #expect(output("value").numberValue < 0.15 && output("active").boolValue)
        level(1)
        runtime.tick(dt: 0.05)
        #expect(!output("started").pulseValue)
        level(0)
        var ends = 0
        for _ in 0..<60 {
            runtime.tick(dt: 1 / 60)
            if output("ended").pulseValue { ends += 1 }
        }
        #expect(ends == 1 && !output("active").boolValue)
        #expect(output("value") == .number(0) && !runtime.needsAnotherFrame)
    }

    @Test func deviceMotionReportsTheTiltItIsGiven() {
        var graph = Graph()
        let motion = graph.add(PatchNode(kind: "deviceMotion"))
        let runtime = Runtime(document: Document(graph: graph))
        runtime.tick(dt: 1 / 60)
        func output(_ port: String) -> Value? { runtime.outputValue(PortRef(node: motion, port: port)) }
        // It asks for the motion service, and until something reports, it is unavailable and flat.
        #expect(runtime.capabilities == [.motion])
        #expect(output("available") == .bool(false))
        #expect(output("roll") == .number(0))

        runtime.setDevice("motion.pitch", .number(-12))
        runtime.setDevice("motion.roll", .number(30))
        runtime.setDevice("motion.yaw", .number(5))
        runtime.setDevice("motion.available", .bool(true))
        #expect(runtime.needsAnotherFrame)
        runtime.tick(dt: 1 / 60)
        #expect(output("pitch") == .number(-12))
        #expect(output("roll") == .number(30))
        #expect(output("yaw") == .number(5))
        #expect(output("available") == .bool(true))
    }

    @Test func anImpulseJumpsAndEasesBack() {
        var graph = Graph()
        let key = graph.add(PatchNode(kind: "keyboard", inputs: ["key": .text("a")]))
        let impulse = graph.add(PatchNode(kind: "impulse", inputs: ["duration": .number(0.5)]))
        graph.connect(from: PortRef(node: key, port: "pressed"), to: PortRef(node: impulse, port: "trigger"))
        let runtime = Runtime(document: Document(graph: graph))
        runtime.tick(dt: 1 / 60)
        func value() -> Double { runtime.outputValue(PortRef(node: impulse, port: "value"))!.numberValue }
        #expect(value() == 0)
        runtime.send(.keyDown("a"))
        runtime.tick(dt: 1 / 60)
        #expect(value() == 1)
        runtime.advance(seconds: 0.25)
        #expect(value() > 0.1 && value() < 0.4)
        runtime.advance(seconds: 0.4)
        #expect(value() == 0)
        #expect(!runtime.needsAnotherFrame)
    }
}
