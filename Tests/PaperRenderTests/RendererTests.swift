import CoreGraphics
import CoreText
import Foundation
import QuartzCore
import Testing
@testable import PaperEngine
import PaperModel
@testable import PaperRender

@Suite struct RendererTests {
    @Test func layersAreReusedAndReorderedInPlace() {
        let a = Layer(name: "A", kind: .view, properties: [.position: .point(Point2(x: 10, y: 20)), .size: .size(Size2(width: 30, height: 40))])
        let b = Layer(name: "B", kind: .ellipse)
        var screen = Layer(kind: .screen, children: [a, b])
        let renderer = LayerRenderer()
        renderer.render(ResolvedLayer(screen))
        let first = renderer.layer(for: a.id)!
        #expect(first.bounds.size == CGSize(width: 30, height: 40))
        #expect(first.position == CGPoint(x: 25, y: 40))
        #expect(renderer.layer(for: b.id) is CAShapeLayer)
        #expect(renderer.layer(for: screen.id)?.sublayers?.count == 2)

        screen.children = [b, a]
        renderer.render(ResolvedLayer(screen))
        #expect(renderer.layer(for: a.id) === first)
        #expect(renderer.layer(for: screen.id)?.sublayers?.last === first)

        screen.children = [b]
        renderer.render(ResolvedLayer(screen))
        #expect(renderer.layer(for: a.id) == nil)
    }

    @Test func malformedCloneReferencesUseNormalMissingImageHandling() {
        let renderer = LayerRenderer()
        let source = Layer(kind: .view)
        for name in ["clone:", "clone::\(source.id):0", "clone:\(source.id):-1"] {
            let image = Layer(kind: .image, properties: [.image: .text(name)])
            renderer.render(ResolvedLayer(Layer(kind: .screen, children: [source, image])))
            #expect(renderer.layer(for: image.id)?.backgroundColor != nil)
            #expect(renderer.layer(for: image.id)?.contents == nil)
        }
    }

    @Test func nonFinitePropertiesDoNotTrapOrPoisonCALayers() {
        let badValues: [Double] = [.nan, .infinity, -.infinity]
        for bad in badValues {
            let badColor = ColorValue(red: bad, green: bad, blue: bad, alpha: bad)
            let badPoint = Point2(x: bad, y: bad)
            let badSize = Size2(width: bad, height: bad)

            let view = Layer(name: "View", kind: .view, properties: [
                .position: .point(badPoint),
                .size: .size(badSize),
                .scale: .number(bad),
                .rotation: .number(bad),
                .opacity: .number(bad),
                .cornerRadius: .number(bad),
                .strokeWidth: .number(bad),
                .strokeColor: .color(badColor),
                .fill: .color(badColor),
                .shadowRadius: .number(bad),
                .shadowOffset: .point(badPoint),
                .shadowColor: .color(badColor),
                .backgroundBlur: .number(bad),
                .clips: .bool(true),
            ])
            let ellipse = Layer(name: "Ellipse", kind: .ellipse, properties: [
                .position: .point(badPoint),
                .size: .size(Size2(width: 40, height: 40)),
                .strokeWidth: .number(bad),
                .strokeColor: .color(badColor),
                .shadowRadius: .number(bad),
                .shadowOffset: .point(badPoint),
                .shadowColor: .color(badColor),
            ])
            let text = Layer(name: "Text", kind: .text, properties: [
                .text: .text("Hello"),
                .fontSize: .number(bad),
                .fontWeight: .number(bad),
                .textColor: .color(badColor),
            ])
            let field = Layer(name: "Field", kind: .textField, properties: [
                .size: .size(Size2(width: 120, height: 36)),
                .text: .text("Typing"),
                .fontSize: .number(bad),
                .fontWeight: .number(bad),
                .padding: .number(bad),
                .strokeWidth: .number(bad),
                .cornerRadius: .number(bad),
                .textColor: .color(badColor),
            ])
            let sfSymbol = Layer(name: "SF", kind: .symbol, properties: [
                .size: .size(Size2(width: 40, height: 40)),
                .symbol: .text("star.fill"),
                .fontWeight: .number(bad),
                .fill: .color(badColor),
            ])
            let lucide = Layer(name: "Lucide", kind: .symbol, properties: [
                .size: .size(Size2(width: 40, height: 40)),
                .symbol: .text("lucide:star"),
                .fontWeight: .number(bad),
                .fill: .color(badColor),
            ])
            let video = Layer(name: "Video", kind: .video, properties: [
                .size: .size(Size2(width: 80, height: 60)),
                .time: .number(bad),
                .playbackRate: .number(bad),
                .volume: .number(bad),
                .cornerRadius: .number(bad),
            ])
            let screen = Layer(kind: .screen, children: [view, ellipse, text, field, sfSymbol, lucide, video])

            let renderer = LayerRenderer()
            renderer.contentsScale = CGFloat(bad)
            renderer.setViewport(scale: CGFloat(bad), offset: CGPoint(x: bad, y: bad))
            var resolved = ResolvedLayer(screen)
            resolved.children[3].isEditing = true
            renderer.render(resolved)

            for child in screen.children {
                let calayer = renderer.layer(for: child.id)!
                #expect(calayer.bounds.width.isFinite && calayer.bounds.height.isFinite)
                #expect(calayer.position.x.isFinite && calayer.position.y.isFinite)
                #expect(calayer.opacity.isFinite)
                #expect(calayer.cornerRadius.isFinite)
                #expect(calayer.borderWidth.isFinite)
                #expect(calayer.shadowRadius.isFinite)
                #expect(calayer.shadowOpacity.isFinite)
                #expect(calayer.shadowOffset.width.isFinite && calayer.shadowOffset.height.isFinite)
                #expect(calayer.contentsScale.isFinite && calayer.contentsScale > 0)
            }
            if let textLayer = renderer.layer(for: text.id) as? CATextLayer {
                #expect(textLayer.fontSize.isFinite && textLayer.fontSize >= 1)
            }
            if let shapeLayer = renderer.layer(for: ellipse.id) as? CAShapeLayer {
                #expect(shapeLayer.lineWidth.isFinite && shapeLayer.lineWidth >= 0)
            }
        }
    }

    @Test func farFontSizesAndShadowsAreCapped() {
        for far in [1e300, Double.greatestFiniteMagnitude] {
            let text = Layer(name: "Text", kind: .text, properties: [.text: .text("Hi"), .fontSize: .number(far)])
            let field = Layer(name: "Field", kind: .textField, properties: [
                .size: .size(Size2(width: 120, height: 36)), .text: .text("Typing"), .fontSize: .number(far),
            ])
            let view = Layer(name: "View", kind: .view, properties: [
                .size: .size(Size2(width: 40, height: 40)), .shadowRadius: .number(far), .shadowColor: .color(.black),
                .clips: .bool(true),
            ])
            let screen = Layer(kind: .screen, children: [text, field, view])
            let renderer = LayerRenderer()
            renderer.render(ResolvedLayer(screen))
            let label = renderer.layer(for: text.id) as? CATextLayer
            #expect(label.map { FontBook.sizes.contains(Double($0.fontSize)) } ?? false)
            let shadowed = renderer.layer(for: view.id)
            #expect(shadowed.map { $0.shadowRadius > 0 && Double($0.shadowRadius) <= LayerRenderer.maxShadowRadius } ?? false)
        }
        #expect(CTFontGetSize(FontBook.font(family: "", size: 1e300, weight: 400)) == 2000)
        #expect(CTFontGetSize(FontBook.font(family: "", size: .nan, weight: 400)) == 17)
        #expect(CTFontGetSize(FontBook.font(family: "", size: -5, weight: 400)) == 1)
    }

    @Test func aVideoPlaysNoFasterThanSixteenTimesEitherWay() {
        let player = VideoPlayer(url: URL(fileURLWithPath: "/nonexistent/clip.mov"))
        defer { player.stop() }
        for (asked, played) in [(1e300, 16.0), (-Double.greatestFiniteMagnitude, -16), (2, 2), (.nan, 0), (.infinity, 0)] {
            player.follow(time: 0, playing: true, rate: asked, muted: true, volume: 1)
            #expect(player.rate == played, "rate \(asked)")
        }
    }

    @Test func drawingRasterizerGuardsNonFiniteTransformsAndInvalidDashes() {
        let style = DrawCommand.Style(paint: .color(.black), alpha: 1, shadow: nil)
        let badDashes: [[Double]] = [
            [.nan, 2],
            [.infinity, 2],
            [-3, 4],
            [0, 0],
        ]
        var commands: [DrawCommand] = [
            .translate(.nan, 10),
            .translate(10, .infinity),
            .rotate(.nan),
            .scale(.infinity, 1),
            .scale(1e200, 1e200),
            .scale(1e200, 1e200), // concatenating overflow must be ignored
            .beginPath,
            .rect(5, 5, 20, 20),
        ]
        for dash in badDashes {
            commands.append(.stroke(style, DrawCommand.Line(width: 2, cap: "butt", join: "miter", dash: dash)))
            commands.append(.strokeRect(5, 5, 20, 20, style, DrawCommand.Line(width: 2, cap: "butt", join: "miter", dash: dash)))
        }
        // Zero-determinant scale (grown == 0) must not crash stroke or clip/fill.
        commands.append(contentsOf: [
            .save,
            .scale(0, 0),
            .stroke(style, DrawCommand.Line(width: 2, cap: "round", join: "round", dash: [4, 2])),
            .fill(style),
            .restore,
            // Non-finite line width and roundRect radius.
            .beginPath,
            .roundRect(2, 2, 16, 16, radius: .nan),
            .stroke(style, DrawCommand.Line(width: .nan, cap: "butt", join: "miter", dash: [])),
            .stroke(style, DrawCommand.Line(width: .infinity, cap: "butt", join: "miter", dash: [])),
            .fill(style),
        ])

        let drawing = Drawing(commands: commands, stamp: 1)
        let image = DrawingRasterizer.image(drawing, size: CGSize(width: 40, height: 40), scale: 1) { _ in nil }
        #expect(image != nil)
        #expect(DrawingRasterizer.image(drawing, size: CGSize(width: -10, height: -10), scale: -1) { _ in nil } == nil)
        #expect(DrawingRasterizer.image(drawing, size: CGSize(width: CGFloat.nan, height: 20), scale: 2) { _ in nil } == nil)
    }

    @Test func kindChangesCleanUpVideoDrawingAndBackdropResources() {
        let id = LayerID()
        let url = URL(fileURLWithPath: "/nonexistent/sample.mov")
        let renderer = LayerRenderer()
        renderer.playsVideo = true
        renderer.videoURL = { _ in url }

        // 1. Video -> View must stop VideoPlayer and remove videos[key].
        let videoLayer = Layer(id: id, name: "Item", kind: .video, properties: [
            .size: .size(Size2(width: 100, height: 80)),
            .video: .text("sample.mov"),
        ])
        renderer.render(ResolvedLayer(Layer(kind: .screen, children: [videoLayer])))
        let player = renderer.videoPlayer(for: id)
        #expect(player != nil)
        #expect(renderer.hasVideoEntry(for: id))

        var viewWithDrawingAndBlur = ResolvedLayer(Layer(id: id, name: "Item", kind: .view, properties: [
            .size: .size(Size2(width: 100, height: 80)),
            .backgroundBlur: .number(12),
        ]))
        let drawing = Drawing(commands: [.fillRect(0, 0, 50, 50, DrawCommand.Style(paint: .color(.black), alpha: 1, shadow: nil))], stamp: 42)
        viewWithDrawingAndBlur.drawing = drawing
        var screenResolved = ResolvedLayer(Layer(kind: .screen))
        screenResolved.children = [viewWithDrawingAndBlur]
        renderer.render(screenResolved)

        #expect(player?.isStopped == true)
        #expect(!renderer.hasVideoEntry(for: id))
        #expect(renderer.hasDrawingEntry(for: id))
        #expect(renderer.hasBackdropEntry(for: id))

        // 2. View -> Camera must clear drawings[key] and backdrops[key].
        let cameraLayer = Layer(id: id, name: "Item", kind: .camera, properties: [
            .size: .size(Size2(width: 100, height: 80)),
        ])
        renderer.render(ResolvedLayer(Layer(kind: .screen, children: [cameraLayer])))
        #expect(!renderer.hasDrawingEntry(for: id))
        #expect(!renderer.hasBackdropEntry(for: id))
    }

    @Test func videoPlayerDeallocationStopsAndInvalidatesTimer() {
        let url = URL(fileURLWithPath: "/nonexistent/clip.mov")
        weak var weakPlayer: VideoPlayer?
        weak var weakTimer: Timer?
        var callbackCount = 0

        do {
            let player = VideoPlayer(url: url)
            weakPlayer = player
            player.onFailure = { callbackCount += 1 }
            player.onDuration = { _ in callbackCount += 1 }
            player.showSoon()
            weakTimer = player.activePollTimer
            #expect(weakTimer?.isValid == true)
        }

        // isolated deinit on MainActor runs synchronously when last strong reference drops.
        #expect(weakPlayer == nil)
        #expect(weakTimer == nil || weakTimer?.isValid == false)

        // Also verify stop() prevents showSoon() from scheduling new timers.
        let stoppedPlayer = VideoPlayer(url: url)
        stoppedPlayer.showSoon()
        let timer = stoppedPlayer.activePollTimer
        #expect(timer?.isValid == true)
        stoppedPlayer.stop()
        #expect(stoppedPlayer.isStopped)
        #expect(timer?.isValid == false)
        stoppedPlayer.showSoon()
        #expect(stoppedPlayer.activePollTimer == nil)
        #expect(callbackCount == 0)
    }

    @Test func layerRendererDeinitStopsActiveVideoPlayers() {
        let id = LayerID()
        let url = URL(fileURLWithPath: "/nonexistent/deinit-clip.mov")
        var retainedPlayer: VideoPlayer?
        weak var weakTimer: Timer?

        do {
            let renderer = LayerRenderer()
            renderer.playsVideo = true
            renderer.videoURL = { _ in url }
            let videoLayer = Layer(id: id, name: "Clip", kind: .video, properties: [
                .size: .size(Size2(width: 100, height: 80)),
                .video: .text("deinit-clip.mov"),
            ])
            renderer.render(ResolvedLayer(Layer(kind: .screen, children: [videoLayer])))
            retainedPlayer = renderer.videoPlayer(for: id)
            retainedPlayer?.showSoon()
            weakTimer = retainedPlayer?.activePollTimer
            #expect(retainedPlayer != nil)
            #expect(retainedPlayer?.isStopped == false)
            #expect(weakTimer?.isValid == true)
        }

        #expect(retainedPlayer?.isStopped == true)
        #expect(weakTimer == nil || weakTimer?.isValid == false)
    }

    @Test func iconAndSymbolImagesAreCappedInPixelsNotPoints() {
        let renderer = LayerRenderer()
        // Simulate heavily zoomed Canvas (16x scale on a 1000pt symbol -> would be 16000px uncapped).
        renderer.contentsScale = 16
        let sf = Layer(name: "SF", kind: .symbol, properties: [
            .size: .size(Size2(width: 1000, height: 1000)),
            .symbol: .text("star.fill"),
            .fill: .color(.black),
        ])
        let lucide = Layer(name: "Lucide", kind: .symbol, properties: [
            .size: .size(Size2(width: 1000, height: 500)),
            .symbol: .text("lucide:star"),
            .fill: .color(.black),
        ])
        renderer.render(ResolvedLayer(Layer(kind: .screen, children: [sf, lucide])))

        if let sfImage = renderer.layer(for: sf.id)?.contents as! CGImage? {
            #expect(sfImage.width <= LayerRenderer.maxIconPixels)
            #expect(sfImage.height <= LayerRenderer.maxIconPixels)
        } else {
            Issue.record("Expected SF symbol image to render with pixel cap")
        }
        if let lucideImage = renderer.layer(for: lucide.id)?.contents as! CGImage? {
            #expect(lucideImage.width <= LayerRenderer.maxIconPixels)
            #expect(lucideImage.height <= LayerRenderer.maxIconPixels)
        } else {
            Issue.record("Expected Lucide icon image to render with pixel cap")
        }
    }
}

@MainActor
@Suite struct ShaderUniformTests {
    /// A whole number past 32 bits once stopped the app as it went into an `int` uniform.
    @Test(arguments: [1e15, -1e15, 3e9, -3e9, Double.nan, Double.infinity])
    func anIntUniformTakesAnyNumber(number: Double) {
        var bytes = [UInt8](repeating: 0, count: 8)
        ShaderSurface.write(.number(number), as: .int, into: &bytes, at: 0)
        let read = bytes.withUnsafeBytes { $0.load(as: Int32.self) }
        if number.isFinite {
            #expect(read == (number > 0 ? Int32.max : Int32.min))
        } else {
            #expect(read == 0)
        }
    }
}
