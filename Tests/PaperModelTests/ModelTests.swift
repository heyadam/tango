import Foundation
import Testing
@testable import PaperModel

@Suite struct ValueTests {
    @Test func coercionFollowsTheConnectTable() {
        for from in PortType.allCases {
            for to in PortType.allCases {
                let value = Value.defaultValue(for: from)
                #expect((value.coerced(to: to) != nil) == Value.canConnect(from: from, to: to))
            }
        }
    }

    @Test func booleanCannotFeedAPulse() {
        #expect(!Value.canConnect(from: .bool, to: .pulse))
        #expect(Value.canConnect(from: .pulse, to: .bool))
    }

    @Test func lerpIsUnclamped() {
        #expect(Value.lerp(.number(0), .number(10), 1.2) == .number(12))
        #expect(Value.lerp(.point(Point2(x: 0, y: 0)), .point(Point2(x: 10, y: 20)), 0.5) == .point(Point2(x: 5, y: 10)))
        #expect(Value.lerp(.text("a"), .text("b"), 0.4) == .text("a"))
    }

    @Test func hexColorsRoundTrip() {
        #expect(ColorValue(hex: "#3D7BF7")?.hex == "#3D7BF7")
        #expect(ColorValue(hex: "#00000080")?.alpha == 128.0 / 255.0)
        #expect(ColorValue(hex: "nope") == nil)
        // Integer parsing takes a sign; a color does not.
        #expect(ColorValue(hex: "#+FFFFF") == nil)
        #expect(ColorValue(hex: "-0000000") == nil)
        #expect(ColorValue(hex: "#ff0000")?.hex == "#FF0000")
    }

    /// Text from a script, a response or a model often ends with a line break.
    @Test func textWithALineBreakIsStillReadAsANumberBooleanOrColor() {
        #expect(Value.text("42\n").converted(to: .number) == .number(42))
        #expect(Value.text(" 1.5\r\n").converted(to: .number) == .number(1.5))
        #expect(Value.text("true\n").converted(to: .bool) == .bool(true))
        #expect(Value.text("#FF0000\n").converted(to: .color) == .color(ColorValue(red: 1, green: 0, blue: 0)))
    }

    @Test func aSmallNegativeNumberShowsAsZeroWithoutASign() {
        #expect(Value.format(-0.001) == "0")
        #expect(Value.format(-0.004) == "0")
        #expect(Value.format(-0.006) == "-0.01")
        #expect(Value.format(-0.5) == "-0.5")
    }

    @Test func numberFormatting() {
        #expect(Value.format(3) == "3")
        #expect(Value.format(0.5) == "0.5")
        #expect(Value.format(1.239) == "1.24")
    }
}

@Suite struct GraphTests {
    @Test func anInputAcceptsOneCable() {
        var graph = Graph()
        let a = graph.add(PatchNode(kind: "value"))
        let b = graph.add(PatchNode(kind: "value"))
        let c = graph.add(PatchNode(kind: "add"))
        let input = PortRef(node: c, port: "a")
        graph.connect(from: PortRef(node: a, port: "value"), to: input)
        graph.connect(from: PortRef(node: b, port: "value"), to: input)
        #expect(graph.connections.count == 1)
        #expect(graph.connection(into: input)?.from.node == b)
    }

    @Test func aGraphMadeFromCablesKeepsTheLastIntoEachInputInOrder() {
        let a = PortRef(node: UUID(), port: "value")
        let b = PortRef(node: UUID(), port: "value")
        let x = PortRef(node: UUID(), port: "a")
        let y = PortRef(node: UUID(), port: "b")
        let given = [
            Connection(from: a, to: x), Connection(from: a, to: y), Connection(from: b, to: x),
            Connection(from: b, to: y), Connection(from: a, to: x),
        ]
        // As one `connect` after another would leave it.
        var connected = Graph()
        for cable in given { connected.connect(from: cable.from, to: cable.to) }
        let made = Graph(connections: given)
        #expect(made.connections == connected.connections)
        #expect(made.connections == [Connection(from: b, to: y), Connection(from: a, to: x)])
        // Thousands of cables are read in one pass.
        let many = (0..<20_000).map { _ in Connection(from: a, to: PortRef(node: UUID(), port: "a")) }
        #expect(Graph(connections: many).connections == many)
    }

    @Test func removingAPatchRemovesItsCables() {
        var graph = Graph()
        let a = graph.add(PatchNode(kind: "value"))
        let b = graph.add(PatchNode(kind: "add"))
        graph.connect(from: PortRef(node: a, port: "value"), to: PortRef(node: b, port: "a"))
        graph.remove(a)
        #expect(graph.connections.isEmpty)
        #expect(graph.nodes.count == 1)
    }
}

@Suite struct DocumentTests {
    func sample() -> (Document, LayerID, LayerID) {
        let inner = Layer(name: "Inner", kind: .view, properties: [.cornerRadius: .number(8)])
        let group = Layer(name: "Group", kind: .view, children: [inner])
        var document = Document(screen: Layer(kind: .screen, children: [group]))
        let touch = document.graph.add(.interaction(on: inner.id))
        let flip = document.graph.add(PatchNode(kind: "switch", position: Point2(x: 200, y: 0)))
        let view = document.graph.viewNode(layer: inner.id)!.id
        document.graph.connect(from: PortRef(node: touch, port: "tap"), to: PortRef(node: flip, port: "flip"))
        document.graph.connect(from: PortRef(node: flip, port: "on"), to: PortRef(node: view, port: "opacity"))
        return (document, group.id, inner.id)
    }

    @Test func jsonRoundTripPreservesEverything() throws {
        let (document, _, _) = sample()
        let decoded = try Document.decode(from: document.encoded())
        #expect(decoded == document)
    }

    @Test func newerVersionsAreRejected() throws {
        var (document, _, _) = sample()
        document.version = Document.currentVersion + 1
        let data = try document.encoded()
        #expect(throws: Document.LoadError.unsupportedVersion(Document.currentVersion + 1)) {
            try Document.decode(from: data)
        }
    }

    @Test func loadErrorsSayWhatHappenedInWords() {
        let newer: Error = Document.LoadError.unsupportedVersion(99)
        #expect(newer.localizedDescription.contains("newer version of tango"))
        let damaged: Error = DocumentPackage.PackageError.missingDocument
        #expect(!damaged.localizedDescription.contains("PaperModel"))
    }

    @Test func removingALayerRemovesPatchesBoundToItsDescendants() {
        var (document, group, _) = sample()
        document.removeLayer(group)
        #expect(document.screen.children.isEmpty)
        #expect(document.graph.patches.map(\.kind) == ["switch"])
        // Their view patches went with them; the screen keeps its own.
        #expect(document.graph.nodes.filter { $0.kind == PatchKind.view }.map(\.layerID) == [document.screen.id])
        #expect(document.graph.connections.isEmpty)
    }

    @Test func layerTreeEdits() {
        var (document, group, inner) = sample()
        #expect(document.screen.path(to: inner).map(\.name) == ["Screen", "Group", "Inner"])
        #expect(document.screen.parent(of: inner)?.id == group)

        let moved = document.screen.remove(inner)!
        let inserted = document.screen.insert(moved, into: document.screen.id, at: 0)
        #expect(inserted)
        #expect(document.screen.children.map(\.name) == ["Inner", "Group"])

        document.screen.update(inner) { $0.set(.opacity, .bool(false)) }
        #expect(document.layer(inner)?.value(.opacity) == .number(0))
        // Stored values are sparse: defaults are not written.
        #expect(document.layer(inner)?.properties.keys.sorted { $0.rawValue < $1.rawValue } == [.cornerRadius, .opacity])
    }
}

@Suite struct DocumentPackageExtensionTests {
    @Test func oversizedExtensionInPackageIsRejectedWithoutReadingItWhole() throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("doc-pkg-test-\(UUID().uuidString).tango")
        defer { try? FileManager.default.removeItem(at: temp) }

        let base = DocumentPackage(document: Document())
        try base.write(to: temp)

        let extDir = temp
            .appendingPathComponent(DocumentPackage.extensionsDirectoryName, isDirectory: true)
            .appendingPathComponent("com.example.huge", isDirectory: true)
        try FileManager.default.createDirectory(at: extDir, withIntermediateDirectories: true)
        let manifest = """
        {
          "format": 1, "id": "com.example.huge", "name": "Huge", "version": "1.0.0",
          "patches": [{ "id": "p", "name": "P", "script": "p.js" }]
        }
        """
        try Data(manifest.utf8).write(to: extDir.appendingPathComponent(ExtensionManifest.fileName))
        try Data("function evaluate() {}".utf8).write(to: extDir.appendingPathComponent("p.js"))

        // Create a sparse file larger than PaperExtension.largestSize (consumes ~0 disk blocks).
        let hugeURL = extDir.appendingPathComponent("huge.bin")
        FileManager.default.createFile(atPath: hugeURL.path, contents: nil)
        let handle = try FileHandle(forWritingTo: hugeURL)
        try handle.truncate(atOffset: UInt64(PaperExtension.largestSize + 1_000_000))
        try handle.close()

        let read = try DocumentPackage(contentsOf: temp)
        #expect(read.extensions["com.example.huge"] == nil)
        #expect(read.carried.isEmpty)
    }

    @Test func paperExtensionRejectsOversizedSparseFileAndReplacesAtomically() throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("ext-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temp) }
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)

        let extDir = temp.appendingPathComponent("com.example.demo.tangoextension", isDirectory: true)
        let manifest = """
        {
          "format": 1, "id": "com.example.demo", "name": "Demo", "version": "1.0.0",
          "patches": [{ "id": "p", "name": "P", "script": "p.js" }]
        }
        """
        let v1 = try PaperExtension(files: [
            ExtensionManifest.fileName: Data(manifest.utf8),
            "p.js": Data("function evaluate() { return 1; }".utf8),
        ])
        try v1.write(to: extDir)
        #expect(try PaperExtension(contentsOf: extDir).text("p.js") == "function evaluate() { return 1; }")

        // Atomic overwrite via replaceItemAt.
        let v2 = try PaperExtension(files: [
            ExtensionManifest.fileName: Data(manifest.utf8),
            "p.js": Data("function evaluate() { return 2; }".utf8),
        ])
        try v2.write(to: extDir)
        #expect(try PaperExtension(contentsOf: extDir).text("p.js") == "function evaluate() { return 2; }")

        // Adding a sparse file past largestSize must be rejected.
        let hugeURL = extDir.appendingPathComponent("huge.bin")
        FileManager.default.createFile(atPath: hugeURL.path, contents: nil)
        let handle = try FileHandle(forWritingTo: hugeURL)
        try handle.truncate(atOffset: UInt64(PaperExtension.largestSize + 1_000_000))
        try handle.close()
        #expect(throws: ExtensionProblem.self) { try PaperExtension(contentsOf: extDir) }
    }
}

@Suite struct PatchPlacementTests {
    /// A patch off the grid (Option-dragged, or from an old file) once kept a new view's
    /// patch moving onto the same line below it forever: the line nearest the patch's
    /// bottom can be above it.
    @Test(arguments: [100.0, 101, 105, 7, 1e17, -1e17])
    func placingANewViewBelowAPatchOffTheGridFinishes(y: Double) {
        let first = Layer(name: "First", kind: .view)
        var document = Document(screen: Layer(kind: .screen, children: [first]))
        let firstPatch = document.graph.viewNode(layer: first.id)!.id
        document.graph.update(firstPatch) { $0.position = Point2(x: 300, y: y) }
        document.graph.add(PatchNode(kind: "switch", position: Point2(x: 301, y: y + 150.5)))
        for index in 0..<3 {
            let inserted = document.screen.insert(Layer(name: "View \(index)", kind: .view), into: document.screen.id)
            #expect(inserted)
            document.normalize()
        }
        let views = document.graph.nodes.filter { $0.kind == PatchKind.view }
        #expect(views.count == 5)
        #expect(views.allSatisfy { $0.position.x.isFinite && $0.position.y.isFinite })
        // The patches placed now sit at different places from one another.
        let placed = views.filter { $0.layerID != first.id && $0.layerID != document.screen.id }.map(\.position)
        #expect(Set(placed.map { "\($0.x),\($0.y)" }).count == placed.count)
    }
}

@Suite struct DesignToolModelTests {
    func sample() -> (Document, slider: NodeID, toggle: NodeID) {
        let box = Layer(name: "Box", kind: .view)
        var document = Document(screen: Layer(kind: .screen, children: [box]))
        let slider = document.graph.add(PatchNode(kind: PatchKind.slider, position: Point2(x: 0, y: 0)))
        let toggle = document.graph.add(PatchNode(kind: PatchKind.toggle, position: Point2(x: 0, y: 120)))
        document.graph.tools = [DesignTool(name: "Card", controls: [toggle, slider])]
        return (document, slider, toggle)
    }

    @Test func aFileWithoutToolsOpensAndOneWithNoneWritesNone() throws {
        let plain = Document(screen: Layer(kind: .screen))
        let json = String(decoding: try plain.encoded(), as: UTF8.self)
        #expect(!json.contains("\"tools\""))
        #expect(try Document.decode(from: plain.encoded()).graph.tools.isEmpty)
    }

    @Test func toolsRoundTripInTheirOrder() throws {
        let (document, slider, toggle) = sample()
        let decoded = try Document.decode(from: document.encoded())
        #expect(decoded == document)
        #expect(decoded.graph.tools.first?.controls == [toggle, slider])
    }

    @Test func normalizeKeepsOnlyControlsThatAreThereOnceEach() {
        var (document, slider, toggle) = sample()
        let spring = document.graph.add(PatchNode(kind: "spring", position: Point2(x: 300, y: 0)))
        document.graph.tools[0].controls += [UUID(), spring, slider]
        document.graph.tools.append(DesignTool(name: "Again", controls: [toggle]))
        document.normalize()
        #expect(document.graph.tools[0].controls == [toggle, slider])
        #expect(document.graph.tools[1].controls.isEmpty)
        let once = document
        document.normalize()
        #expect(document == once)

        document.graph.remove(slider)
        document.normalize()
        #expect(document.graph.tools[0].controls == [toggle])
    }

    @Test func aControlInNoToolIsLoose() {
        var (document, slider, _) = sample()
        let extra = document.graph.add(PatchNode(kind: PatchKind.curve, position: Point2(x: 300, y: 0)))
        #expect(document.graph.looseControls == [extra])
        document.graph.tools = []
        #expect(Set(document.graph.looseControls).contains(slider))
    }
}
