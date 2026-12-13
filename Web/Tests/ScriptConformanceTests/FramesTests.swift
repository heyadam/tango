import Foundation
import PaperGallery
import PaperModel
@testable import PaperEngine
import PaperScriptQuickJS
import Testing

/// The gallery's examples and the repository's extensions run frame by frame with each
/// engine installed: the frames the web player would be sent (`FrameEncoder`) must be the
/// same bytes.
@Suite(.serialized) struct FramesTests {
    static let ticks = 300
    static let screen = Size2(width: 393, height: 852)

    /// Where fingers go down: a tap every 20 frames, walking a grid over the screen, and a
    /// drag across the middle now and then (the cards, the sky, the scrubber).
    static func input(at tick: Int, into runtime: Runtime) {
        // Typing, into whatever field the taps have opened (the chat's composer is first).
        switch tick {
        case 4: runtime.send(.text("Hello there"))
        case 8: runtime.send(.submit)
        case 64: runtime.send(.text("What is 2 + 2?"))
        case 66: runtime.send(.deleteBackward)
        case 70: runtime.send(.submit)
        default: break
        }
        let phase = tick % 20
        let step = tick / 20
        let columns = [0.4, 0.5, 0.8], rows = [0.93, 0.3, 0.5, 0.7, 0.12]
        let point = Point2(x: screen.width * columns[step % 3], y: screen.height * rows[(step / 3) % rows.count])
        if step % 4 == 3 {
            // A drag.
            let x = screen.width * (0.2 + 0.6 * Double(phase) / 19)
            if phase == 0 { runtime.send(.touchDown(Point2(x: x, y: point.y))) }
            else if phase < 19 { runtime.send(.touchMoved(Point2(x: x, y: point.y))) }
            else { runtime.send(.touchUp(Point2(x: x, y: point.y))) }
        } else if phase == 0 {
            runtime.send(.touchDown(point))
        } else if phase == 2 {
            runtime.send(.touchUp(point))
        }
    }

    /// Every frame of a run, as the web player is sent it, and every request made.
    /// `probe` writes down, each frame, what a frame does not show (a patch's outputs).
    static func frames(_ document: Document, registry: PatchRegistry = .standard, with engine: any ScriptEngine,
                       probe: ((Runtime) -> String)? = nil) -> (frames: [[UInt8]], requests: [String]) {
        Engines.with(engine) {
            let runtime = Runtime(document: document, registry: registry)
            var requests: [String] = []
            runtime.requestHandler = { request in requests.append("\(request.method) \(request.url) \(request.body)") }
            // As in a browser: no model answers (`WebPlayer.noAI`).
            runtime.aiHandler = { [unowned runtime] request in
                if request.phase == .send { runtime.update(ai: request.id, .failed("No model answers here.")) }
            }
            let encoder = FrameEncoder()
            var frames: [[UInt8]] = []
            runtime.tick(dt: 0)
            frames.append(encoder.encode(runtime.resolved, wantsFrame: runtime.needsAnotherFrame))
            for tick in 0..<ticks {
                input(at: tick, into: runtime)
                runtime.tick(dt: 1 / 60)
                frames.append(encoder.encode(runtime.resolved, wantsFrame: runtime.needsAnotherFrame))
                if let probe { requests.append(probe(runtime)) }
            }
            return (frames, requests)
        }
    }

    static func compare(_ name: String, _ document: Document, registry: PatchRegistry = .standard, probe: ((Runtime) -> String)? = nil) {
        let jsc = frames(document, registry: registry, with: Engines.javaScriptCore, probe: probe)
        let again = frames(document, registry: registry, with: Engines.javaScriptCore, probe: probe)
        let quick = frames(document, registry: registry, with: Engines.quickJS, probe: probe)
        // An example whose frames change from run to run on the Mac alone cannot be held
        // to more than that.
        let steady = jsc.frames == again.frames
        let first = jsc.frames.indices.first { $0 >= quick.frames.count || jsc.frames[$0] != quick.frames[$0] }
        print("\(name): \(jsc.frames.count) frames, \(jsc.frames.reduce(0) { $0 + $1.count }) bytes, "
            + "\(steady ? "the same every run" : "differs from run to run on the Mac"), "
            + (first.map { "QuickJS differs from frame \($0)" } ?? "QuickJS the same"))
        if steady {
            #expect(first == nil, "\(name) differs from frame \(first ?? -1)")
            #expect(quick.frames.count == jsc.frames.count)
        }
        #expect(jsc.requests == again.requests, "\(name) is not the same from run to run")
        if jsc.requests == again.requests {
            #expect(quick.requests == jsc.requests, "\(name)\nJavaScriptCore: \(jsc.requests.suffix(3))\nQuickJS: \(quick.requests.suffix(3))")
        }
    }

    static func drawings(_ layer: ResolvedLayer) -> [String] {
        (layer.drawing.map { ["\($0.commands)"] } ?? []) + layer.children.flatMap(drawings)
    }

    @Test(arguments: Gallery.items.map(\.id))
    func galleryExample(_ id: String) throws {
        let item = try #require(Gallery.item(id))
        Self.compare(id, try item.load().document)
    }

    static let extensions = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Extensions")

    @Test func everyExtensionsViewsAndPatches() throws {
        let folders = try FileManager.default.contentsOfDirectory(at: Self.extensions, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == PaperExtension.fileExtension }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        #expect(folders.count >= 3)
        for folder in folders {
            let package = try PaperExtension(contentsOf: folder)
            let registry = PatchRegistry.standard.adding(ExtensionSet([package]))
            // Each drawn view on a screen of its own, at its own size.
            for view in registry.viewLibrary where view.script != nil {
                var layer = view.layer(named: view.name)
                layer.properties[.position] = .point(Point2(x: 40, y: 120))
                let document = Document(screen: Layer(kind: .screen, children: [layer]))
                // A drawing's stamp counts up across runs: its commands are compared.
                Self.compare("\(package.id) view \(view.name)", document, registry: registry) { runtime in
                    Self.drawings(runtime.resolved).joined(separator: "\n")
                }
            }
            // Each patch, with what it starts with: its outputs every frame.
            for patch in registry.library where patch.origin != nil {
                var graph = Graph()
                let node = graph.add(PatchNode(kind: patch.kind))
                let outputs = registry.ports(for: PatchNode(kind: patch.kind)).outputs.map(\.id)
                Self.compare("\(package.id) patch \(patch.name)", Document(graph: graph), registry: registry) { runtime in
                    outputs.map { "\($0)=\(String(describing: runtime.outputValues(PortRef(node: node, port: $0))))" }.joined(separator: " ")
                }
            }
        }
    }
}

/// No engine at all, to show the comparisons above see what scripts do.
struct NoEngine: ScriptEngine {
    func makeContext() -> (any ScriptContext)? { nil }
}

extension FramesTests {
    /// The examples whose scripts change what is drawn: without them the frames differ, so
    /// the same frames from both engines say the scripts did the same.
    @Test(arguments: ["chat", "forecast", "player", "product"])
    func scriptsChangeTheFrames(_ id: String) throws {
        let document = try #require(Gallery.item(id)).load().document
        let jsc = Self.frames(document, with: Engines.javaScriptCore)
        let none = Self.frames(document, with: NoEngine())
        let first = jsc.frames.indices.first { jsc.frames[$0] != none.frames[$0] }
        print("\(id): without scripts the frames differ from frame \(first.map(String.init) ?? "none")")
        #expect(first != nil, "\(id): its scripts change nothing that is drawn")
    }

    @Test func drawnViewsDrawSomething() throws {
        let package = try PaperExtension(contentsOf: Self.extensions.appendingPathComponent("Charts.tangoextension"))
        let registry = PatchRegistry.standard.adding(ExtensionSet([package]))
        for view in registry.viewLibrary {
            let document = Document(screen: Layer(kind: .screen, children: [view.layer(named: view.name)]))
            let run = Self.frames(document, registry: registry, with: Engines.quickJS) { runtime in
                Self.drawings(runtime.resolved).joined()
            }
            #expect(run.requests.allSatisfy { $0.count > 100 }, "\(view.name): \(run.requests.first ?? "")")
        }
    }
}
