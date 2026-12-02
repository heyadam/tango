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
                var pixel = [Int(c[0]), Int(c[1]), Int(c[2]), 255]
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
}
