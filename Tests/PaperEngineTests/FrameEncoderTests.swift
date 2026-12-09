import Foundation
import Testing
import PaperGallery
import PaperModel
@testable import PaperEngine

/// The frame the web player's renderer reads (`Web/FRAME_FORMAT.md`): what `FrameEncoder`
/// writes reads back the same, strings are sent once, and numbers are always finite.
@Suite struct FrameEncoderTests {
    /// A tree with a view of every kind and every optional part.
    static func everyKind() -> ResolvedLayer {
        let red = ColorValue(red: 1, green: 0, blue: 0, alpha: 0.5)
        let children: [Layer] = [
            Layer(name: "Box", kind: .view, properties: [
                .position: .point(Point2(x: 10, y: 20)), .size: .size(Size2(width: 100, height: 50)),
                .fill: .color(red), .cornerRadius: .number(12), .strokeWidth: .number(2),
                .shadowRadius: .number(8), .shadowOffset: .point(Point2(x: 1, y: 3)), .backgroundBlur: .number(20),
                .scale: .number(1.5), .rotation: .number(45), .opacity: .number(0.75), .clips: .bool(true),
            ]),
            Layer(name: "Dot", kind: .ellipse),
            Layer(name: "Label", kind: .text, properties: [
                .text: .text("Héllo \"world\"\n"), .fontFamily: .text("Inter"), .fontSize: .number(22),
                .fontWeight: .number(600), .italic: .bool(true), .singleLine: .bool(true),
                .textAlignment: .text("Center"), .widthMode: .text("Auto"), .textColor: .color(red),
            ]),
            Layer(name: "Photo", kind: .image, properties: [.image: .text("Sunset.jpg")]),
            Layer(name: "Heart", kind: .symbol, properties: [.symbol: .text("sf:heart.fill"), .fontWeight: .number(700)]),
            Layer(name: "Camera", kind: .camera, properties: [.enabled: .bool(false)]),
            Layer(name: "Clip", kind: .video, properties: [
                .video: .text("Sunset.mov"), .contentMode: .text("Fit"), .muted: .bool(true),
                .volume: .number(0.5), .playbackRate: .number(2), .loops: .bool(false),
            ]),
            Layer(name: "Field", kind: .textField, properties: [.placeholder: .text("Name"), .textAlignment: .text("Right"), .heightMode: .text("Auto"), .padding: .number(9)]),
            Layer(name: "Card", kind: .component),
        ]
        var page = Layer(name: "Home", kind: .view, children: children)
        page.page = true
        let root = Layer(name: "Screen", kind: .screen, properties: [.size: .size(Size2(width: 393, height: 852))], children: [page])
        var resolved = ResolvedLayer(root)
        var home = resolved.children[0]
        home.children[7].isEditing = true
        home.children[6].playhead = Playhead(time: 3.25, isPlaying: true)
        var box = home.children[0]
        box.shader = ResolvedShader(source: "half4 main(float2 p) { return half4(1); }", values: [
            "amount": .number(0.5), "on": .bool(true), "tap": .pulse(true), "label": .text("hi"),
            "tint": .color(red), "center": .point(Point2(x: 1, y: 2)), "extent": .size(Size2(width: 3, height: 4)),
            "list": .array([.number(1), .text("a")]), "data": .object(["b": .bool(false), "a": .number(.nan)]),
        ], time: 1.5)
        box.scene = SceneUse(values: ["cameraYaw": .number(30)])
        box.drawing = Drawing(commands: [
            .save, .translate(1, 2), .beginPath, .move(0, 0), .line(10, 0.5), .close,
            .fill(.init(paint: .color(ColorValue(red: 1, green: 0, blue: 0)), alpha: 1, shadow: .init(color: .black, blur: 4, offset: Point2(x: 0, y: 2)))),
            .stroke(.init(paint: .linear(from: .zero, to: Point2(x: 10, y: 0), stops: [.init(at: 0, color: .white), .init(at: 1, color: .black)]), alpha: 0.5, shadow: nil),
                    .init(width: 2, cap: "round", join: "bevel", dash: [4, 2])),
            .text("Hi", x: 3, y: 4, style: .init(paint: .color(.black), alpha: 1, shadow: nil), font: .init(size: 12, weight: 400, align: "left", baseline: "top")),
            .image("Sunset.jpg", 0, 0, 10, 10, alpha: 1), .restore,
        ], stamp: 7)
        box.custom = ResolvedCustom(kind: "com.example.gauge")
        home.children[0] = box
        resolved.children[0] = home
        return resolved
    }

    static func count(_ layer: ResolvedLayer) -> Int { 1 + layer.children.reduce(0) { $0 + count($1) } }

    @Test func everyKindAndPartReadsBack() throws {
        let tree = Self.everyKind()
        let encoder = FrameEncoder()
        let decoder = FrameDecoder()
        let frame = try decoder.decode(encoder.encode(tree, wantsFrame: true))
        #expect(frame.wantsFrame)
        #expect(frame.width == 393 && frame.height == 852)
        #expect(frame.layers.count == Self.count(tree))
        #expect(frame.layers.map(\.kind) == [0, 1, 1, 2, 3, 4, 5, 6, 7, 8, 9])
        #expect(frame.layers.map(\.name) == ["Screen", "Home", "Box", "Dot", "Label", "Photo", "Heart", "Camera", "Clip", "Field", "Card"])
        #expect(frame.layers[0].childCount == 1 && frame.layers[1].childCount == 9 && frame.layers[2].childCount == 0)
        #expect(frame.layers[1].flags & 1 != 0, "a page")
        let home = tree.children[0]
        for (layer, resolved) in zip(frame.layers.dropFirst(2), home.children) {
            #expect(layer.key == "\(resolved.id.uuidString)#0")
        }

        let box = frame.layers[2]
        #expect(box.parts == 0b1111_0000)
        let boxTree = home.children[0]
        #expect(box.x == Float(boxTree.origin.x) && box.y == Float(boxTree.origin.y))
        #expect(box.width == 100 && box.height == 50 && box.scale == 1.5 && box.rotation == 45 && box.opacity == 0.75)
        #expect(box.cornerRadius == 12 && box.strokeWidth == 2 && box.shadowRadius == 8 && box.backgroundBlur == 20)
        #expect(box.fill == [1, 0, 0, 0.5] && box.shadowOffset == [1, 3])
        #expect(box.flags == 0b1100, "clips and enabled")
        let shader = try #require(box.shader)
        #expect(shader.source.hasPrefix("half4 main") && shader.time == 1.5)
        #expect(shader.values.map(\.name) == ["amount", "center", "data", "extent", "label", "list", "on", "tap", "tint"])
        let values = Dictionary(uniqueKeysWithValues: shader.values.map { ($0.name, $0.value) })
        #expect(values["amount"] == .number(0.5))
        #expect(values["on"] == .bool(true) && values["tap"] == .bool(true))
        #expect(values["label"] == .text("hi"))
        #expect(values["tint"] == .color([1, 0, 0, 0.5]))
        #expect(values["center"] == .point([1, 2]) && values["extent"] == .size([3, 4]))
        #expect(values["list"] == .other("[1,\"a\"]"))
        #expect(values["data"] == .other("{\"a\":0,\"b\":false}"))
        let scene = try #require(box.scene)
        #expect(try JSONDecoder().decode(SceneUse.self, from: Data(scene.utf8)) == boxTree.scene)
        #expect(box.custom == "com.example.gauge")
        let drawing = try #require(box.drawing)
        #expect(drawing.stamp == 7)
        // What a script's canvas would have written: it reads back as the same steps.
        let commands = DrawCommand.read(drawing.json, images: { $0 })
        #expect(commands == boxTree.drawing?.commands)

        let label = try #require(frame.layers[4].text)
        #expect(frame.layers[4].parts == 1)
        #expect(label.text == "Héllo \"world\"\n" && label.placeholder == "" && label.fontFamily == "Inter")
        #expect(label.fontSize == 22 && label.fontWeight == 600 && label.alignment == 1 && label.color == [1, 0, 0, 0.5])
        #expect(label.flags == 0b0111, "italic, single line, width Auto")
        #expect(frame.layers[5].image == "Sunset.jpg")
        #expect(frame.layers[6].symbol == FrameDecoder.Symbol(name: "sf:heart.fill", fontWeight: 700))
        #expect(frame.layers[7].flags & 0b1000 == 0, "the camera is not enabled")
        let video = try #require(frame.layers[8].video)
        #expect(video == FrameDecoder.Video(name: "Sunset.mov", flags: 0b0111, volume: 0.5, rate: 2, time: 3.25))
        let field = frame.layers[9]
        #expect(field.flags & 0b10 != 0, "being typed in")
        #expect(field.text?.placeholder == "Name" && field.text?.text == "" && field.text?.alignment == 2)
        #expect(field.text?.flags == 0b1000, "height Auto")
        #expect(field.text?.padding == 9, "a text field's padding")
        #expect(label.padding == 0, "a text view has none")
        #expect(frame.layers[10].parts == 0)
    }

    @Test func aTextFieldsPaddingIsResolvedAsTheNativeRendererDoes() throws {
        func padding(_ stored: Double, width: Double) throws -> Float? {
            let field = Layer(name: "Field", kind: .textField, properties: [
                .padding: .number(stored), .size: .size(Size2(width: width, height: 44)),
            ])
            let root = Layer(name: "Screen", kind: .screen, properties: [.size: .size(Size2(width: 393, height: 852))], children: [field])
            return try FrameDecoder().decode(FrameEncoder().encode(ResolvedLayer(root), wantsFrame: false)).layers[1].text?.padding
        }
        #expect(try padding(16, width: 200) == 16)
        #expect(try padding(500, width: 200) == 100, "at most half the width")
        #expect(try padding(-4, width: 200) == 0)
        #expect(try padding(.nan, width: 200) == 0)
    }

    @Test func stringsAreSentOnce() throws {
        var tree = Self.everyKind()
        let encoder = FrameEncoder()
        let decoder = FrameDecoder()
        let first = encoder.encode(tree, wantsFrame: false)
        let firstFrame = try decoder.decode(first)
        #expect(!firstFrame.wantsFrame)
        #expect(Set(firstFrame.newStrings).count == firstFrame.newStrings.count, "no string twice")
        #expect(!firstFrame.newStrings.contains(""))
        #expect(firstFrame.newStrings.count == encoder.stringCount)
        let keys = firstFrame.layers.map(\.key)

        // Text that changes is inline: the table does not grow, and the second frame,
        // with the drawing unchanged, is smaller.
        tree.children[0].children[2].overrides[.text] = .text("Counter 41")
        let second = encoder.encode(tree, wantsFrame: true)
        let secondFrame = try decoder.decode(second)
        #expect(secondFrame.newStrings.isEmpty)
        #expect(secondFrame.layers.map(\.key) == keys)
        #expect(secondFrame.layers[4].text?.text == "Counter 41")
        #expect(secondFrame.layers[2].drawing == FrameDecoder.Drawing(stamp: 7, json: ""), "the same drawing is not sent again")
        #expect(second.count < first.count)

        tree.children[0].children[2].overrides[.text] = .text("Counter 42")
        let third = try decoder.decode(encoder.encode(tree, wantsFrame: true))
        #expect(third.newStrings.isEmpty)
        #expect(third.layers[4].text?.text == "Counter 42")

        // A new name is sent, once, at the next index.
        tree.children[0].children[3].overrides[.image] = .text("Other.png")
        let fourth = try decoder.decode(encoder.encode(tree, wantsFrame: true))
        #expect(fourth.newStrings == ["Other.png"])
        #expect(fourth.layers[5].image == "Other.png")
        #expect(decoder.table.count == encoder.stringCount + 1)

        // A drawing whose view was away a frame is sent again.
        var without = tree
        without.children[0].children.remove(at: 0)
        _ = try decoder.decode(encoder.encode(without, wantsFrame: true))
        let back = try decoder.decode(encoder.encode(tree, wantsFrame: true))
        #expect(back.layers[2].drawing?.json.isEmpty == false)
    }

    /// A layer as a renderer ends up with it: a drawing left out as unchanged is the one it
    /// was last sent with.
    static func filledIn(_ layers: [FrameDecoder.Layer], drawings: inout [String: FrameDecoder.Drawing]) -> [FrameDecoder.Layer] {
        layers.map { layer in
            var layer = layer
            if let drawing = layer.drawing {
                if drawing.json.isEmpty, let kept = drawings[layer.key] { layer.drawing = kept }
                drawings[layer.key] = layer.drawing
            }
            return layer
        }
    }

    @Test func aLongRunWithNewStringsEveryFrameStaysBounded() throws {
        // A prototype that polls: a new picture name every frame, and a row that is a new
        // view every frame, while the rest stays.
        var tree = Self.everyKind()
        let encoder = FrameEncoder(), decoder = FrameDecoder()
        var drawings: [String: FrameDecoder.Drawing] = [:]
        var mostStrings = 0, mostSlots = 0, resetFrames = 0, lastReset = -10
        let frames = 2 * FrameEncoder.mostStrings + 512
        for index in 0..<frames {
            tree.children[0].children[3].overrides[.image] = .text("fetched:\(UUID().uuidString)")
            if tree.children[0].children.count > 9 { tree.children[0].children.removeLast() }
            tree.children[0].children.append(ResolvedLayer(Layer(name: "Row \(index % 3)", kind: .view)))
            tree.children[0].children[2].overrides[.text] = .text("Polled \(index)")

            let frame = try decoder.decode(encoder.encode(tree, wantsFrame: true))
            if frame.resetsStrings {
                resetFrames += 1
                lastReset = index
            }
            mostStrings = max(mostStrings, encoder.stringCount)
            mostSlots = max(mostSlots, encoder.slotCount)
            #expect(decoder.table.count == encoder.stringCount + 1)

            // What the renderer has is what a new encoder, which has sent nothing, says: checked
            // around each reset and every so often between.
            let got = Self.filledIn(frame.layers, drawings: &drawings)
            guard index - lastReset < 3 || index % 16 == 0 else { continue }
            let whole = try FrameDecoder().decode(FrameEncoder().encode(tree, wantsFrame: true))
            if got != whole.layers {
                Issue.record("frame \(index) reads differently")
                break
            }
        }
        #expect(resetFrames >= 2 && resetFrames == encoder.resets)
        #expect(mostStrings <= FrameEncoder.mostStrings + 64, "\(mostStrings)")
        #expect(mostSlots <= 2 * 12 + 64, "\(mostSlots)")
    }

    @Test func aResetFrameSendsEveryStringItUses() throws {
        var tree = Self.everyKind()
        let encoder = FrameEncoder(), decoder = FrameDecoder()
        var index = 0
        var reset: FrameDecoder.Frame?
        while reset == nil, index < 2 * FrameEncoder.mostStrings {
            tree.children[0].children[3].overrides[.image] = .text("fetched:\(index)")
            let frame = try decoder.decode(encoder.encode(tree, wantsFrame: false))
            if frame.resetsStrings { reset = frame }
            index += 1
        }
        let frame = try #require(reset)
        #expect(encoder.resets == 1)
        // Starts at 1 again, and carries just what this frame uses: what a first frame would.
        let first = try FrameDecoder().decode(FrameEncoder().encode(tree, wantsFrame: false))
        #expect(Set(frame.newStrings) == Set(first.newStrings))
        #expect(decoder.table == [""] + frame.newStrings)
        #expect(frame.layers[2].drawing?.json.isEmpty == false, "the drawing is sent again in full")
        // A decoder that ignored the flag would read the wrong strings: the indices start over.
        let next = try decoder.decode(encoder.encode(tree, wantsFrame: false))
        #expect(!next.resetsStrings && next.newStrings.isEmpty)
        #expect(next.layers.map(\.name) == first.layers.map(\.name))
    }

    @Test func aLargeTreeIsNotResetEveryFrame() throws {
        // More views than the table's bound, all of them in every frame: the table holds
        // what the frames use, and starts again only when most of it is not used.
        let rows = (0..<(FrameEncoder.mostStrings + 500)).map { _ in Layer(name: "Row", kind: .view) }
        let root = Layer(name: "Screen", kind: .screen, children: rows)
        let tree = ResolvedLayer(root)
        let encoder = FrameEncoder(), decoder = FrameDecoder()
        for _ in 0..<4 {
            let frame = try decoder.decode(encoder.encode(tree, wantsFrame: false))
            #expect(!frame.resetsStrings)
        }
        #expect(encoder.resets == 0)
    }

    @Test func numbersAreAlwaysFinite() throws {
        var tree = Self.everyKind()
        for edge in [Double.nan, .infinity, -.infinity] {
            var box = tree.children[0].children[0]
            box.overrides[.position] = .point(Point2(x: edge, y: edge))
            box.overrides[.size] = .size(Size2(width: edge, height: 1e300))
            box.overrides[.opacity] = .number(edge)
            box.overrides[.fill] = .color(ColorValue(red: edge, green: 0, blue: 0))
            box.shader?.time = edge
            box.shader?.values["amount"] = .number(edge)
            box.shader?.values["list"] = .array([.number(edge)])
            box.scene = SceneUse(values: ["cameraYaw": .number(edge)])
            box.drawing = Drawing(commands: [.move(edge, 1), .rect(edge, edge, 1, 1)], stamp: Int.max)
            tree.children[0].children[0] = box
            var clip = tree.children[0].children[6]
            clip.playhead = Playhead(time: edge, isPlaying: false)
            tree.children[0].children[6] = clip

            let frame = try FrameDecoder().decode(FrameEncoder().encode(tree, wantsFrame: false))
            for layer in frame.layers {
                let numbers = [layer.x, layer.y, layer.width, layer.height, layer.scale, layer.rotation, layer.opacity]
                    + layer.fill + layer.stroke + layer.shadow + layer.shadowOffset
                #expect(numbers.allSatisfy { $0.isFinite })
            }
            let written = frame.layers[2]
            #expect(written.x == 0 && written.opacity == 0 && written.fill[0] == 0)
            #expect(written.height == Float.greatestFiniteMagnitude, "too large for an f32: the largest there is")
            #expect(written.shader?.time == 0)
            #expect(written.shader?.values.first { $0.name == "amount" }?.value == .number(0))
            #expect(written.shader?.values.first { $0.name == "list" }?.value == .other("[0]"))
            let scene = try #require(written.scene)
            #expect(try JSONDecoder().decode(SceneUse.self, from: Data(scene.utf8)).number("cameraYaw") == 0)
            #expect(written.drawing?.json == "[[\"m\",0,1],[\"r\",0,0,1,1]]")
            #expect(frame.layers[8].video?.time == 0)
        }
    }

    @Test func everyGalleryExampleEncodes() throws {
        for item in Gallery.items {
            let runtime = Runtime(document: item.make())
            let encoder = FrameEncoder()
            let decoder = FrameDecoder()
            for _ in 0..<2 {
                runtime.tick(dt: 1.0 / 60)
                let tree = runtime.resolved
                let frame = try decoder.decode(encoder.encode(tree, wantsFrame: runtime.needsAnotherFrame))
                #expect(frame.layers.count == Self.count(tree), "\(item.id)")
                #expect(frame.wantsFrame == runtime.needsAnotherFrame, "\(item.id)")
                // The child counts describe a tree that ends with the last layer.
                var open = 1
                for layer in frame.layers { open += Int(layer.childCount) - 1 }
                #expect(open == 0, "\(item.id)")
                #expect(Set(frame.layers.map(\.key)).count == frame.layers.count, "\(item.id): keys are unique")
            }
        }
    }
}
