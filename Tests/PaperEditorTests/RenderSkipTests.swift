import AppKit
import Foundation
import PaperEngine
import PaperGallery
import PaperModel
@testable import PaperRender
import QuartzCore
import Testing
@testable import PaperEditor

/// What the renderer leaves alone from one frame to the next must never show: a frame drawn
/// by a renderer that has drawn every frame before it is the picture a renderer new to the
/// tree draws.
@Suite struct RenderSkipTests {
    /// The bytes of a picture.
    static func bytes(_ rep: NSBitmapImageRep) -> Data {
        guard let data = rep.bitmapData else { return Data() }
        return Data(bytes: data, count: rep.bytesPerRow * rep.pixelsHigh)
    }

    /// What is done to every gallery example for `everyGalleryExampleAsItWasDrawnBefore`:
    /// left alone, dragged, let go, tapped, left alone again, with a picture at each turn.
    static func session(_ size: Size2) -> [ViewerSnapshot.Step] {
        let middle = Point2(x: size.width / 2, y: size.height / 2)
        return [
            .look, .wait(0.1), .look, .look,
            .down(middle), .move(to: Point2(x: size.width * 0.7, y: size.height * 0.62), seconds: 0.25), .look,
            .move(to: Point2(x: size.width * 0.3, y: size.height * 0.4), seconds: 0.25), .look,
            .up(), .wait(0.3), .look,
            .tap(Point2(x: size.width / 2, y: size.height * 0.3)), .wait(0.4), .look,
            .tap(Point2(x: size.width * 0.5, y: size.height * 0.8)), .wait(0.1), .look,
            .wait(1.2), .look, .look,
        ]
    }

    // MARK: A renderer that has drawn every frame against one new to each

    static let screenSize = CGSize(width: 240, height: 240)

    /// The root layer as it is drawn now, as bytes.
    static func picture(_ renderer: LayerRenderer) -> Data {
        let size = screenSize
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )
        guard let rep, let context = NSGraphicsContext(bitmapImageRep: rep) else { return Data() }
        renderer.finishGPUWork()
        renderer.rootLayer.render(in: context.cgContext)
        return bytes(rep)
    }

    static func solid(_ color: ColorValue) -> CGImage {
        let context = CGContext(
            data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(color.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        return context.makeImage()!
    }

    /// What a frame is drawn from: the tree, and everything a renderer is given from outside it.
    struct World {
        var overrides: [LayerID: [LayerProperty: Value]] = [:]
        var shaderInputs: [LayerID: [String: [Value]]] = [:]
        var time = 0.0
        var pictures: [String: CGImage] = [:]
        var icon: VectorGlyph?
        var density: CGFloat = 1
        var zoom: CGFloat = 1
        var offset = CGPoint.zero

        func tree(_ screen: Layer) -> ResolvedLayer {
            var tree = ResolvedLayer(screen, overrides: overrides)
            tree.setShaderInputs(shaderInputs, time: time)
            return tree
        }

        func give(_ renderer: LayerRenderer) {
            let pictures = pictures, icon = icon
            renderer.contentsScale = density
            renderer.imageProvider = { pictures[$0] }
            renderer.iconProvider = { _, _ in icon }
            renderer.setViewport(scale: zoom, offset: offset)
        }
    }

    /// A screen with one of everything `LayerRenderer` leaves alone when it can: every kind
    /// of view, text in a family that may not be here yet, an icon and a picture that
    /// arrive late, a shader over the views in it, glass and a blur over what is behind them.
    struct Stage {
        var screen: Layer
        var card: Layer, dot: Layer, title: Layer, fetched: Layer, star: Layer, heart: Layer, home: Layer
        var photo: Layer, tinted: Layer, label: Layer, chip: Layer, frosted: Layer, glass: Layer, clipped: Layer, field: Layer

        static func color(_ hex: String) -> Value { .color(ColorValue(hex: hex)!) }

        static func layer(
            _ name: String, _ kind: LayerKind, _ x: Double, _ y: Double, _ width: Double, _ height: Double,
            _ properties: [LayerProperty: Value], children: [Layer] = []
        ) -> Layer {
            var all = properties
            all[.position] = .point(Point2(x: x, y: y))
            all[.size] = .size(Size2(width: width, height: height))
            return Layer(name: name, kind: kind, properties: all, children: children)
        }

        init() {
            let color = Self.color, layer = Self.layer
            card = layer("Card", .view, 10, 10, 90, 70, [
                .fill: color("#E5484D"), .cornerRadius: .number(12), .shadowRadius: .number(6),
                .shadowColor: .color(ColorValue(white: 0, alpha: 0.4)), .shadowOffset: .point(Point2(x: 0, y: 3)),
                .strokeWidth: .number(2), .strokeColor: color("#1B1B1F"),
            ], [])
            dot = layer("Dot", .ellipse, 110, 14, 50, 50, [
                .fill: color("#30A46C"), .strokeWidth: .number(3), .strokeColor: color("#0B3B2E"),
            ], [])
            title = layer("Title", .text, 14, 92, 150, 22, [
                .text: .text("Left alone"), .fontSize: .number(17), .fontWeight: .number(600), .textColor: color("#111111"),
            ], [])
            fetched = layer("Fetched", .text, 14, 116, 150, 22, [
                .text: .text("A family on its way"), .fontSize: .number(15), .fontFamily: .text("ABeeZee"), .textColor: color("#3E63DD"),
            ], [])
            star = layer("Star", .symbol, 170, 12, 28, 28, [.symbol: .text("star.fill"), .fill: color("#F5A623")], [])
            heart = layer("Heart", .symbol, 204, 12, 28, 28, [.symbol: .text("lucide:heart"), .fill: color("#E5484D")], [])
            home = layer("Home", .symbol, 170, 46, 28, 28, [.symbol: .text("material:home"), .fill: color("#111111")], [])
            photo = layer("Photo", .image, 170, 84, 60, 44, [.image: .text("fetched:photo"), .cornerRadius: .number(8)], [])
            label = layer("Tinted Label", .text, 6, 8, 80, 20, [
                .text: .text("In a shader"), .fontSize: .number(13), .textColor: color("#FFFFFF"),
            ], [])
            chip = layer("Chip", .view, 60, 22, 24, 12, [.fill: color("#30A46C"), .cornerRadius: .number(6)], [])
            tinted = layer("Tinted", .view, 10, 150, 96, 40, [.fill: color("#3E63DD"), .cornerRadius: .number(10)], [label, chip])
            tinted.shader = ShaderUse(source: """
            struct Inputs { float amount = 0.25; };
            float4 shader(Frame frame, Inputs in) {
                float4 color = content(frame, frame.position);
                return float4(mix(color.rgb, float3(1, 0.8, 0), in.amount * frame.uv.x), color.a);
            }
            """)
            frosted = layer("Frosted", .view, 60, 30, 80, 76, [
                .fill: .color(ColorValue(white: 1, alpha: 0.2)), .cornerRadius: .number(14), .backgroundBlur: .number(8),
            ], [])
            glass = layer("Glass", .view, 120, 70, 90, 70, [.fill: .color(ColorValue(white: 1, alpha: 0)), .cornerRadius: .number(16)], [])
            glass.shader = ShaderUse(source: """
            struct Inputs { float bend = 6; };
            float4 shader(Frame frame, Inputs in) {
                float2 from = frame.position + (frame.uv - 0.5) * in.bend;
                float4 back = behind(frame, from);
                return float4(mix(back.rgb, float3(1), 0.15), 1);
            }
            """)
            let inside = layer("Inside", .view, -10, -10, 60, 30, [.fill: color("#8E4EC6")], [])
            clipped = layer("Clipped", .view, 120, 150, 60, 40, [
                .fill: color("#F2F2F7"), .cornerRadius: .number(10), .clips: .bool(true), .shadowRadius: .number(4),
                .shadowColor: .color(ColorValue(white: 0, alpha: 0.3)),
            ], [inside])
            field = layer("Field", .textField, 10, 200, 180, 30, [
                .placeholder: .text("Type here"), .fill: color("#F2F2F7"), .cornerRadius: .number(8),
            ], [])
            screen = Layer(name: "Screen", kind: .screen, properties: [
                .size: .size(Size2(width: 240, height: 240)), .fill: color("#FFFFFF"),
            ], children: [card, dot, title, fetched, star, heart, home, photo, tinted, frosted, glass, clipped, field])
        }
    }

    /// Draws frame after frame with one renderer that lives through them all, which may
    /// leave alone whatever it finds unchanged, and with a renderer made new for each, which
    /// can leave nothing alone. Every frame must be the same picture from both. One thing
    /// changes at a time, and after each change comes a frame in which nothing does.
    @Test(arguments: [true, false])
    func aRendererThatHasDrawnEveryFrameDrawsWhatANewOneDoes(waits: Bool) throws {
        try #require(ShaderCompiler.shared != nil)
        let stage = Stage()
        var world = World()
        let kept = LayerRenderer()
        kept.waitsForGPU = waits
        kept.rootLayer.bounds = CGRect(origin: .zero, size: Self.screenSize)
        var last = Data()
        var changes = 0

        /// Draws the world as it is with both, twice over, and says whether the picture
        /// is another than the frame before.
        @discardableResult func frame(_ name: String) -> Bool {
            var changed = false
            for again in [false, true] {
                let tree = world.tree(stage.screen)
                world.give(kept)
                kept.render(tree)
                let fresh = LayerRenderer()
                fresh.rootLayer.bounds = CGRect(origin: .zero, size: Self.screenSize)
                world.give(fresh)
                fresh.render(tree)
                let old = Self.picture(kept), new = Self.picture(fresh)
                #expect(old == new, "\(name)\(again ? ", drawn again" : "")")
                if again {
                    #expect(old == last, "\(name): a frame with nothing new is another picture")
                } else {
                    changed = old != last
                }
                last = old
            }
            if changed { changes += 1 }
            return changed
        }
        func set(_ layer: Layer, _ property: LayerProperty, _ value: Value) { world.overrides[layer.id, default: [:]][property] = value }
        func color(_ hex: String) -> Value { Stage.color(hex) }

        frame("as it starts")
        let skippedAtFirst = kept.skipped
        frame("nothing new")
        #expect(kept.skipped > skippedAtFirst)
        // By now neither shader view nor the backdrop is drawn again for a frame like the last.
        let drawnAtFirst = (shaders: kept.shaderDraws, backdrops: kept.backdropDraws)
        let leftAtFirst = (shaders: kept.shaderSkips, backdrops: kept.backdropSkips)
        frame("still nothing new")
        #expect(kept.shaderDraws == drawnAtFirst.shaders && kept.backdropDraws == drawnAtFirst.backdrops)
        #expect(kept.shaderSkips == leftAtFirst.shaders + 4 && kept.backdropSkips == leftAtFirst.backdrops + 2)

        // One property of one view at a time, of every kind.
        set(stage.card, .fill, color("#0090FF")); #expect(frame("a view's fill"))
        set(stage.card, .position, .point(Point2(x: 24, y: 18))); #expect(frame("a view moved behind the blur"))
        set(stage.card, .cornerRadius, .number(30)); #expect(frame("a view's corners"))
        set(stage.card, .shadowRadius, .number(0)); #expect(frame("a shadow gone"))
        set(stage.card, .shadowRadius, .number(9)); #expect(frame("a shadow back"))
        set(stage.card, .shadowOffset, .point(Point2(x: 6, y: 6))); #expect(frame("a shadow's offset"))
        set(stage.card, .shadowColor, color("#FF0000")); #expect(frame("a shadow's color"))
        set(stage.card, .strokeWidth, .number(0)); #expect(frame("a border gone"))
        set(stage.card, .opacity, .number(0.6)); #expect(frame("a view's opacity"))
        set(stage.card, .rotation, .number(12)); #expect(frame("a view turned"))
        set(stage.card, .scale, .number(0.9)); #expect(frame("a view scaled"))
        set(stage.dot, .strokeColor, color("#FF00FF")); #expect(frame("an ellipse's stroke"))
        set(stage.dot, .strokeWidth, .number(0)); #expect(frame("an ellipse's stroke gone"))
        set(stage.dot, .size, .size(Size2(width: 60, height: 40))); #expect(frame("an ellipse's size"))
        set(stage.title, .text, .text("Changed")); #expect(frame("a text's string"))
        set(stage.title, .textColor, color("#E5484D")); #expect(frame("a text's color"))
        set(stage.title, .fontWeight, .number(300)); #expect(frame("a text's weight"))
        set(stage.title, .fontSize, .number(20)); #expect(frame("a text's size"))
        set(stage.title, .italic, .bool(true)); #expect(frame("a text's slant"))
        set(stage.title, .fontFamily, .text("Georgia")); #expect(frame("a text's family"))
        set(stage.title, .textAlignment, .text("Right")); #expect(frame("a text's alignment"))
        set(stage.star, .fill, color("#0090FF")); #expect(frame("a symbol's color"))
        set(stage.star, .symbol, .text("moon.fill")); #expect(frame("a symbol's name"))
        set(stage.star, .size, .size(Size2(width: 36, height: 36))); #expect(frame("a symbol's size"))
        set(stage.heart, .fontWeight, .number(700)); #expect(frame("an icon's weight"))
        set(stage.photo, .cornerRadius, .number(20)); frame("a picture's corners, with no picture yet")
        set(stage.field, .text, .text("Typed")); #expect(frame("a field's text"))
        set(stage.field, .fill, color("#D9F2E3")); #expect(frame("a field's fill"))
        set(stage.clipped, .clips, .bool(false)); #expect(frame("a view that clips no more"))
        set(stage.clipped, .clips, .bool(true)); #expect(frame("a view that clips again"))
        set(stage.clipped, .shadowRadius, .number(0)); #expect(frame("a clipping view without its shadow"))

        // What arrives late from outside the tree, which stays as it is.
        world.pictures["fetched:photo"] = Self.solid(ColorValue(hex: "#30A46C")!); #expect(frame("a picture arrived"))
        world.pictures["fetched:photo"] = Self.solid(ColorValue(hex: "#8E4EC6")!); #expect(frame("another picture under the same name"))
        world.pictures["fetched:photo"] = nil; #expect(frame("a picture gone"))
        world.pictures["fetched:photo"] = Self.solid(ColorValue(hex: "#30A46C")!); #expect(frame("a picture back"))
        world.icon = VectorGlyph(box: CGRect(x: 0, y: 0, width: 24, height: 24), filled: CGPath(rect: CGRect(x: 4, y: 4, width: 16, height: 16), transform: nil))
        #expect(frame("an icon arrived"))
        let family = try #require(GoogleFonts.family("abeezee"))
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/fonts/ABeeZee-400.ttf")
        // Registering is for the whole process, so another test may have done it already.
        let here = FontBook.isAvailable("ABeeZee")
        #expect(FontBook.register(try Data(contentsOf: file), named: GoogleFonts.assetName(family: family, style: "400")))
        let arrived = frame("a font arrived")
        if !here { #expect(arrived) }
        world.density = 2; frame("another density")
        world.zoom = 0.75; world.offset = CGPoint(x: 20, y: 12); #expect(frame("another viewport"))
        world.zoom = 1; world.offset = .zero; #expect(frame("the viewport back"))

        // Shaders, glass and blur: their own inputs, what is in them, what is behind them.
        world.shaderInputs[stage.tinted.id] = ["amount": [.number(0.9)]]; #expect(frame("a shader's input"))
        // (Not its text: Core Animation fades a text drawn off screen into its new string
        // over a quarter of a second of the clock, in any renderer that drew the old one.)
        set(stage.chip, .fill, color("#FFD60A")); #expect(frame("a view's fill in a shader"))
        set(stage.chip, .position, .point(Point2(x: 40, y: 6))); #expect(frame("a view moved in a shader"))
        set(stage.tinted, .fill, color("#111111")); #expect(frame("a shader view's fill"))
        set(stage.tinted, .size, .size(Size2(width: 80, height: 50))); #expect(frame("a shader view's size"))
        set(stage.tinted, .position, .point(Point2(x: 16, y: 146))); #expect(frame("a shader view moved"))
        set(stage.chip, .visible, .bool(false)); #expect(frame("a view in a shader gone"))
        set(stage.chip, .visible, .bool(true)); #expect(frame("a view in a shader back"))
        world.shaderInputs[stage.glass.id] = ["bend": [.number(30)]]; #expect(frame("glass's input"))
        set(stage.photo, .position, .point(Point2(x: 150, y: 80))); #expect(frame("a picture moved behind glass"))
        set(stage.dot, .fill, color("#111111")); #expect(frame("a color behind glass and the blur"))
        set(stage.glass, .position, .point(Point2(x: 100, y: 60))); #expect(frame("glass moved"))
        set(stage.glass, .cornerRadius, .number(4)); #expect(frame("glass's corners"))
        set(stage.glass, .size, .size(Size2(width: 110, height: 60))); #expect(frame("glass's size"))
        set(stage.frosted, .backgroundBlur, .number(20)); #expect(frame("more blur"))
        set(stage.frosted, .fill, .color(ColorValue(red: 1, green: 0, blue: 0, alpha: 0.3))); #expect(frame("the blurring view's fill"))
        set(stage.frosted, .position, .point(Point2(x: 30, y: 20))); #expect(frame("the blurring view moved"))
        set(stage.frosted, .backgroundBlur, .number(0)); #expect(frame("no blur"))
        set(stage.frosted, .backgroundBlur, .number(8)); #expect(frame("blur again"))
        set(stage.title, .text, .text("Behind")); #expect(frame("a text behind the blur"))
        set(stage.card, .visible, .bool(false)); #expect(frame("a view behind the blur gone"))
        set(stage.card, .visible, .bool(true)); #expect(frame("a view behind the blur back"))
        set(stage.field, .position, .point(Point2(x: 60, y: 110))); #expect(frame("a field moved behind glass"))
        // After the glass in the tree, so not behind it: the glass is as it was.
        let drawnBefore = (shaders: kept.shaderDraws, backdrops: kept.backdropDraws)
        set(stage.clipped, .fill, color("#FFD60A")); #expect(frame("a view after the glass"))
        #expect(kept.shaderDraws == drawnBefore.shaders && kept.backdropDraws == drawnBefore.backdrops)
        // Before the glass and the blurring view, not in the other shader view: those two are drawn again, once.
        set(stage.photo, .cornerRadius, .number(2)); #expect(frame("a picture's corners behind glass"))
        #expect(kept.shaderDraws == drawnBefore.shaders + 1 && kept.backdropDraws == drawnBefore.backdrops + 1)
        world.time = 2; frame("another time, which no shader here reads")
        #expect(kept.shaderDraws == drawnBefore.shaders + 1)

        // Text drawn off screen fades to its new string over a quarter of a second of the
        // clock: the shader view it is in is drawn until it has, and then shows the new one.
        set(stage.label, .text, .text("Other"))
        for _ in 0..<3 {
            world.give(kept)
            kept.render(world.tree(stage.screen))
        }
        Thread.sleep(forTimeInterval: 0.4)
        #expect(frame("a text in a shader, once it has faded in"))

        #expect(changes > 55)
        #expect(kept.skipped > 1000)
    }

    /// Draws each tree in turn with a renderer that lives through them all and with one new
    /// to each, and wants the same bytes from both every time.
    static func drawsWhatANewOneDoes(_ trees: [(name: String, tree: ResolvedLayer)], waits: Bool = true) -> LayerRenderer {
        let kept = LayerRenderer()
        kept.waitsForGPU = waits
        kept.contentsScale = 1
        kept.rootLayer.bounds = CGRect(origin: .zero, size: screenSize)
        for (name, tree) in trees {
            kept.render(tree)
            let fresh = LayerRenderer()
            fresh.contentsScale = 1
            fresh.rootLayer.bounds = CGRect(origin: .zero, size: screenSize)
            fresh.render(tree)
            #expect(picture(kept) == picture(fresh), "\(name)")
        }
        return kept
    }

    /// A blurring view that comes to be in a shader view blurs nothing there (it is not on
    /// screen), and the shader view around it, which is drawn first, must not show the
    /// picture it had.
    @Test(arguments: [true, false])
    func aBlurMovedIntoAShaderViewShowsNoOldPicture(waits: Bool) throws {
        try #require(ShaderCompiler.shared != nil)
        let color = Stage.color, layer = Stage.layer
        let stripe = layer("Stripe", .view, 0, 0, 240, 120, [.fill: color("#E5484D")], [])
        var frosted = layer("Frosted", .view, 20, 80, 120, 80, [
            .fill: .color(ColorValue(white: 1, alpha: 0.1)), .backgroundBlur: .number(12),
        ], [])
        var tinted = layer("Tinted", .view, 20, 140, 200, 90, [.fill: color("#3E63DD")], [])
        tinted.shader = ShaderUse(source: """
        float4 shader(Frame frame) { return content(frame, frame.position); }
        """)
        func screen(_ children: [Layer]) -> ResolvedLayer {
            ResolvedLayer(Layer(name: "Screen", kind: .screen, properties: [
                .size: .size(Size2(width: 240, height: 240)), .fill: color("#FFFFFF"),
            ], children: children))
        }
        let apart = screen([stripe, frosted, tinted])
        frosted.properties[.position] = .point(Point2(x: 10, y: 5))
        tinted.children = [frosted]
        let inside = screen([stripe, tinted])
        let kept = Self.drawsWhatANewOneDoes([
            ("apart", apart), ("apart again", apart),
            ("the blur moved into the shader view", inside), ("nothing new", inside), ("still nothing new", inside),
            ("the blur out again", apart), ("nothing new, out", apart),
        ], waits: waits)
        #expect(kept.backdropSkips > 0)
    }

    /// What a backdrop was drawn from holds the backdrop's layer and its picture: it goes
    /// with the backdrop, whichever way the view stops blurring.
    @Test func aBackdropLetGoIsForgottenWithWhatItWasDrawnFrom() {
        let color = Stage.color, layer = Stage.layer
        let stripe = layer("Stripe", .view, 0, 0, 240, 120, [.fill: color("#E5484D")], [])
        let frosted = layer("Frosted", .view, 20, 80, 120, 80, [
            .fill: .color(ColorValue(white: 1, alpha: 0.1)), .backgroundBlur: .number(12),
        ], [])
        func screen(_ frosted: Layer) -> ResolvedLayer {
            ResolvedLayer(Layer(name: "Screen", kind: .screen, properties: [
                .size: .size(Size2(width: 240, height: 240)), .fill: color("#FFFFFF"),
            ], children: [stripe, frosted]))
        }
        var plain = frosted
        plain.properties[.backgroundBlur] = .number(0)
        var shaded = frosted
        shaded.shader = ShaderUse(source: "float4 shader(Frame frame) { return content(frame, frame.position); }")
        var round = frosted
        round.kind = .ellipse
        var cases = [("no blur", plain), ("another kind", round)]
        if ShaderCompiler.shared != nil { cases.append(("a shader view", shaded)) }
        for (name, other) in cases {
            let renderer = LayerRenderer()
            renderer.rootLayer.bounds = CGRect(origin: .zero, size: Self.screenSize)
            renderer.render(screen(frosted))
            #expect(renderer.hasBackdropRecord(for: frosted.id), "\(name): blurring")
            renderer.render(screen(other))
            #expect(!renderer.hasBackdropEntry(for: frosted.id), "\(name)")
            #expect(!renderer.hasBackdropRecord(for: frosted.id), "\(name)")
        }
    }

    /// A shader's input is the bytes it is given: 0 and -0 are one number to Swift and two
    /// to a shader, and a number that is not a number (given as 0) is the same each frame.
    @Test(arguments: [true, false])
    func aShaderInputOfAnotherSignIsDrawnAgain(waits: Bool) throws {
        try #require(ShaderCompiler.shared != nil)
        var tinted = Stage.layer("Tinted", .view, 20, 20, 200, 200, [.fill: Stage.color("#3E63DD")], children: [])
        tinted.shader = ShaderUse(source: """
        struct Inputs { float amount = 1; };
        float4 shader(Frame frame, Inputs in) {
            return as_type<uint>(in.amount) == 0 ? float4(0, 1, 0, 1) : float4(1, 0, 0, 1);
        }
        """)
        let screen = Layer(name: "Screen", kind: .screen, properties: [
            .size: .size(Size2(width: 240, height: 240)), .fill: Stage.color("#FFFFFF"),
        ], children: [tinted])
        func tree(_ amount: Double) -> ResolvedLayer {
            var tree = ResolvedLayer(screen)
            let inputs: [String: [Value]] = ["amount": [.number(amount)]]
            tree.setShaderInputs([tinted.id: inputs], time: 0)
            return tree
        }
        let kept = Self.drawsWhatANewOneDoes([
            ("0", tree(0)), ("0 again", tree(0)), ("-0", tree(-0.0)), ("-0 again", tree(-0.0)), ("0 back", tree(0)),
            ("not a number", tree(.nan)), ("not a number again", tree(.nan)),
        ], waits: waits)
        // Drawn for 0, -0, 0 and the first that is not a number; left alone for the rest.
        #expect(kept.shaderDraws == 4 && kept.shaderSkips == 3)
    }

    /// Not part of a normal run. `FRAME_PERF=1` prints what a frame in which nothing changed
    /// costs the renderer, for every gallery example: the same tree drawn again and again,
    /// beside `FramePerformanceTests`, whose finger changes something in most frames.
    @Test func aFrameInWhichNothingChanged() {
        let environment = ProcessInfo.processInfo.environment
        guard environment["FRAME_PERF"] != nil else { return }
        let only = environment["FRAME_PERF_ONLY"].map { Set($0.split(separator: ",").map(String.init)) }
        let frames = 300
        var lines: [String] = []
        var total = 0.0
        for item in Gallery.items where only?.contains(item.id) ?? true {
            let document = item.make()
            let runtime = Runtime(document: document)
            let renderer = LayerRenderer()
            renderer.contentsScale = 2
            renderer.waitsForGPU = false
            let size = document.screen.value(.size).sizeValue
            renderer.rootLayer.bounds = CGRect(x: 0, y: 0, width: size.width, height: size.height)
            for _ in 0..<30 {
                runtime.tick(dt: 1.0 / 60)
                renderer.render(runtime.resolved)
            }
            let tree = runtime.resolved
            let start = CACurrentMediaTime()
            for _ in 0..<frames {
                renderer.render(tree)
                CATransaction.flush()
            }
            let each = (CACurrentMediaTime() - start) / Double(frames) * 1e6
            renderer.finishGPUWork()
            total += each
            lines.append("\(item.id)\tstill \(Int(each))")
        }
        print("FRAME_STILL render \(Int(total)) us\n" + lines.joined(separator: "\n"))
    }

    /// Not part of a normal run. `RENDER_DUMP=<folder>` writes the pictures of a session
    /// with every gallery example there; `RENDER_DUMP_AGAINST=<folder>` compares them, byte
    /// for byte, with those another run (another commit) wrote, and prints what differs.
    @Test func everyGalleryExampleAsItWasDrawnBefore() throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["RENDER_DUMP"] != nil || environment["RENDER_DUMP_AGAINST"] != nil else { return }
        let only = environment["RENDER_DUMP_ONLY"].map { Set($0.split(separator: ",").map(String.init)) }
        let out = environment["RENDER_DUMP"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        let against = environment["RENDER_DUMP_AGAINST"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        if let out { try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true) }
        var lines: [String] = []
        var pictures = 0, differing = 0
        for item in Gallery.items where only?.contains(item.id) ?? true {
            let package = item.package()
            let size = package.document.screen.value(.size).sizeValue
            let reps = ViewerSnapshot.bitmaps(of: package.document, assets: package.assets, steps: Self.session(size), limit: 60)
            for (index, rep) in reps.enumerated() {
                let name = "\(item.id)-\(index).raw"
                let data = Self.bytes(rep)
                pictures += 1
                if let out { try data.write(to: out.appendingPathComponent(name)) }
                guard let against else { continue }
                guard let old = try? Data(contentsOf: against.appendingPathComponent(name)) else {
                    lines.append("\(name)\tno picture to compare with")
                    differing += 1
                    continue
                }
                guard old != data else { continue }
                differing += 1
                guard old.count == data.count else {
                    lines.append("\(name)\tanother size: \(old.count) and \(data.count) bytes")
                    continue
                }
                var count = 0, most = 0
                for (a, b) in zip(old, data) where a != b {
                    count += 1
                    most = max(most, abs(Int(a) - Int(b)))
                }
                lines.append("\(name)\t\(count) bytes of \(data.count) differ, by \(most) at most")
            }
        }
        print("RENDER_DUMP \(pictures) pictures, \(differing) differ\n" + lines.joined(separator: "\n"))
    }
}
