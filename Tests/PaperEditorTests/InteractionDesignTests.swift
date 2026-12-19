import AppKit
import Testing
import PaperModel
import PaperEngine
import PaperHost
@testable import PaperEditor

@MainActor
@Suite struct InteractionDesignTests {
    @Test func uniquePreservesTypesAndCollapsesNumericDuplicates() throws {
        let unique = try #require(PatchRegistry.standard.definition("loopUnique")?.evaluateLoop)
        var context = LoopContext(inputs: [[.number(.nan), .number(.nan), .number(-0.0), .number(0), .number(1), .bool(true), .text("1")]],
                                  outputs: [], state: nil, dt: 0, time: 0, valueType: .number)
        unique(&context)
        #expect(context.outputs.first?.first?.numberValue.isNaN == true)
        #expect(Array(context.outputs.dropFirst()) == [[.number(0)], [.number(1)], [.bool(true)], [.text("1")]])
    }

    @Test func loopOperations() throws {
        var graph = Graph()
        func sequence(_ values: [Double]) -> NodeID {
            graph.add(PatchNode(kind: "loopBuilder", inputs: Dictionary(uniqueKeysWithValues:
                values.enumerated().map { ("value\($0.offset)", Value.number($0.element)) }), inputCount: values.count))
        }
        let source = sequence([2, 4, 2, 8]), order = sequence([-1, 4, 1, 1])
        let kinds = ["Reorder", "Insert", "Remove", "Replace", "Reverse", "Unique", "Sum", "Shuffle"]
        let ids = kinds.map { kind in
            let id = graph.add(PatchNode(kind: "loop" + kind, inputs: ["index": .number(1), "item": .number(5)]))
            graph.connect(from: PortRef(node: source, port: "loop"), to: PortRef(node: id, port: "loop"))
            if kind == "Reorder" { graph.connect(from: PortRef(node: order, port: "loop"), to: PortRef(node: id, port: "indices")) }
            return id
        }
        let runtime = Runtime(document: PaperModel.Document(graph: graph))
        func values(_ i: Int) -> [Double] {
            runtime.outputValues(PortRef(node: ids[i], port: i == 6 ? "sum" : "loop")).map(\.numberValue)
        }
        #expect(runtime.settle(within: 1))
        #expect(values(0) == [8, 2, 4, 4])
        #expect(values(1) == [2, 5, 4, 2, 8])
        #expect(values(2) == [2, 2, 8])
        #expect(values(3) == [2, 5, 2, 8])
        #expect(values(4) == [8, 2, 4, 2])
        #expect(values(5) == [2, 4, 8])
        #expect(values(6) == [16])
        let shuffled = values(7)
        #expect(shuffled == [8, 2, 4, 2])
        runtime.restart()
        runtime.tick(dt: 0)
        #expect(values(7) == shuffled)
        let empty = graph.add(PatchNode(kind: "loop", inputs: ["count": .number(0)]))
        for id in ids { graph.connect(from: PortRef(node: empty, port: "index"), to: PortRef(node: id, port: "loop")) }
        runtime.update(document: PaperModel.Document(graph: graph))
        runtime.tick(dt: 0)
        #expect(values(0).isEmpty)
        #expect(values(6) == [0])
    }

    @Test func momentumLaunchCoastsSnapsAndRests() {
        var graph = Graph()
        let button = graph.add(PatchNode(kind: PatchKind.button))
        let id = graph.add(PatchNode(kind: "momentum", inputs: ["velocity": .number(700), "snap": .array([.number(0), .number(150)])]))
        graph.connect(from: PortRef(node: button, port: "pressed"), to: PortRef(node: id, port: "launch"))
        let runtime = Runtime(document: PaperModel.Document(graph: graph))
        func read(_ key: String) -> Value? { runtime.outputValue(PortRef(node: id, port: key)) }
        runtime.press(control: button)
        runtime.tick(dt: 1 / 60)
        #expect((read("position")?.numberValue ?? 0) > 0)
        #expect(read("moving") == .bool(true))
        var settled = 0
        for _ in 0..<180 where runtime.needsAnotherFrame {
            runtime.tick(dt: 1 / 60)
            if read("settled") == .pulse(true) { settled += 1 }
        }
        #expect(settled == 1)
        #expect(read("position") == .number(150))
        #expect(!runtime.needsAnotherFrame)
        graph.update(id) { $0.inputs = ["value": .number(40), "tracking": .bool(true), "max": .number(20)] }
        runtime.update(document: PaperModel.Document(graph: graph))
        runtime.tick(dt: 1 / 60)
        let stretched = read("position")?.numberValue ?? 0
        #expect(stretched > 20 && stretched < 40)
        graph.update(id) { $0.inputs["tracking"] = .bool(false) }
        runtime.update(document: PaperModel.Document(graph: graph))
        #expect(runtime.settle(within: 2))
        #expect(read("position") == .number(20))
    }

    @Test func trackingExpiresAndStopWins() {
        let store = DocumentStore()
        let id = store.addPatch("momentum")
        let stop = store.addPatch(PatchKind.button)
        #expect(store.connect(from: PortRef(node: stop, port: "pressed"), to: PortRef(node: id, port: "stop")))
        store.setLiteral(.bool(true), node: id, port: "tracking")
        store.setLiteral(.number(100), node: id, port: "min")
        store.setLiteral(.number(-100), node: id, port: "max")
        store.setLiteral(.number(0), node: id, port: "rubber")
        let runtime = Runtime(document: store.document)
        func frame(_ port: String, _ value: Value) {
            store.setLiteral(value, node: id, port: port)
            runtime.update(document: store.document)
            runtime.tick(dt: 1 / 60)
        }
        func read(_ key: String) -> Value? { runtime.outputValue(PortRef(node: id, port: key)) }
        runtime.tick(dt: 1 / 60)
        frame("value", .number(10))
        #expect(read("velocity") == .number(600))
        #expect(runtime.settle(within: 0.2))
        frame("tracking", .bool(false))
        #expect(read("position") == .number(10))
        #expect(read("velocity") == .number(0))
        frame("tracking", .bool(true))
        frame("value", .number(20))
        frame("tracking", .bool(false))
        #expect((read("position")?.numberValue ?? 0) > 20)
        frame("tracking", .bool(true))
        frame("velocity", .number(-150))
        frame("value", .number(30))
        #expect(read("velocity") == .number(300))
        frame("tracking", .bool(false))
        #expect((read("position")?.numberValue ?? 30) < 30)
        #expect((read("velocity")?.numberValue ?? 0) < 0)
        frame("tracking", .bool(true))
        frame("value", .number(200))
        #expect(read("position") == .number(100))
        runtime.press(control: stop)
        runtime.tick(dt: 1 / 60)
        #expect(read("moving") == .bool(false))
        #expect(read("velocity") == .number(0))
    }

    @Test func ambiguousNamesRequireAnID() {
        let store = DocumentStore()
        let a = store.addLayer(.view, frame: CGRect(x: 10, y: 20, width: 10, height: 10), name: "Same")
        let b = store.addLayer(.view, frame: CGRect(x: 30, y: 40, width: 10, height: 10), name: "Same")
        let id = store.attachPatch("convertPosition", to: a)
        store.setLiteral(.text("Same"), node: id, port: "to")
        let runtime = Runtime(document: store.document)
        #expect(runtime.settle(within: 1))
        #expect(runtime.outputValue(PortRef(node: id, port: "valid")) == .bool(false))
        store.setLiteral(.text(b.uuidString), node: id, port: "to")
        store.setLiteral(.bool(true), node: id, port: "reverse")
        runtime.update(document: store.document)
        #expect(runtime.settle(within: 1))
        #expect(runtime.outputValue(PortRef(node: id, port: "position")) == .point(Point2(x: 20, y: 20)))
        store.setLiteral(.text(""), node: id, port: "to")
        runtime.update(document: store.document)
        #expect(runtime.settle(within: 1))
        #expect(runtime.outputValue(PortRef(node: id, port: "position")) == .point(Point2(x: -10, y: -20)))
        store.setProperty(.scale, of: a, to: .number(0))
        runtime.update(document: store.document)
        #expect(runtime.settle(within: 1))
        #expect(runtime.outputValue(PortRef(node: id, port: "valid")) == .bool(false))
    }

    @Test func conversionUsesParentTransformsAndDestinationAnchor() {
        let store = DocumentStore()
        let group = store.addLayer(.view, frame: CGRect(x: 100, y: 200, width: 100, height: 100))
        store.setProperty(.rotation, of: group, to: .number(90))
        let child = store.addLayer(.view, frame: CGRect(x: 10, y: 20, width: 20, height: 20), into: group)
        let target = store.addLayer(.view, frame: CGRect(x: 50, y: 50, width: 100, height: 100), name: "Target")
        let id = store.attachPatch("convertPosition", to: child)
        store.setLiteral(.text("Target"), node: id, port: "to")
        store.setLiteral(.point(Point2(x: 0.5, y: 0.5)), node: id, port: "toAnchor")
        let runtime = Runtime(document: store.document)
        #expect(runtime.settle(within: 1))
        let p = runtime.outputValue(PortRef(node: id, port: "position"))?.pointValue ?? .zero
        #expect(abs(p.x - 80) < 0.01 && abs(p.y - 110) < 0.01)
        store.setProperty(.scale, of: target, to: .number(0))
        runtime.update(document: store.document)
        #expect(runtime.settle(within: 1))
        #expect(runtime.outputValue(PortRef(node: id, port: "valid")) == .bool(false))
    }

    @Test func cloneFollowsAnEmptyLoopAndRecovers() throws {
        let store = DocumentStore()
        let source = store.addLayer(.view, frame: CGRect(x: 0, y: 0, width: 20, height: 20))
        let image = store.addLayer(.image, frame: CGRect(x: 50, y: 0, width: 20, height: 20))
        let loop = store.addPatch("loop")
        let clone = store.attachPatch("cloneView", to: source)
        let ref = PortRef(node: clone, port: "image")
        #expect(store.connect(from: PortRef(node: loop, port: "index"), to: ViewInput(.x), of: source))
        #expect(store.connect(from: ref, toProperty: .image, of: image))
        let runtime = Runtime(document: store.document)
        for count in [3, 0, 2] {
            store.setLiteral(.number(Double(count)), node: loop, port: "count")
            runtime.update(document: store.document)
            #expect(runtime.settle(within: 1))
            #expect(runtime.outputValues(ref).count == count)
            #expect(runtime.resolved.children.count { $0.id == image } == count)
        }
    }

    @Test func cloneCapturesTheCurrentBackdropBeforeDisplayingTheMirror() throws {
        let store = DocumentStore()
        let frame = CGRect(x: 20, y: 20, width: 100, height: 100)
        let backdrop = store.addLayer(.view, frame: frame)
        let source = store.addLayer(.view, frame: frame)
        store.setProperty(.fill, of: source, to: .color(.clear))
        store.setProperty(.backgroundBlur, of: source, to: .number(4))
        let clone = store.attachPatch("cloneView", to: source)
        let image = store.addLayer(.image, frame: frame.offsetBy(dx: 130, dy: 0))
        #expect(store.connect(from: PortRef(node: clone, port: "image"), toProperty: .image, of: image))
        let host = PrototypeHost(package: store.package)
        host.layout(in: CGRect(x: 0, y: 0, width: 402, height: 874), fills: false, backingScale: 1)
        for color in [ColorValue.black, .white] {
            store.setProperty(.fill, of: backdrop, to: .color(color))
            host.update(document: store.document, assets: [:])
            host.step(dt: 1 / 60)
            let contents = try #require(host.renderer.layer(for: image)?.contents)
            let bitmap = NSBitmapImageRep(cgImage: contents as! CGImage)
            let pixel = try #require(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2))
            #expect(pixel.alphaComponent > 0.95)
            #expect(abs(pixel.redComponent - (color == .black ? 0 : 1)) < 0.05)
        }
    }

    @Test func liveMirrorAndImageMetadata() throws {
        let store = DocumentStore()
        let image = store.addLayer(.image, frame: CGRect(x: 100, y: 100, width: 50, height: 50))
        let source = store.addLayer(.view, frame: CGRect(x: 0, y: 0, width: 100, height: 80))
        store.setProperty(.fill, of: source, to: .color(.black))
        let clone = store.attachPatch("cloneView", to: source)
        let info = store.addPatch("imageInfo")
        store.setLiteral(.text("test@2x.png"), node: info, port: "image")
        #expect(store.connect(from: PortRef(node: clone, port: "image"), toProperty: .image, of: image))
        let host = PrototypeHost(package: store.package)
        host.layout(in: CGRect(x: 0, y: 0, width: 402, height: 874), fills: false, backingScale: 1)
        host.step(dt: 1 / 60)
        func picture() throws -> CGImage {
            let contents = try #require(host.renderer.layer(for: image)?.contents)
            return contents as! CGImage
        }
        let first = try picture()
        let late = "fetched:late@3x.png"
        store.setLiteral(.text(late), node: info, port: "image")
        host.update(document: store.document, assets: [:])
        host.step(dt: 1 / 60)
        #expect(read("ready") == .bool(false))
        host.pictures.keep(first, named: late)
        host.step(dt: 1 / 60)
        #expect(read("ready") == .bool(true))
        #expect(read("scale") == .number(3))
        #expect(try picture() === first)
        store.setLiteral(.text("test@2x.png"), node: info, port: "image")
        #expect(NSBitmapImageRep(cgImage: first).colorAt(x: 1, y: 1)?.redComponent == 0)
        store.setProperty(.fill, of: source, to: .color(.white))
        let png = try #require(NSBitmapImageRep(cgImage: first).representation(using: .png, properties: [:]))
        let request = UUID()
        store.setLiteral(.text(NetworkRequest.pictureName(for: request)), node: info, port: "image")
        host.update(document: store.document, assets: [:])
        host.step(dt: 1 / 60)
        #expect(read("ready") == .bool(false))
        var woke = false
        host.onWake = { woke = true }
        host.answer(request, with: NetworkResponse(body: png, headers: ["content-type": "image/png"]))
        #expect(woke)
        if woke { host.step(dt: 1 / 60) }
        #expect(read("ready") == .bool(true))
        store.setLiteral(.text("test@2x.png"), node: info, port: "image")
        host.update(document: store.document, assets: ["test@2x.png": png])
        host.step(dt: 1 / 60)
        let second = try picture()
        #expect(NSBitmapImageRep(cgImage: second).colorAt(x: 1, y: 1)?.redComponent == 1)
        func read(_ port: String) -> Value? { host.runtime.outputValue(PortRef(node: info, port: port)) }
        #expect(read("ready") == .bool(true))
        #expect(read("width") == .number(Double(first.width) / 2))
        #expect(read("aspect") == .number(Double(first.width) / Double(first.height)))
        #expect(read("color") == .color(.black))
    }
}
