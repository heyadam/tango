import AppKit
import Foundation
import PaperEngine
import PaperHost
import PaperModel
import PaperRender
import Testing
@testable import PaperEditor

/// A material's maps on scene objects: color, bumps, and roughness and metal, from a
/// picture asset or a Poly Haven texture; each map giving way to what is set on the object.
@Suite struct SceneTextureTests {
    /// A PNG whose pixel at (x, y), from the top left, is `color(x, y)` (0 to 255).
    static func png(_ width: Int, _ height: Int, _ color: (Int, Int) -> [UInt8]) -> Data {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: width * 4, bitsPerPixel: 32
        )!
        for y in 0..<height {
            for x in 0..<width {
                let c = color(x, y)
                var pixel = [Int(c[0]), Int(c[1]), Int(c[2]), c.count == 4 ? Int(c[3]) : 255]
                rep.setPixel(&pixel, atX: x, y: y)
            }
        }
        return rep.representation(using: .png, properties: [:])!
    }

    /// A box face on to the camera, lit from straight ahead and a little above.
    static func card(_ values: [String: Value], scene: [String: Value] = [:]) -> PaperModel.Document {
        var own: [String: Value] = ["scaleX": .number(1.3), "scaleY": .number(1.3), "scaleZ": .number(0.1), "roughness": .number(1), "color": .color(.white)]
        own.merge(values) { $1 }
        var all: [String: Value] = ["rayTracing": .bool(false), "lightPitch": .number(0), "lightYaw": .number(0), "environment": .text("Night")]
        all.merge(scene) { $1 }
        return SceneViewTests.document([SceneObject(id: "card", name: "Card", shape: .box, values: own)], values: all)
    }

    /// Red above, blue below; the top left quarter green.
    static let redOverBlue = png(8, 8) { x, y in y < 4 ? (x < 4 ? [0, 255, 0] : [255, 0, 0]) : [0, 0, 255] }

    @Test func aCutoutAndAMaskControlDifferentPartsOfAScatter() throws {
        let assets = [
            "white.png": Self.png(8, 8) { _, _ in [255, 255, 255] },
            "black.png": Self.png(8, 8) { _, _ in [0, 0, 0] },
            "card.png": Self.png(32, 32) { x, _ in x < 16 ? [255, 0, 0] : [0, 0, 0, 0] },
        ]
        func sample(_ mask: String, _ x: Float, _ y: Float) throws -> [Int] {
            let object = SceneObject(shape: .particles, values: [
                "placement": .text("Billboard"), "particle": .text("Plane"), "count": .number(1),
                "spreadX": .number(0), "spreadZ": .number(0), "size": .number(0.6), "sizeRange": .number(0),
                "y": .number(-0.7), "relief": .number(0.6), "heightMap": .text("white.png"),
                "scatterMask": .text(mask), "texture": .text("card.png"), "alphaCutoff": .number(0.5),
            ])
            let doc = SceneViewTests.document([object], values: ["rayTracing": .bool(false)])
            let image = ViewerSnapshot.bitmap(of: doc, assets: assets)
            return try SceneViewTests.color(image, at: SIMD3(x, y, 0), in: doc)
        }
        #expect(SceneViewTests.isMostly(0, try sample("white.png", -0.16, 0.24)))
        #expect(try sample("white.png", 0.16, 0.24) == SceneViewTests.white)
        #expect(try sample("black.png", -0.16, 0.24) == SceneViewTests.white)
        #expect(try sample("white.png", -0.16, -0.35) == SceneViewTests.white)
    }

    @Test func aHeightMapRaisesAPlaneAndDirectionalShadowsWorkWithoutRays() throws {
        let surface = SceneObject(shape: .plane, values: [
            "heightMap": .text("up.png"), "relief": .number(0.52), "color": .color(SceneViewTests.red),
        ])
        let doc = SceneViewTests.document([surface], values: ["cameraPitch": .number(20), "rayTracing": .bool(false)])
        let image = ViewerSnapshot.bitmap(of: doc, assets: ["up.png": Self.png(8, 8) { _, _ in [255, 255, 255] }])
        #expect(SceneViewTests.isMostly(0, try SceneViewTests.color(image, at: SIMD3(0, 0.52, 0), in: doc)))
        #expect(try SceneViewTests.color(image, at: .zero, in: doc) == SceneViewTests.white)
        var shade = SceneViewTests.ballOverFloor(rays: false)
        shade.screen.children[0].scene?.values["shadowSpan"] = .number(4)
        let picture = ViewerSnapshot.bitmap(of: shade)
        let under = try SceneViewTests.color(picture, at: SIMD3(0.6, -0.5, 0.15), in: shade)
        let open = try SceneViewTests.color(picture, at: SIMD3(-0.6, -0.5, 0.15), in: shade)
        #expect(under[0] + 20 < open[0])
    }

    @Test func aPictureAssetCoversAThingTheRightWayUpAndRepeats() throws {
        try #require(LayerRenderer.drawsScenes)
        let document = Self.card(["texture": .text("paint.png")])
        let picture = ViewerSnapshot.bitmap(of: document, assets: ["paint.png": Self.redOverBlue])
        SceneViewTests.keep(picture, "texture-card")
        #expect(SceneViewTests.isMostly(0, try SceneViewTests.color(picture, at: SIMD3(0.3, 0.3, 0.06), in: document)))
        #expect(SceneViewTests.isMostly(1, try SceneViewTests.color(picture, at: SIMD3(-0.3, 0.3, 0.06), in: document)))
        #expect(SceneViewTests.isMostly(2, try SceneViewTests.color(picture, at: SIMD3(0, -0.3, 0.06), in: document)))
        // Twice over: the top of the lower half is red again.
        let twice = Self.card(["texture": .text("paint.png"), "textureScale": .number(2)])
        let repeated = ViewerSnapshot.bitmap(of: twice, assets: ["paint.png": Self.redOverBlue])
        #expect(SceneViewTests.isMostly(0, try SceneViewTests.color(repeated, at: SIMD3(0.45, -0.1, 0.06), in: twice)))
        #expect(SceneViewTests.isMostly(2, try SceneViewTests.color(repeated, at: SIMD3(0.45, 0.05, 0.06), in: twice)))
        // A stored color tints it rather than replacing it: the blue half under red is dark.
        let tinted = Self.card(["texture": .text("paint.png"), "color": .color(SceneViewTests.red)])
        let dark = try SceneViewTests.color(ViewerSnapshot.bitmap(of: tinted, assets: ["paint.png": Self.redOverBlue]), at: SIMD3(0, -0.3, 0.06), in: tinted)
        let red = try SceneViewTests.color(ViewerSnapshot.bitmap(of: tinted, assets: ["paint.png": Self.redOverBlue]), at: SIMD3(0.3, 0.3, 0.06), in: tinted)
        #expect(SceneViewTests.brightness(dark) + 60 < SceneViewTests.brightness(red), "\(dark) against \(red)")
    }

    /// The files a Poly Haven texture stands for, as the cache would hold them.
    static func polyHaven(_ name: PolyHaven.Name, color: Data? = nil, normal: Data? = nil, arm: Data? = nil) -> [String: Data] {
        var assets: [String: Data] = [:]
        assets[name.textureAssets.baseColor!] = color
        assets[name.textureAssets.normal!] = normal
        assets[name.textureAssets.arm!] = arm
        return assets
    }

    @Test func aNormalMapTurnsTheLightOnASurface() throws {
        try #require(LayerRenderer.drawsScenes)
        let name = try #require(PolyHaven.Name("polyhaven:bumps@1k"))
        // Lit from above: a face turned up (green, up the picture) is brighter than a flat
        // one, and one turned down darker.
        let scene: [String: Value] = ["lightPitch": .number(60)]
        func brightness(_ normal: [UInt8]) throws -> Int {
            let document = Self.card(["texture": .text(name.description), "roughness": .number(1)], scene: scene)
            let assets = Self.polyHaven(name, normal: Self.png(4, 4) { _, _ in normal })
            return SceneViewTests.brightness(try SceneViewTests.color(ViewerSnapshot.bitmap(of: document, assets: assets), at: SIMD3(0, 0, 0.06), in: document))
        }
        let flat = try brightness([128, 128, 255]), up = try brightness([128, 220, 200]), down = try brightness([128, 36, 200])
        #expect(up > flat + 20, "up \(up), flat \(flat)")
        #expect(down + 20 < flat, "down \(down), flat \(flat)")
    }

    @Test func aNormalMapTurnsTheLightSidewaysTheWayItsRedSays() throws {
        try #require(LayerRenderer.drawsScenes)
        let name = try #require(PolyHaven.Name("polyhaven:bumps@1k"))
        // The card's picture runs left to right as it is seen, so red (along it) turns a
        // face to the right. Lit from the right: turned right is brighter, left darker.
        let scene: [String: Value] = ["lightYaw": .number(60), "lightPitch": .number(0)]
        func brightness(_ normal: [UInt8]) throws -> Int {
            let document = Self.card(["texture": .text(name.description), "roughness": .number(1)], scene: scene)
            let assets = Self.polyHaven(name, normal: Self.png(4, 4) { _, _ in normal })
            return SceneViewTests.brightness(try SceneViewTests.color(ViewerSnapshot.bitmap(of: document, assets: assets), at: SIMD3(0, 0, 0.06), in: document))
        }
        let flat = try brightness([128, 128, 255]), right = try brightness([220, 128, 200]), left = try brightness([36, 128, 200])
        #expect(right > flat + 20, "right \(right), flat \(flat)")
        #expect(left + 20 < flat, "left \(left), flat \(flat)")
    }

    @Test func roughnessAndMetalComeFromTheMapUntilTheyAreSet() throws {
        try #require(LayerRenderer.drawsScenes)
        let name = try #require(PolyHaven.Name("polyhaven:chrome@1k"))
        let sky = SceneEnvironmentTests.redOverBlue
        // Smooth metal by its map (green 0, blue 255), white by its color map.
        let assets = Self.polyHaven(name, color: Self.png(2, 2) { _, _ in [255, 255, 255] }, arm: Self.png(2, 2) { _, _ in [255, 0, 255] })
            .merging(["sky.hdr": sky]) { $1 }
        func ball(_ values: [String: Value]) -> PaperModel.Document {
            var own: [String: Value] = ["texture": .text(name.description), "scale": .number(1.4)]
            own.merge(values) { $1 }
            return SceneEnvironmentTests.scene([SceneObject(id: "b", shape: .sphere, values: own)], ["rayTracing": .bool(false)])
        }
        let chrome = ball([:])
        let picture = ViewerSnapshot.bitmap(of: chrome, assets: assets)
        SceneViewTests.keep(picture, "texture-arm")
        let top = try SceneViewTests.color(picture, at: SIMD3(0, 0.45, 0.4), in: chrome)
        #expect(SceneViewTests.isMostly(0, top), "\(top)")
        #expect(SceneViewTests.isMostly(2, try SceneViewTests.color(picture, at: SIMD3(0, -0.45, 0.4), in: chrome)))
        // Roughness set on the object wins over the map: the mirror blurs the two together.
        let rough = ball(["roughness": .number(1)])
        let blurred = try SceneViewTests.color(ViewerSnapshot.bitmap(of: rough, assets: assets), at: SIMD3(0, 0.45, 0.4), in: rough)
        #expect(blurred[2] > top[2] + 30, "\(blurred) against \(top)")
        // And metalness set to none: a white dielectric, not a red mirror.
        let plastic = ball(["metalness": .number(0)])
        let white = try SceneViewTests.color(ViewerSnapshot.bitmap(of: plastic, assets: assets), at: SIMD3(0, 0.45, 0.4), in: plastic)
        #expect(!SceneViewTests.isMostly(0, white) || white[2] > top[2] + 30, "\(white)")
    }

    @Test func aTextureThatIsNotThereLeavesTheObjectsOwnColor() throws {
        try #require(LayerRenderer.drawsScenes)
        let plain = Self.card(["color": .color(SceneViewTests.red)])
        let expected = try SceneViewTests.color(ViewerSnapshot.bitmap(of: plain), at: SIMD3(0, 0, 0.06), in: plain)
        for name in ["missing.png", "polyhaven:nowhere@1k"] {
            let document = Self.card(["color": .color(SceneViewTests.red), "texture": .text(name)])
            #expect(try SceneViewTests.color(ViewerSnapshot.bitmap(of: document), at: SIMD3(0, 0, 0.06), in: document) == expected, "\(name)")
        }
    }

    @Test func localDataMapsAreLinearAndNormalStrengthCanFlattenThem() throws {
        let assets = [
            "bump.png": Self.png(4, 4) { _, _ in [128, 220, 200] },
            "arm.png": Self.png(4, 4) { _, _ in [0, 255, 0] },
        ]
        func light(_ strength: Double, arm: String = "", sun: Double = 3) throws -> Int {
            let doc = Self.card([
                "normalMap": .text("bump.png"), "normalStrength": .number(strength), "armMap": .text(arm),
            ], scene: ["lightPitch": .number(60), "lightIntensity": .number(sun), "environment": .text("Studio")])
            return SceneViewTests.brightness(try SceneViewTests.color(ViewerSnapshot.bitmap(of: doc, assets: assets), at: .zero, in: doc))
        }
        #expect(try light(1) > light(0) + 15)
        #expect(try light(0, sun: 0) > light(0, arm: "arm.png", sun: 0) + 60)
    }

    @Test func anEmissionMapMovesWithTheUVsAndFogRespectsItsStartDistance() throws {
        func sample(_ offset: Double, start: Double) throws -> [Int] {
            let doc = Self.card([
                "emissionMap": .text("glow.png"), "emission": .number(1), "lightSpill": .number(0),
                "textureOffsetX": .number(offset), "textureScaleY": .number(2),
            ], scene: [
                "environmentIntensity": .number(0), "lightIntensity": .number(0),
                "fogDensity": .number(8), "fogColor": .color(SceneViewTests.blue), "fogStart": .number(start),
            ])
            let bitmap = ViewerSnapshot.bitmap(of: doc, assets: ["glow.png": Self.redOverBlue])
            return try SceneViewTests.color(bitmap, at: SIMD3(-0.32, -0.13, 0.05), in: doc)
        }
        #expect(SceneViewTests.isMostly(1, try sample(0, start: 4)))
        #expect(SceneViewTests.isMostly(0, try sample(0.5, start: 4)))
        #expect(SceneViewTests.isMostly(2, try sample(0.5, start: 1)))
    }

    @Test func focusTracksTheTargetOrBlursADistantEdge() throws {
        let split = Self.png(32, 32) { x, _ in x < 16 ? [0, 0, 0] : [255, 255, 255] }
        func sample(_ aperture: Double, _ focus: Double) throws -> Int {
            let doc = Self.card(["texture": .text("edge.png")], scene: [
                "aperture": .number(aperture), "focusDistance": .number(focus),
            ])
            let bitmap = ViewerSnapshot.bitmap(of: doc, assets: ["edge.png": split])
            return try SceneViewTests.color(bitmap, at: SIMD3(-0.055, 0, 0.05), in: doc)[0]
        }
        let sharp = try sample(0, 1)
        #expect(try abs(sample(0.5, 0) - sharp) < 5)
        #expect(try sample(0.5, 1) > sharp + 35)
    }

    @Test(.enabled("this GPU traces no rays") { await LayerRenderer.tracesRays }, arguments: ["Reflections", "Interactive", "Full"])
    func aMirrorReadsTheTextureAndEmissionAtTheHit(_ quality: String) throws {
        let mirror = SceneObject(id: "mirror", shape: .sphere, values: [
            "x": .number(-0.35), "scale": .number(0.7), "metalness": .number(1), "roughness": .number(0.05), "color": .color(.white),
        ])
        for key in ["texture", "emissionMap"] {
            let ball = SceneObject(id: "ball", shape: .sphere, values: [
                "x": .number(0.45), "scale": .number(0.6), key: .text("red.png"),
                "emission": .number(key == "texture" ? 0 : 8), "lightSpill": .number(0),
            ])
            let doc = SceneViewTests.document([mirror, ball], values: ["cameraDistance": .number(2.4), "rayQuality": .text(quality)])
            let picture = ViewerSnapshot.bitmap(of: doc, assets: ["red.png": Self.png(4, 4) { _, _ in [255, 0, 0] }])
            let seen = try SceneViewTests.color(picture, at: SIMD3(-0.07, 0, 0.21), in: doc)
            #expect(SceneViewTests.isMostly(0, seen), "\(key): \(seen)")
        }
    }
}
