import CoreGraphics
import Foundation
import Metal
import QuartzCore
import Testing
import simd
@testable import PaperRender

@Suite struct PhoneFrameTests {
    @Test func theBuiltLibraryHasEveryPhoneFrameShaderAndPipelinesBuild() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let library = try SceneRendering.library(device: device)
        let missing = PhoneFrameRendering.functions.filter { !library.functionNames.contains($0) }
        #expect(missing.isEmpty, "not in default.metallib: \(missing)")

        let compiler = try #require(ShaderCompiler.shared)
        let rendering = try #require(PhoneFrameRendering(compiler: compiler))
        #expect(rendering.chassis.indexCount > 0)
        #expect(rendering.dynamicIsland.indexCount > 0)
    }

    @Test func iPhone18ProMeshIsSoundAndMatchesPhysicalDimensions() throws {
        let mesh = PhoneFrameMesh.iPhone18Pro
        #expect(mesh.chassis.isSound)
        #expect(mesh.dynamicIsland.isSound)
        #expect(mesh.glassSheen.isSound)

        let bounds = try #require(mesh.chassis.bounds)
        let expectedHalfX = Float(PhoneFrameMetrics.bodyWidth * 0.5 + PhoneFrameMetrics.buttonProtrusion)
        let expectedHalfY = Float(PhoneFrameMetrics.bodyHeight * 0.5)
        #expect(abs(bounds.high.x - expectedHalfX) < 1.0)
        #expect(abs(bounds.low.x + expectedHalfX) < 1.0)
        #expect(abs(bounds.high.y - expectedHalfY) < 1.0)
        #expect(abs(bounds.low.y + expectedHalfY) < 1.0)
        // Front lip around +1.35, rear camera lenses extending behind -49.
        #expect(bounds.high.z > 0.5 && bounds.high.z < 3.0)
        #expect(bounds.low.z < Float(PhoneFrameMetrics.rearGlassZ - 12.0))
    }

    /// Positive pitch brings the top toward the viewer, as a phone's positive pitch does
    /// (`PlayerDevice.motionAngles`): nearer, the top edge of the screen is drawn wider.
    @Test func positivePitchBringsTheTopTowardTheViewer() {
        let stage = CGSize(width: 420, height: 840)
        let hw = Float(PhoneFrameMetrics.screenWidth * 0.5)
        let hh = Float(PhoneFrameMetrics.screenHeight * 0.5)
        func width(at y: Float, pitch: Double) -> Float {
            let proj = PhoneFrameProjection(stageSize: stage, orientation: DeviceOrientation3D(pitch: pitch))
            let mvp = proj.metalViewProjection * proj.metalModelMatrix
            func x(_ corner: Float) -> Float {
                let clip = mvp * SIMD4(corner, y, 0, 1)
                return clip.x / clip.w
            }
            return x(hw) - x(-hw)
        }
        #expect(width(at: hh, pitch: 20) > width(at: -hh, pitch: 20))
        #expect(width(at: hh, pitch: -20) < width(at: -hh, pitch: -20))
    }

    @Test func metalProjectionMatchesCoreAnimationScreenTransform3DAtAnyAngle() {
        let stage = CGSize(width: 420, height: 840)
        let orientations: [DeviceOrientation3D] = [
            .identity,
            DeviceOrientation3D(pitch: 14, yaw: -26, roll: 0),
            DeviceOrientation3D(pitch: -22, yaw: 34, roll: 12),
            DeviceOrientation3D(pitch: 40, yaw: -55, roll: -18),
        ]
        let hw = Float(PhoneFrameMetrics.screenWidth * 0.5)
        let hh = Float(PhoneFrameMetrics.screenHeight * 0.5)
        let modelCorners: [(SIMD3<Float>, CGPoint)] = [
            (SIMD3(-hw, -hh, 0), CGPoint(x: 0, y: 0)),
            (SIMD3(hw, -hh, 0), CGPoint(x: 1, y: 0)),
            (SIMD3(hw, hh, 0), CGPoint(x: 1, y: 1)),
            (SIMD3(-hw, hh, 0), CGPoint(x: 0, y: 1)),
        ]

        for orientation in orientations {
            let proj = PhoneFrameProjection(stageSize: stage, orientation: orientation)
            #expect(proj.isFrontFacing)
            let mvp = proj.metalViewProjection * proj.metalModelMatrix
            let ca = proj.screenTransform3D
            let sf = proj.screenFrameInStage

            for (modelPt, uv) in modelCorners {
                // 1. Metal NDC -> stage coordinates
                let clip = mvp * SIMD4(modelPt, 1)
                let ndcX = clip.x / clip.w
                let ndcY = clip.y / clip.w
                let metalStage = CGPoint(
                    x: (CGFloat(ndcX) * 0.5 + 0.5) * stage.width,
                    y: (CGFloat(ndcY) * 0.5 + 0.5) * stage.height
                )

                // 2. Core Animation row-vector [u, v, 0, 1] * ca + sf.origin
                let u = uv.x * sf.width
                let v = uv.y * sf.height
                let xCA = u * ca.m11 + v * ca.m21 + ca.m41
                let yCA = u * ca.m12 + v * ca.m22 + ca.m42
                let wCA = u * ca.m14 + v * ca.m24 + ca.m44
                let caStage = CGPoint(
                    x: sf.minX + xCA / wCA,
                    y: sf.minY + yCA / wCA
                )

                #expect(abs(metalStage.x - caStage.x) < 1e-2, "X mismatch at \(orientation): \(metalStage) vs \(caStage)")
                #expect(abs(metalStage.y - caStage.y) < 1e-2, "Y mismatch at \(orientation): \(metalStage) vs \(caStage)")
            }
        }
    }

    @Test func rayPlaneUnprojectionRoundTripsAcrossTiltedScreenAndHidesWhenFlipped() throws {
        let stage = CGSize(width: 420, height: 840)
        let tilted = DeviceOrientation3D(pitch: -18, yaw: 28, roll: 10)
        let proj = PhoneFrameProjection(stageSize: stage, orientation: tilted)
        #expect(proj.isFrontFacing)

        let testPoints: [SIMD2<Float>] = [
            SIMD2(0, 0),
            SIMD2(-120, 260),
            SIMD2(140, -310),
            SIMD2(-90, -180),
        ]
        for pt in testPoints {
            let projected = proj.project(SIMD3(pt.x, pt.y, 0))
            let recovered = try #require(proj.unprojectToScreen(projected))
            // In the flat screen's points: the screen is laid out at its size straight on.
            let expectedX = CGFloat(pt.x) * proj.flatScale + proj.screenFrameInStage.width * 0.5
            let expectedY = CGFloat(pt.y) * proj.flatScale + proj.screenFrameInStage.height * 0.5
            #expect(abs(recovered.x - expectedX) < 1e-2)
            #expect(abs(recovered.y - expectedY) < 1e-2)
            #expect(proj.isInsideActiveScreen(recovered))
        }

        // Flipped to the back of the phone (> 90° yaw): screen is back-facing and unprojection returns nil.
        let backProj = PhoneFrameProjection(stageSize: stage, orientation: DeviceOrientation3D(pitch: 8, yaw: 155, roll: 0))
        #expect(!backProj.isFrontFacing)
        #expect(backProj.unprojectToScreen(CGPoint(x: stage.width * 0.5, y: stage.height * 0.5)) == nil)
    }

    @Test func phoneFrameSurfaceRendersNaturalAndBlackTitaniumDeterministically() throws {
        guard let surface = PhoneFrameSurface() else { return }
        let size = CGSize(width: 240, height: 480)

        let lightImg = try #require(surface.snapshotImage(size: size, scale: 2, orientation: .identity, finish: .naturalTitanium, showsDynamicIsland: true))
        let darkImg = try #require(surface.snapshotImage(size: size, scale: 2, orientation: .identity, finish: .blackTitanium, showsDynamicIsland: true))
        let lightAgain = try #require(surface.snapshotImage(size: size, scale: 2, orientation: .identity, finish: .naturalTitanium, showsDynamicIsland: true))

        // Identical inputs yield bit-identical renders.
        #expect(bytes(of: lightImg) == bytes(of: lightAgain))

        // Corner outside phone silhouette stays transparent (alpha == 0).
        let cornerAlpha = pixel(in: lightImg, x: 2, y: 2).a
        #expect(cornerAlpha == 0)

        // Titanium rail on the left edge is opaque, and Natural Titanium is brighter than Black Titanium.
        let proj = PhoneFrameProjection(stageSize: size, orientation: .identity)
        let railModelX = Float(-PhoneFrameMetrics.bodyWidth * 0.5 + 2.5)
        let railStage = proj.project(SIMD3(railModelX, 0, 0))
        let px = Int((railStage.x * 2).rounded())
        let py = Int(((size.height - railStage.y) * 2).rounded())
        let lightRail = pixel(in: lightImg, x: px, y: py)
        let darkRail = pixel(in: darkImg, x: px, y: py)
        #expect(lightRail.a == 255)
        #expect(darkRail.a == 255)
        let lightLum = Int(lightRail.r) + Int(lightRail.g) + Int(lightRail.b)
        let darkLum = Int(darkRail.r) + Int(darkRail.g) + Int(darkRail.b)
        #expect(lightLum > darkLum + 80)

        // Front overlay hides when Dynamic Island is off at straight-on 0° (skipping Pass 2 completely).
        surface.draw(size: size, scale: 2, orientation: .identity, finish: .blackTitanium, showsDynamicIsland: false)
        #expect(surface.frontLayer.isHidden)

        // Tilted 3/4 view and rear Pro camera plateau view both render cleanly.
        let tiltedImg = try #require(surface.snapshotImage(size: size, scale: 2, orientation: DeviceOrientation3D(pitch: 14, yaw: -28), finish: .naturalTitanium, showsDynamicIsland: true))
        let backImg = try #require(surface.snapshotImage(size: size, scale: 2, orientation: DeviceOrientation3D(pitch: 10, yaw: 165), finish: .naturalTitanium, showsDynamicIsland: true))
        #expect(pixel(in: tiltedImg, x: tiltedImg.width / 2, y: tiltedImg.height / 2).a == 255)
        #expect(pixel(in: backImg, x: backImg.width / 2, y: backImg.height / 2).a == 255)
        #expect(surface.frontLayer.isHidden)
    }

    @Test func thePhoneDoesNotJumpInSizeAsItSettlesStraight() {
        // A spring settling to 0° passes through tiny angles and then lands on 0° exactly: the
        // drawn size must arrive there smoothly, not snap larger on the last frame.
        let stage = CGSize(width: 420, height: 840)
        let straight = PhoneFrameProjection(stageSize: stage, orientation: .identity).scale
        for angle in [0.05, 0.01, 0.001] {
            let near = PhoneFrameProjection(stageSize: stage, orientation: DeviceOrientation3D(pitch: angle * 0.5, yaw: -angle)).scale
            #expect(abs(near - straight) / straight < 0.002, "\(near) at \(angle)° vs \(straight)")
        }
        // Turned well away it still shrinks to fit, and never grows past straight on.
        let turned = PhoneFrameProjection(stageSize: stage, orientation: DeviceOrientation3D(pitch: 30, yaw: 60)).scale
        #expect(turned < straight)
        #expect(PhoneFrameProjection(stageSize: stage, orientation: DeviceOrientation3D(pitch: 8, yaw: -16)).scale <= straight)
    }

    @Test func theSurfaceHoldsOnlyWhatItShowsAndLetsGo() throws {
        guard PhoneFrameSurface.isAvailable else { return }
        let surface = try #require(PhoneFrameSurface())
        let size = CGSize(width: 240, height: 480)
        // Straight on with no Dynamic Island nothing is drawn in front: no front surfaces.
        surface.draw(size: size, scale: 2, orientation: .identity, finish: .blackTitanium, showsDynamicIsland: false)
        #expect(surface.surfaceCount == PhoneFrameSurface.surfaceCount)
        #expect(surface.frontLayer.isHidden)
        // The island needs them.
        surface.draw(size: size, scale: 2, orientation: .identity, finish: .blackTitanium, showsDynamicIsland: true)
        #expect(surface.surfaceCount == PhoneFrameSurface.surfaceCount * 2)
        #expect(!surface.frontLayer.isHidden)
        // Turned off: everything goes.
        surface.release()
        #expect(surface.surfaceCount == 0)
        #expect(surface.backLayer.contents == nil)
        #expect(surface.frontLayer.isHidden)
    }

    private func bytes(of image: CGImage) -> Data {
        let w = image.width, h = image.height
        var buf = Data(count: w * h * 4)
        buf.withUnsafeMutableBytes { ptr in
            guard let ctx = CGContext(
                data: ptr.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return buf
    }

    private func pixel(in image: CGImage, x: Int, y: Int) -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
        let data = bytes(of: image)
        let cx = min(max(x, 0), image.width - 1)
        let cy = min(max(y, 0), image.height - 1)
        let offset = (cy * image.width + cx) * 4
        return (data[offset], data[offset + 1], data[offset + 2], data[offset + 3])
    }
}
