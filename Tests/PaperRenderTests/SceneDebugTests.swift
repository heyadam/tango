import Foundation
import IOSurface
import MetalFX
import PaperModel
import Testing
@testable import PaperRender

@Suite struct SceneDebugTests {
    private let size = CGSize(width: 160, height: 120)

    private func pixel(_ surface: SceneSurface) throws -> SIMD3<UInt8> {
        let image = try #require(surface.display.contents as? IOSurface)
        try #require(image.lock(options: .readOnly, seed: nil) == 0)
        defer { image.unlock(options: .readOnly, seed: nil) }
        let center = image.baseAddress.advanced(by: (image.height / 2) * image.bytesPerRow + (image.width / 2) * 4)
        let bgra = center.loadUnaligned(as: SIMD4<UInt8>.self)
        return SIMD3(bgra.z, bgra.y, bgra.x)
    }

    @Test func debugMaterialsBypassGradingAndDoNotBecomeTheNextStill() throws {
        let rendering = try #require(SceneRendering.shared)
        let surface = SceneSurface(rendering: rendering)
        let box = SceneObject(shape: .box, values: ["roughness": .number(0.25), "metalness": .number(0.8)])
        var scene = SceneUse(objects: [box], values: [
            "refineStill": .bool(true), "exposure": .number(0), "cameraPitch": .number(0),
            "backdrop": .bool(true), "rayTracing": .bool(false),
        ])
        func draw(_ mode: SceneDebugMode) throws -> SIMD3<UInt8> {
            surface.draw(scene, size: size, scale: 1, refine: true, debugMode: mode)
            #expect(surface.debugUnavailableReason == nil)
            return try pixel(surface)
        }
        let rough = try draw(.roughness)
        #expect(rough == SIMD3(repeating: 64))
        #expect(!surface.needsRefinement)
        #expect(try draw(.metalness) == SIMD3(repeating: 204))
        let normal = try draw(.normals)
        #expect((127...128).contains(normal.x))
        #expect((127...128).contains(normal.y))
        #expect(normal.z == 255)
        #expect(try draw(.normal) == .zero)
        #expect(surface.needsRefinement)
        scene.objects[0].values["metalness"] = .number(0)
        #expect(try draw(.metalness) == .zero)
    }

    @Test func overdrawAddsOccludedLayersAndRestoresDepthTesting() throws {
        let surface = SceneSurface(rendering: try #require(SceneRendering.shared))
        var scene = SceneUse(objects: [SceneObject(shape: .box)], values: [
            "cameraPitch": .number(0), "cameraYaw": .number(0), "rayTracing": .bool(false),
        ])
        surface.draw(scene, size: size, scale: 1)
        let original = try pixel(surface)
        surface.draw(scene, size: size, scale: 1, debugMode: .overdraw)
        #expect(surface.debugUnavailableReason == nil)
        let two = try pixel(surface) // Front and back, with no depth rejection.
        #expect(two.y > two.x && two.y > two.z)
        for _ in 0..<3 { scene.objects.append(SceneObject(shape: .box)) }
        surface.draw(scene, size: size, scale: 1, debugMode: .overdraw)
        let eight = try pixel(surface)
        #expect(eight.x == 255 && eight.y < 30 && eight.z < 30)
        scene.objects.removeLast(3)
        surface.draw(scene, size: size, scale: 1)
        #expect(try pixel(surface) == original)
    }

    @Test func rayDensityDistinguishesUnavailableFromZeroAndAMissedReflection() throws {
        let rendering = try #require(SceneRendering.shared)
        let surface = SceneSurface(rendering: rendering)
        let box = SceneObject(shape: .box, values: ["roughness": .number(0.8)])
        var scene = SceneUse(objects: [box], values: [
            "cameraPitch": .number(0), "cameraYaw": .number(0),
            "rayQuality": .text("Reflections"), "rayTracing": .bool(false),
        ])
        surface.draw(scene, size: size, scale: 1, debugMode: .rayDensity)
        #expect(surface.debugUnavailableReason != nil)
        scene.values["rayTracing"] = .bool(true)
        surface.draw(scene, size: size, scale: 1, debugMode: .rayDensity)
        guard rendering.traced != nil else {
            #expect(surface.debugUnavailableReason != nil)
            return
        }
        #expect(surface.debugUnavailableReason == nil)
        #expect(try pixel(surface) == .zero)
        scene.objects[0].values["roughness"] = .number(0.1)
        surface.draw(scene, size: size, scale: 1, debugMode: .rayDensity)
        let one = try pixel(surface)
        #expect(one.x == 0 && (127...128).contains(one.y) && one.z == 255)
        scene.values["rayQuality"] = .text("Full")
        surface.draw(scene, size: size, scale: 1, debugMode: .rayDensity)
        let many = try pixel(surface)
        #expect(many.x > one.x && many.z < one.z)
    }

    @Test func cloudsUseTheSameSolidDepthAsTheInspector() throws {
        let surface = SceneSurface(rendering: try #require(SceneRendering.shared))
        var scene = SceneUse(objects: [SceneObject(shape: .box)], values: ["rayTracing": .bool(false)])
        surface.draw(scene, size: size, scale: 1, debugMode: .depth)
        #expect(surface.madeOnDemand.solidDepth)
        let solid = try pixel(surface)
        #expect(solid.x > 128)
        scene.objects.append(SceneObject(shape: .cloud, values: ["z": .number(1.2)]))
        surface.draw(scene, size: size, scale: 1, debugMode: .depth)
        #expect(try pixel(surface) == solid)
        scene.objects.removeFirst()
        surface.draw(scene, size: size, scale: 1, debugMode: .depth)
        #expect(surface.debugUnavailableReason != nil)
        surface.draw(scene, size: size, scale: 1)
        #expect(surface.debugUnavailableReason == nil)
        #expect(!surface.madeOnDemand.solidDepth)
    }

    @Test func aPeakOccludesTheCloudBehindItAcrossModeAndSizeChanges() throws {
        let surface = SceneSurface(rendering: try #require(SceneRendering.shared))
        let peak = SceneObject(shape: .cone, values: ["color": .color(.black)])
        let cloud = SceneObject(shape: .cloud, values: [
            "z": .number(-1.25), "scaleX": .number(3), "scaleY": .number(2),
            "coverage": .number(0.9), "density": .number(4), "color": .color(.white),
        ])
        var scene = SceneUse(objects: [peak], values: [
            "cameraPitch": .number(0), "cameraYaw": .number(0), "rayTracing": .bool(false),
            "bloom": .number(0), "shadowSpan": .number(0),
        ])
        surface.draw(scene, size: size, scale: 1)
        let bare = try pixel(surface)
        scene.objects = [cloud]
        surface.draw(scene, size: size, scale: 1)
        #expect(try pixel(surface) != bare)
        scene.objects = [peak, cloud]
        for i in 0..<8 {
            let changed = CGSize(width: 128 + i, height: 100)
            surface.draw(scene, size: changed, scale: 1, debugMode: .depth)
            #expect(surface.debugUnavailableReason == nil)
            surface.draw(scene, size: size, scale: 1)
            #expect(try pixel(surface) == bare)
        }
    }

    @Test func directionalVisibilityAndMirrorAreSeparateFromTheNormalImage() throws {
        let rendering = try #require(SceneRendering.shared)
        let surface = SceneSurface(rendering: rendering)
        let sphere = SceneObject(shape: .sphere, values: [
            "color": .color(.white), "metalness": .number(1), "roughness": .number(0.1),
        ])
        var scene = SceneUse(objects: [sphere], values: [
            "environmentIntensity": .number(0), "shadowSpan": .number(0), "rayTracing": .bool(false),
        ])
        surface.draw(scene, size: size, scale: 1, debugMode: .reflections)
        #expect(try pixel(surface) == .zero)
        surface.draw(scene, size: size, scale: 1, debugMode: .shadows)
        #expect(surface.debugUnavailableReason != nil)
        scene.values["shadowSpan"] = .number(6)
        scene.values["rayTracing"] = .bool(true)
        scene.values["environmentIntensity"] = .number(1)
        surface.draw(scene, size: size, scale: 1, debugMode: .shadows)
        #expect(surface.debugUnavailableReason == nil)
        #expect(try pixel(surface) == SIMD3(repeating: 255))
        surface.draw(scene, size: size, scale: 1, debugMode: .reflections)
        #expect(surface.debugUnavailableReason == nil)
        #expect(try pixel(surface) != .zero)
    }

    @Test func temporalViewsInspectTheRealMaskWithoutFeedingColorsBack() throws {
        let rendering = try #require(SceneRendering.shared)
        let surface = SceneSurface(rendering: rendering)
        var scene = SceneUse(objects: [SceneObject(shape: .box)], values: [
            "backdrop": .bool(true), "temporal": .text("MetalFX Performance"),
            "rayTracing": .bool(false), "exposure": .number(0),
        ])
        surface.draw(scene, size: size, scale: 1, debugMode: .motion)
        #expect(surface.debugUnavailableReason != nil)
        guard MTLFXTemporalScalerDescriptor.supportsDevice(rendering.compiler.device) else { return }
        func draw(_ mode: SceneDebugMode) throws -> SIMD3<UInt8> {
            surface.draw(scene, size: size, scale: 1, synchronous: false, temporal: true, debugMode: mode)
            surface.settle()
            #expect(surface.debugUnavailableReason == nil)
            return try pixel(surface)
        }
        _ = try draw(.motion)
        scene.values["cameraYaw"] = .number(1)
        let motion = try draw(.motion)
        #expect(abs(Int(motion.x) - 128) > 2)
        scene.objects.removeAll()
        #expect(try draw(.history) == SIMD3(repeating: 255))
        #expect(try draw(.normal) == .zero)
        weak var previous = surface.preview
        surface.draw(scene, size: size, scale: 1)
        #expect(previous == nil)
        #expect(surface.preview == nil)
        #expect(!surface.madeOnDemand.solidDepth)
    }
}
