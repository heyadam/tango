import CoreGraphics
import Foundation
import QuartzCore
import simd

/// 3D orientation of a framed device in right-handed hardware space (`+X` right, `+Y` up,
/// `+Z` toward the viewer). Angles are in degrees so they map directly to UI tilt controls
/// and future gyroscope / device-motion simulation.
public struct DeviceOrientation3D: Hashable, Sendable {
    /// Tilt around X: positive brings the top toward the viewer (the camera is on +Z),
    /// showing the top edge.
    public var pitch: Double
    /// Turn around Y (positive turns the front face toward the right / reveals the left rail).
    public var yaw: Double
    /// Twist around Z in the screen plane (counter-clockwise for positive degrees).
    public var roll: Double

    public static let identity = DeviceOrientation3D(pitch: 0, yaw: 0, roll: 0)

    /// Angles are kept in (-180, 180]: a huge but finite angle (`papertool --tilt 1e300,0`)
    /// would otherwise turn into an infinite `Float` and NaN geometry, and a yaw that grows
    /// over several turns would spring back the long way. A non-finite angle is 0.
    public init(pitch: Double = 0, yaw: Double = 0, roll: Double = 0) {
        self.pitch = Self.wrapped(pitch)
        self.yaw = Self.wrapped(yaw)
        self.roll = Self.wrapped(roll)
    }

    /// `degrees` brought into (-180, 180].
    public static func wrapped(_ degrees: Double) -> Double {
        guard degrees.isFinite else { return 0 }
        var angle = degrees.truncatingRemainder(dividingBy: 360)
        if angle > 180 { angle -= 360 }
        if angle <= -180 { angle += 360 }
        return angle
    }

    /// `degrees` moved by whole turns to within half a turn of `reference`, so an animation
    /// from it to `reference` takes the short way round.
    public static func nearest(_ degrees: Double, to reference: Double) -> Double {
        guard degrees.isFinite, reference.isFinite else { return degrees }
        let delta = wrapped(degrees - reference)
        return reference + delta
    }

    public var isIdentity: Bool {
        abs(pitch) < 1e-4 && abs(yaw) < 1e-4 && abs(roll) < 1e-4
    }

    /// 4x4 rotation matrix in column-vector convention (`R = R_z(roll) * R_x(pitch) * R_y(yaw)`).
    public var rotationMatrix: simd_float4x4 {
        let rx = Float(pitch * .pi / 180.0)
        let ry = Float(yaw * .pi / 180.0)
        let rz = Float(roll * .pi / 180.0)
        let qx = simd_quatf(angle: rx, axis: SIMD3(1, 0, 0))
        let qy = simd_quatf(angle: ry, axis: SIMD3(0, 1, 0))
        let qz = simd_quatf(angle: rz, axis: SIMD3(0, 0, 1))
        return simd_float4x4(qz * qx * qy)
    }

    /// 0 at straight-on identity, smoothly ramping to 1 by ~18° of tilt for cover-glass Fresnel sheen.
    public var tiltAmount: Float {
        let mag = hypot(pitch, yaw)
        let t = min(max((mag - 1.0) / 17.0, 0.0), 1.0)
        return Float(t * t * (3.0 - 2.0 * t))
    }
}

/// Hardware titanium finish for the 3D iPhone 18 Pro chassis.
public enum PhoneFrameFinish: String, Hashable, Sendable, CaseIterable {
    /// Brushed warm silver titanium — default in Light mode.
    case naturalTitanium
    /// Brushed obsidian space-black titanium — default in Dark mode.
    case blackTitanium
}

/// Physical proportions of the iPhone 18 Pro in screen-point units (centered at `(0, 0, 0)`,
/// active OLED screen at `z = 0`, front Ceramic Shield at `z = +1`, rear matte glass at `z = -49`).
public enum PhoneFrameMetrics {
    /// Active OLED display in points (`DeviceTemplate.iPhone18Pro`).
    public static let screenWidth: Double = 402
    public static let screenHeight: Double = 874
    public static let screenCornerRadius: Double = 62

    /// Uniform ultra-slim black OLED glass border around the active screen.
    public static let bezelWidth: Double = 11.5
    /// Visible front contour of the Grade-5 Titanium perimeter rail.
    public static let railWidth: Double = 6.5
    /// Combined border width on each side (`bezel + rail`).
    public static let frameInset: Double = bezelWidth + railWidth

    /// Outer dimensions of the glass front face.
    public static let glassWidth: Double = screenWidth + bezelWidth * 2
    public static let glassHeight: Double = screenHeight + bezelWidth * 2
    public static let glassCornerRadius: Double = screenCornerRadius + bezelWidth

    /// Outer dimensions of the titanium body.
    public static let bodyWidth: Double = screenWidth + frameInset * 2
    public static let bodyHeight: Double = screenHeight + frameInset * 2
    public static let bodyCornerRadius: Double = screenCornerRadius + frameInset
    /// Total Z thickness of the chassis (~8.25 mm in points).
    public static let bodyDepth: Double = 50
    public static let frontGlassZ: Double = 1.0
    public static let rearGlassZ: Double = frontGlassZ - bodyDepth

    /// Protrusion of side hardware buttons beyond `±bodyWidth / 2`.
    public static let buttonProtrusion: Double = 3.2

    /// Stage framing box (body + buttons + breathing room) used for cell aspect ratio.
    public static let stageMarginX: Double = 15
    public static let stageMarginY: Double = 15
    public static let stageWidth: Double = bodyWidth + stageMarginX * 2
    public static let stageHeight: Double = bodyHeight + stageMarginY * 2
    public static let stageAspect: Double = stageWidth / stageHeight

    /// Calibrated Dynamic Island capsule in screen coordinates (y from top of active screen, matching `Redline.swift`).
    public static let dynamicIslandWidth: Double = 126
    public static let dynamicIslandHeight: Double = 37
    public static let dynamicIslandTopInset: Double = 14

    /// Top bezel earpiece micro-slit centered above the active OLED edge.
    public static let earpieceWidth: Double = 62
    public static let earpieceHeight: Double = 4.2
    public static let earpieceYFromScreenTop: Double = -6.8

    /// Hardware side button descriptor in model space (yFromTop measured from top edge of active screen).
    public struct SideButton: Sendable {
        public let isRight: Bool
        public let yFromScreenTop: Double
        public let length: Double
        public let thicknessZ: Double
        public let protrusion: Double
        public let isCameraControl: Bool
    }

    public static let sideButtons: [SideButton] = [
        // Left rail: Action, Volume Up, Volume Down
        SideButton(isRight: false, yFromScreenTop: 174, length: 36, thicknessZ: 15, protrusion: buttonProtrusion, isCameraControl: false),
        SideButton(isRight: false, yFromScreenTop: 244, length: 68, thicknessZ: 15, protrusion: buttonProtrusion, isCameraControl: false),
        SideButton(isRight: false, yFromScreenTop: 330, length: 68, thicknessZ: 15, protrusion: buttonProtrusion, isCameraControl: false),
        // Right rail: Side/Power, recessed Camera Control
        SideButton(isRight: true, yFromScreenTop: 274, length: 104, thicknessZ: 15, protrusion: buttonProtrusion, isCameraControl: false),
        SideButton(isRight: true, yFromScreenTop: 586, length: 78, thicknessZ: 15, protrusion: 0.9, isCameraControl: true),
    ]

    /// Generates a counter-clockwise 2D perimeter loop with Apple-style G²-continuous (`.continuous`)
    /// rounded corners centered at `(0, 0)`. Returns `(point, outwardUnitNormal, perimeterT)`.
    public static func continuousRoundedRectLoop(
        width: Double,
        height: Double,
        cornerRadius: Double,
        segmentsPerCorner: Int = 24
    ) -> [(point: SIMD2<Float>, normal: SIMD2<Float>, t: Float)] {
        let hw = width * 0.5
        let hh = height * 0.5
        let r = min(max(cornerRadius, 0), min(hw, hh))
        let steps = max(segmentsPerCorner, 6)

        // Exact iOS continuous corner curve (smoothing = 0.60):
        // Straight edge transitions smoothly via a cubic Bézier into a 36° circular arc (27°..63°)
        // and symmetrically via a mirror cubic Bézier into the adjacent straight edge.
        let smoothing = 0.60
        let pExt = min(1.52866483 * r, min(hw, hh))
        let scaleP = r > 1e-6 ? (pExt / (1.52866483 * r)) : 1.0
        let theta = (45.0 * smoothing) * .pi / 180.0 // 27°
        let arcStart = theta
        let arcEnd = .pi * 0.5 - theta

        // Top-right corner local coordinates relative to corner (hw, hh) (x <= 0, y <= 0):
        // Entry cubic from (0, -pExt) to arc start P3.
        let p0 = SIMD2<Double>(0, -pExt)
        let p3 = SIMD2<Double>(-r + r * cos(arcStart), -r + r * sin(arcStart))
        let t3 = SIMD2<Double>(-sin(arcStart), cos(arcStart)) // unit tangent along CCW arc
        // Intersection with x = 0 gives max tangent leg along P3->Q.
        let qDist = abs(p3.x) / max(abs(t3.x), 1e-6)
        let p1 = SIMD2<Double>(0, -1.08849323 * r * scaleP)
        let p2 = p3 - t3 * (qDist * 0.88)

        // Mirror across y = x for exit cubic from arc end Q0 to (-pExt, 0).
        func mirror(_ v: SIMD2<Double>) -> SIMD2<Double> { SIMD2(v.y, v.x) }
        let q0 = mirror(p3)
        let q1 = mirror(p2)
        let q2 = mirror(p1)
        let q3 = mirror(p0)

        func cubic(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ c: SIMD2<Double>, _ d: SIMD2<Double>, _ u: Double) -> SIMD2<Double> {
            let m = 1.0 - u
            return a * (m * m * m) + b * (3 * m * m * u) + c * (3 * m * u * u) + d * (u * u * u)
        }

        // Sample one quadrant (top-right, CCW from right edge up to top edge).
        let seg1 = max(steps / 3, 2)
        let seg2 = max(steps / 3, 2)
        let seg3 = max(steps - seg1 - seg2, 2)
        var cornerPoints: [SIMD2<Double>] = []
        cornerPoints.reserveCapacity(steps + 1)
        for i in 0..<seg1 {
            let u = Double(i) / Double(seg1)
            cornerPoints.append(cubic(p0, p1, p2, p3, u))
        }
        for i in 0..<seg2 {
            let u = Double(i) / Double(seg2)
            let ang = arcStart + (arcEnd - arcStart) * u
            cornerPoints.append(SIMD2(-r + r * cos(ang), -r + r * sin(ang)))
        }
        for i in 0...seg3 {
            let u = Double(i) / Double(seg3)
            cornerPoints.append(cubic(q0, q1, q2, q3, u))
        }

        // Build all 4 corners in CCW order: TR -> TL -> BL -> BR.
        // Adding midpoint samples along the 4 straight edges keeps triangle aspect ratios tidy.
        var ring: [SIMD2<Double>] = []
        ring.reserveCapacity(cornerPoints.count * 4 + 16)

        func appendPoint(_ pt: SIMD2<Double>) {
            if let last = ring.last, simd_length(pt - last) < 1e-4 { return }
            ring.append(pt)
        }

        // 1. Top-Right (x + hw, y + hh)
        for pt in cornerPoints { appendPoint(SIMD2(hw + pt.x, hh + pt.y)) }
        // Top straight edge subdivisions
        let straightSub = 4
        let topStart = SIMD2(hw - pExt, hh), topEnd = SIMD2(-hw + pExt, hh)
        if hw - pExt > 1e-3 {
            for i in 1..<straightSub {
                let u = Double(i) / Double(straightSub)
                appendPoint(topStart + (topEnd - topStart) * u)
            }
        }
        // 2. Top-Left: rotate TR by +90° -> (-pt.y, pt.x) relative to (-hw, hh)
        for pt in cornerPoints { appendPoint(SIMD2(-hw - pt.y, hh + pt.x)) }
        // Left straight edge
        let leftStart = SIMD2(-hw, hh - pExt), leftEnd = SIMD2(-hw, -hh + pExt)
        if hh - pExt > 1e-3 {
            for i in 1..<straightSub {
                let u = Double(i) / Double(straightSub)
                appendPoint(leftStart + (leftEnd - leftStart) * u)
            }
        }
        // 3. Bottom-Left: rotate TR by 180° -> (-pt.x, -pt.y) relative to (-hw, -hh)
        for pt in cornerPoints { appendPoint(SIMD2(-hw - pt.x, -hh - pt.y)) }
        // Bottom straight edge
        let botStart = SIMD2(-hw + pExt, -hh), botEnd = SIMD2(hw - pExt, -hh)
        if hw - pExt > 1e-3 {
            for i in 1..<straightSub {
                let u = Double(i) / Double(straightSub)
                appendPoint(botStart + (botEnd - botStart) * u)
            }
        }
        // 4. Bottom-Right: rotate TR by 270° -> (pt.y, -pt.x) relative to (hw, -hh)
        for pt in cornerPoints { appendPoint(SIMD2(hw + pt.y, -hh - pt.x)) }
        // Right straight edge
        let rightStart = SIMD2(hw, -hh + pExt), rightEnd = SIMD2(hw, hh - pExt)
        if hh - pExt > 1e-3 {
            for i in 1..<straightSub {
                let u = Double(i) / Double(straightSub)
                appendPoint(rightStart + (rightEnd - rightStart) * u)
            }
        }

        // Drop duplicate closing point if it coincides with ring[0].
        if ring.count > 2, simd_length(ring.last! - ring.first!) < 1e-4 {
            ring.removeLast()
        }

        // Compute arc-length parameter and smooth outward normals from adjacent segments.
        let count = ring.count
        guard count >= 3 else { return [] }
        var cumDist = [Double](repeating: 0, count: count)
        var totalLen = 0.0
        for i in 0..<count {
            cumDist[i] = totalLen
            let next = ring[(i + 1) % count]
            totalLen += simd_length(next - ring[i])
        }
        let invTotal = totalLen > 1e-6 ? 1.0 / totalLen : 0.0

        var out: [(point: SIMD2<Float>, normal: SIMD2<Float>, t: Float)] = []
        out.reserveCapacity(count)
        for i in 0..<count {
            let prev = ring[(i + count - 1) % count]
            let curr = ring[i]
            let next = ring[(i + 1) % count]
            let d0 = curr - prev
            let d1 = next - curr
            let n0 = simd_length(d0) > 1e-6 ? simd_normalize(SIMD2(d0.y, -d0.x)) : SIMD2<Double>(1, 0)
            let n1 = simd_length(d1) > 1e-6 ? simd_normalize(SIMD2(d1.y, -d1.x)) : n0
            let sum = n0 + n1
            let n = simd_length(sum) > 1e-6 ? simd_normalize(sum) : n0
            out.append((SIMD2(Float(curr.x), Float(curr.y)), SIMD2(Float(n.x), Float(n.y)), Float(cumDist[i] * invTotal)))
        }
        return out
    }
}

/// Shared 3D perspective camera linking Metal chassis rendering, Core Animation's live screen
/// `CATransform3D`, and ray-plane touch unprojection so all three agree to sub-pixel precision.
public struct PhoneFrameProjection: Equatable, Sendable {
    public let stageSize: CGSize
    public let orientation: DeviceOrientation3D
    /// Stage points per phone model unit (screen = 402 × 874 units), as drawn: smaller than
    /// `flatScale` while tilted, so the turned phone still fits the stage.
    public let scale: CGFloat
    /// Stage points per model unit straight on. The live screen is laid out at this size
    /// whatever the angle (`screenFrameInStage`), and `screenTransform3D` shrinks it to `scale`,
    /// so tilting never resizes the prototype.
    public let flatScale: CGFloat
    /// Perspective camera distance along `+Z` in stage points (`CATransform3D.m34 = -1 / cameraDistance`).
    public let cameraDistance: CGFloat
    /// The screen's rect straight on, centred in `stageSize` (AppKit Y-up), at `flatScale`.
    /// It does not change with the angle.
    public let screenFrameInStage: CGRect
    /// The screen's continuous corner radius in its own (flat) points.
    public let screenCornerRadius: CGFloat
    /// Whether the front OLED screen faces the camera (false when orbited past ~88°).
    public let isFrontFacing: Bool

    private let rotation: simd_float4x4

    public init(stageSize: CGSize, orientation: DeviceOrientation3D = .identity) {
        let w = max(stageSize.width.isFinite ? stageSize.width : 1, 1)
        let h = max(stageSize.height.isFinite ? stageSize.height : 1, 1)
        self.stageSize = CGSize(width: w, height: h)
        self.orientation = orientation

        let rot = orientation.rotationMatrix
        self.rotation = rot

        let baseScale = min(w / CGFloat(PhoneFrameMetrics.stageWidth), h / CGFloat(PhoneFrameMetrics.stageHeight))
        let camDist = max(w, h) * 2.6
        self.cameraDistance = camDist

        // Turned, the phone's 3D box can reach past the stage, so it is drawn smaller. The
        // shrink is measured against the same box straight on, so it is exactly 1 at 0° and
        // changes smoothly near it: a phone springing back to 0° does not snap larger as it lands.
        var fitScale: CGFloat = 1.0
        if !orientation.isIdentity {
            let turned = Self.fitRoom(rotation: rot, scale: Float(baseScale), cameraDistance: Float(camDist), stage: (w, h))
            let straight = Self.fitRoom(rotation: matrix_identity_float4x4, scale: Float(baseScale), cameraDistance: Float(camDist), stage: (w, h))
            fitScale = CGFloat(min(max(turned / max(straight, 1e-6), 0.35), 1.0))
        }

        let flat = max(baseScale, 1e-4)
        let finalScale = max(baseScale * fitScale, 1e-4)
        self.scale = finalScale
        self.flatScale = flat

        let screenW = CGFloat(PhoneFrameMetrics.screenWidth) * flat
        let screenH = CGFloat(PhoneFrameMetrics.screenHeight) * flat
        self.screenFrameInStage = CGRect(
            x: (w - screenW) * 0.5,
            y: (h - screenH) * 0.5,
            width: screenW,
            height: screenH
        )
        self.screenCornerRadius = CGFloat(PhoneFrameMetrics.screenCornerRadius) * flat
        // Front normal in model space is (0, 0, 1); column 2 of rotation is R * (0, 0, 1).
        self.isFrontFacing = rot.columns.2.z > 0.03
    }

    /// How much the phone's 3D box (body, side buttons and the rear camera plateau), turned by
    /// `rotation` and seen in perspective, could grow and still fit the stage with a small margin.
    private static func fitRoom(rotation: simd_float4x4, scale: Float, cameraDistance d: Float, stage: (CGFloat, CGFloat)) -> Float {
        let hx = Float(PhoneFrameMetrics.bodyWidth * 0.5 + PhoneFrameMetrics.buttonProtrusion)
        let hy = Float(PhoneFrameMetrics.bodyHeight * 0.5)
        let zFront = Float(PhoneFrameMetrics.frontGlassZ + 1.5)
        let zBack = Float(PhoneFrameMetrics.rearGlassZ - 14.0) // room for rear camera plateau
        var maxAbsX: Float = 1e-4
        var maxAbsY: Float = 1e-4
        for x in [-hx, hx] {
            for y in [-hy, hy] {
                for z in [zFront, zBack] {
                    let p = rotation * SIMD4(SIMD3(x, y, z) * scale, 1)
                    let denom = max(d - p.z, d * 0.15)
                    maxAbsX = max(maxAbsX, abs((d * p.x) / denom))
                    maxAbsY = max(maxAbsY, abs((d * p.y) / denom))
                }
            }
        }
        let allowX = Float(stage.0 * 0.5) * 0.94
        let allowY = Float(stage.1 * 0.5) * 0.94
        return min(allowX / maxAbsX, allowY / maxAbsY)
    }

    /// Model matrix converting phone model coordinates (screen-point units) into stage-point 3D space.
    public var metalModelMatrix: simd_float4x4 {
        let s = Float(scale)
        return rotation * simd_float4x4(diagonal: SIMD4(s, s, s, 1))
    }

    /// Normal matrix for transforming model normals into stage-point 3D world space.
    public var metalNormalMatrix: simd_float4x4 {
        rotation
    }

    /// Camera position in stage-point 3D space.
    public var metalCameraPosition: SIMD3<Float> {
        SIMD3(0, 0, Float(cameraDistance))
    }

    /// Metal `viewProjection` matrix mapping stage-point 3D world coordinates to Metal NDC
    /// (`[-1, 1] × [-1, 1] × [0, 1]`), matching `screenTransform3D` to machine precision.
    public var metalViewProjection: simd_float4x4 {
        let d = Float(cameraDistance)
        let w = Float(stageSize.width)
        let h = Float(stageSize.height)
        let near = max(d * 0.1, 1.0)
        let far = max(d * 4.0, near + 10.0)

        var proj = simd_float4x4(0)
        proj.columns.0.x = (2.0 * d) / w
        proj.columns.1.y = (2.0 * d) / h
        proj.columns.2.z = far / (near - far)
        proj.columns.2.w = -1.0
        proj.columns.3.z = (far * near) / (near - far)

        var view = matrix_identity_float4x4
        view.columns.3 = SIMD4(0, 0, -d, 1)
        return proj * view
    }

    /// The Core Animation transform that puts a layer of `screenFrameInStage`'s size where
    /// the Metal chassis draws the screen: about its centre (for AppKit's `(0, 0)` anchor
    /// point), shrunk from `flatScale` to `scale`, turned, then seen in perspective. Applied as
    /// the `sublayerTransform` of a layer whose bounds are the screen's.
    public var screenTransform3D: CATransform3D {
        guard !orientation.isIdentity else { return CATransform3DIdentity }
        let cx = screenFrameInStage.width * 0.5
        let cy = screenFrameInStage.height * 0.5
        let fit = scale / flatScale

        let toOrigin = CATransform3DConcat(
            CATransform3DMakeTranslation(-cx, -cy, 0),
            CATransform3DMakeScale(fit, fit, fit)
        )

        // Core Animation uses row-vector multiplication (`v_row * M`), so the column-vector
        // rotation `rotation` becomes its transpose in `CATransform3D`.
        let r = rotation
        let rotCA = CATransform3D(
            m11: CGFloat(r.columns.0.x), m12: CGFloat(r.columns.0.y), m13: CGFloat(r.columns.0.z), m14: 0,
            m21: CGFloat(r.columns.1.x), m22: CGFloat(r.columns.1.y), m23: CGFloat(r.columns.1.z), m24: 0,
            m31: CGFloat(r.columns.2.x), m32: CGFloat(r.columns.2.y), m33: CGFloat(r.columns.2.z), m34: 0,
            m41: 0, m42: 0, m43: 0, m44: 1
        )

        var perspective = CATransform3DIdentity
        perspective.m34 = -1.0 / cameraDistance

        let back = CATransform3DMakeTranslation(cx, cy, 0)
        return CATransform3DConcat(
            CATransform3DConcat(CATransform3DConcat(toOrigin, rotCA), perspective),
            back
        )
    }

    /// Projects a point in phone model space into 2D stage coordinates (AppKit Y-up).
    public func project(_ modelPoint: SIMD3<Float>) -> CGPoint {
        let world = metalModelMatrix * SIMD4(modelPoint, 1)
        let d = Float(cameraDistance)
        let denom = max(d - world.z, 1e-4)
        let px = CGFloat((d * world.x) / denom)
        let py = CGFloat((d * world.y) / denom)
        return CGPoint(x: stageSize.width * 0.5 + px, y: stageSize.height * 0.5 + py)
    }

    /// Intersects the camera ray through `stagePoint` (AppKit Y-up) with the tilted `z = 0`
    /// screen plane and returns the corresponding point in the flat screen's bounds
    /// (`screenFrameInStage.size`, AppKit Y-up).
    /// Returns `nil` if the phone is facing away from the camera or the ray is parallel.
    public func unprojectToScreen(_ stagePoint: CGPoint) -> CGPoint? {
        guard isFrontFacing else { return nil }
        if orientation.isIdentity {
            return CGPoint(
                x: stagePoint.x - screenFrameInStage.minX,
                y: stagePoint.y - screenFrameInStage.minY
            )
        }
        let d = Float(cameraDistance)
        let px = Float(stagePoint.x - stageSize.width * 0.5)
        let py = Float(stagePoint.y - stageSize.height * 0.5)
        let rayDir = SIMD3<Float>(px, py, -d)
        let normal = SIMD3<Float>(rotation.columns.2.x, rotation.columns.2.y, rotation.columns.2.z)
        let denom = simd_dot(rayDir, normal)
        guard abs(denom) > 1e-6 else { return nil }
        let t = -(d * normal.z) / denom
        guard t > 0 else { return nil }
        let hitWorld = SIMD3<Float>(t * px, t * py, d * (1.0 - t))
        // Inverse of orthonormal rotation is its transpose.
        let rT = rotation.transpose
        let local4 = rT * SIMD4(hitWorld, 1)
        // `local4` is in drawn stage points; the screen is laid out at its flat size.
        let unfit = flatScale / scale
        return CGPoint(
            x: CGFloat(local4.x) * unfit + screenFrameInStage.width * 0.5,
            y: CGFloat(local4.y) * unfit + screenFrameInStage.height * 0.5
        )
    }

    /// Whether a point in `viewer.bounds` (AppKit Y-up) lies inside the active rounded screen.
    public func isInsideActiveScreen(_ screenPoint: CGPoint) -> Bool {
        let w = screenFrameInStage.width
        let h = screenFrameInStage.height
        guard screenPoint.x >= 0, screenPoint.x <= w, screenPoint.y >= 0, screenPoint.y <= h else { return false }
        let r = min(screenCornerRadius, min(w, h) * 0.5)
        let dx = max(abs(screenPoint.x - w * 0.5) - (w * 0.5 - r), 0)
        let dy = max(abs(screenPoint.y - h * 0.5) - (h * 0.5 - r), 0)
        return dx * dx + dy * dy <= r * r + 1.0
    }
}

// MARK: - Procedural 3D Phone Mesh

/// Material IDs shared between `PhoneFrameMesh` (Swift) and `Shaders/PhoneFrame.metal`.
public enum PhoneMaterialID: UInt32, Sendable {
    case titaniumRail = 0
    case titaniumButton = 1
    case cameraControlSapphire = 2
    case blackGlassBezel = 3
    case oledBacking = 4
    case rearMatteGlass = 5
    case cameraPlateau = 6
    case cameraRing = 7
    case cameraLensGlass = 8
    case earpieceMesh = 9
    case dynamicIslandBody = 10
    case frontCameraLens = 11
    case flashDiffuser = 12
    case lidarScanner = 13
}

/// Vertex layout matching `PhoneVertexIn` in `Shaders/PhoneFrame.metal` (48 bytes a vertex: SIMD alignment pads it; the vertex descriptor reads `MemoryLayout`).
public struct PhoneVertex: Sendable, Hashable {
    public var position: SIMD3<Float>
    public var normal: SIMD3<Float>
    public var uv: SIMD2<Float>
    public var material: UInt32

    public init(position: SIMD3<Float>, normal: SIMD3<Float>, uv: SIMD2<Float>, material: PhoneMaterialID) {
        self.position = position
        self.normal = normal
        self.uv = uv
        self.material = material.rawValue
    }
}

/// Packed sub-mesh for one part of the 3D phone.
public struct PhoneSubMesh: Sendable {
    public var vertices: [PhoneVertex] = []
    public var indices: [UInt32] = []

    public init() {}

    public var triangleCount: Int { indices.count / 3 }

    public var isSound: Bool {
        !vertices.isEmpty && !indices.isEmpty && indices.count % 3 == 0
            && indices.allSatisfy { Int($0) < vertices.count }
            && vertices.allSatisfy {
                $0.position.x.isFinite && $0.position.y.isFinite && $0.position.z.isFinite
                    && $0.normal.x.isFinite && $0.normal.y.isFinite && $0.normal.z.isFinite
            }
    }

    public var bounds: (low: SIMD3<Float>, high: SIMD3<Float>)? {
        guard var low = vertices.first?.position else { return nil }
        var high = low
        for v in vertices {
            low = simd_min(low, v.position)
            high = simd_max(high, v.position)
        }
        return (low, high)
    }

    @discardableResult
    mutating func add(_ position: SIMD3<Float>, _ normal: SIMD3<Float>, _ uv: SIMD2<Float>, _ material: PhoneMaterialID) -> UInt32 {
        let len = simd_length(normal)
        let n = len > 1e-6 ? normal / len : SIMD3(0, 0, 1)
        vertices.append(PhoneVertex(position: position, normal: n, uv: uv, material: material))
        return UInt32(vertices.count - 1)
    }

    mutating func triangle(_ a: UInt32, _ b: UInt32, _ c: UInt32) {
        indices.append(contentsOf: [a, b, c])
    }

    mutating func quad(_ a: UInt32, _ b: UInt32, _ c: UInt32, _ d: UInt32) {
        indices.append(contentsOf: [a, b, c, a, c, d])
    }
}

/// Complete procedural 3D hardware mesh for iPhone 18 Pro.
public struct PhoneFrameMesh: Sendable {
    /// Solid 3D phone body: titanium rail, black bezel, OLED backing, side buttons, earpiece, rear glass & camera plateau.
    public let chassis: PhoneSubMesh
    /// Dynamic Island pill + front TrueDepth camera lens at `z = +1.0`.
    public let dynamicIsland: PhoneSubMesh
    /// Front Ceramic Shield glass quad at `z = +1.08` for subtle tilt-reactive Fresnel sheen.
    public let glassSheen: PhoneSubMesh

    /// Builds the full iPhone 18 Pro 3D model once; shared across every Viewer cell.
    public static let iPhone18Pro: PhoneFrameMesh = buildIPhone18Pro()

    private static func buildIPhone18Pro() -> PhoneFrameMesh {
        var chassis = PhoneSubMesh()

        let sw = PhoneFrameMetrics.screenWidth
        let sh = PhoneFrameMetrics.screenHeight
        let sr = PhoneFrameMetrics.screenCornerRadius
        let gw = PhoneFrameMetrics.glassWidth
        let gh = PhoneFrameMetrics.glassHeight
        let gr = PhoneFrameMetrics.glassCornerRadius
        let bw = PhoneFrameMetrics.bodyWidth
        let bh = PhoneFrameMetrics.bodyHeight
        let br = PhoneFrameMetrics.bodyCornerRadius
        let zFront = Float(PhoneFrameMetrics.frontGlassZ)
        let zRear = Float(PhoneFrameMetrics.rearGlassZ)

        // Concentric loops with identical vertex count so rings stitch cleanly 1-to-1!
        let segs = 24
        let screenLoop = PhoneFrameMetrics.continuousRoundedRectLoop(width: sw, height: sh, cornerRadius: sr, segmentsPerCorner: segs)
        let glassLoop = PhoneFrameMetrics.continuousRoundedRectLoop(width: gw, height: gh, cornerRadius: gr, segmentsPerCorner: segs)
        let bodyLoop = PhoneFrameMetrics.continuousRoundedRectLoop(width: bw, height: bh, cornerRadius: br, segmentsPerCorner: segs)
        let count = bodyLoop.count

        // 1. Contoured Grade-5 Titanium Perimeter Rail (swept profile from front glass edge around outer wall to rear glass edge).
        // Each profile stop: (outwardFraction from glassLoop to bodyLoop, z coordinate, profileNormal (outward, z)).
        struct ProfileStop {
            let radialOffset: Float // offset inward from bodyLoop (0 = outer sidewall, -railWidth = glass edge)
            let z: Float
            let nOut: Float
            let nZ: Float
        }
        let rw = Float(PhoneFrameMetrics.railWidth)
        let profile: [ProfileStop] = [
            // Inner front lip meeting the black Ceramic Shield glass edge (micro chamfer)
            ProfileStop(radialOffset: -rw, z: zFront - 0.1, nOut: -0.35, nZ: 0.936),
            ProfileStop(radialOffset: -rw + 1.0, z: zFront + 0.35, nOut: 0.0, nZ: 1.0),
            ProfileStop(radialOffset: -rw * 0.45, z: zFront + 0.30, nOut: 0.28, nZ: 0.96),
            // Contoured front shoulder curving smoothly into brushed titanium sidewall
            ProfileStop(radialOffset: -1.6, z: zFront - 1.1, nOut: 0.65, nZ: 0.76),
            ProfileStop(radialOffset: -0.35, z: zFront - 3.6, nOut: 0.93, nZ: 0.36),
            ProfileStop(radialOffset: 0.0, z: zFront - 7.0, nOut: 1.0, nZ: 0.0),
            // Brushed flat titanium sidewall (subtle micro-crown for crisp studio light sweep)
            ProfileStop(radialOffset: 0.08, z: (zFront + zRear) * 0.5, nOut: 1.0, nZ: 0.0),
            ProfileStop(radialOffset: 0.0, z: zRear + 7.0, nOut: 1.0, nZ: 0.0),
            // Contoured rear shoulder curving into rear matte glass
            ProfileStop(radialOffset: -0.35, z: zRear + 3.6, nOut: 0.93, nZ: -0.36),
            ProfileStop(radialOffset: -1.6, z: zRear + 1.1, nOut: 0.65, nZ: -0.76),
            ProfileStop(radialOffset: -rw * 0.45, z: zRear - 0.25, nOut: 0.28, nZ: -0.96),
            ProfileStop(radialOffset: -rw, z: zRear + 0.05, nOut: -0.20, nZ: -0.98),
        ]

        var ringStarts: [UInt32] = []
        ringStarts.reserveCapacity(profile.count)
        for (pIdx, stop) in profile.enumerated() {
            let vCoord = Float(pIdx) / Float(profile.count - 1)
            let start = UInt32(chassis.vertices.count)
            ringStarts.append(start)
            for i in 0..<count {
                let sample = bodyLoop[i]
                let pos2D = sample.point + sample.normal * stop.radialOffset
                let pos = SIMD3(pos2D.x, pos2D.y, stop.z)
                let norm = SIMD3(sample.normal.x * stop.nOut, sample.normal.y * stop.nOut, stop.nZ)
                chassis.add(pos, norm, SIMD2(sample.t, vCoord), .titaniumRail)
            }
        }
        // Stitch adjacent rings with outward-facing CCW winding.
        let countU = UInt32(count)
        for pIdx in 0..<(profile.count - 1) {
            let r0 = ringStarts[pIdx]
            let r1 = ringStarts[pIdx + 1]
            for i in 0..<countU {
                let next = (i + 1) % countU
                // Going around CCW in XY, pIdx increases toward -Z -> outward normal is (r1 - r0) x (next - curr)
                chassis.quad(r0 + i, r1 + i, r1 + next, r0 + next)
            }
        }

        // 2. Front Black Ceramic Shield Glass Bezel Ring (between glassLoop and screenLoop at z = +0.85)
        let bezelOuterStart = UInt32(chassis.vertices.count)
        for i in 0..<count {
            let s = glassLoop[i]
            let uv = SIMD2(Float(s.point.x / Float(gw) + 0.5), Float(s.point.y / Float(gh) + 0.5))
            chassis.add(SIMD3(s.point.x, s.point.y, zFront - 0.15), SIMD3(0, 0, 1), uv, .blackGlassBezel)
        }
        let bezelInnerStart = UInt32(chassis.vertices.count)
        for i in 0..<count {
            let s = screenLoop[i]
            let uv = SIMD2(Float(s.point.x / Float(gw) + 0.5), Float(s.point.y / Float(gh) + 0.5))
            chassis.add(SIMD3(s.point.x, s.point.y, zFront - 0.15), SIMD3(0, 0, 1), uv, .blackGlassBezel)
        }
        for i in 0..<countU {
            let next = (i + 1) % countU
            // Facing +Z: CCW order looking from +Z is inner -> outer -> outerNext -> innerNext
            chassis.quad(bezelInnerStart + i, bezelOuterStart + i, bezelOuterStart + next, bezelInnerStart + next)
        }

        // 3. Solid Dark OLED Backing behind the entire front glass footprint (z = -0.6) so no
        // sub-pixel seam or light leak can ever appear at rounded screen corners.
        addFlatLoopCap(&chassis, loop: glassLoop, z: -0.6, normalZ: 1.0, material: .oledBacking)

        // 4. Recessed Top Earpiece Speaker Slit tucked neatly into top black bezel.
        let earY = Float(sh * 0.5 - PhoneFrameMetrics.earpieceYFromScreenTop)
        addCapsulePlate(
            &chassis,
            center: SIMD3(0, earY, zFront - 0.04),
            width: Float(PhoneFrameMetrics.earpieceWidth),
            height: Float(PhoneFrameMetrics.earpieceHeight),
            normalZ: 1.0,
            material: .earpieceMesh
        )

        // 5. Rear Textured Matte Glass Backplate at z = zRear (facing -Z).
        addFlatLoopCap(&chassis, loop: glassLoop, z: zRear + 0.05, normalZ: -1.0, material: .rearMatteGlass)

        // 6. Raised Rear Pro Camera Plateau (wide upper-back machined titanium/glass island with triple lenses).
        addRearCameraSystem(&chassis, bodyWidth: Float(bw), bodyHeight: Float(bh), zRear: zRear)

        // 7. Five True-3D Side Hardware Buttons (Action, Vol Up, Vol Down, Side/Power, recessed Camera Control).
        for button in PhoneFrameMetrics.sideButtons {
            addSideButton(&chassis, button: button, bodyHalfWidth: Float(bw * 0.5), screenHalfHeight: Float(sh * 0.5), centerZ: (zFront + zRear) * 0.5)
        }

        // 9. Dynamic Island Pill + Front TrueDepth Camera Lens at z = frontGlassZ + 0.08.
        var dynamicIsland = PhoneSubMesh()
        let diCenterY = Float(sh * 0.5 - PhoneFrameMetrics.dynamicIslandTopInset - PhoneFrameMetrics.dynamicIslandHeight * 0.5)
        addCapsulePlate(
            &dynamicIsland,
            center: SIMD3(0, diCenterY, zFront + 0.05),
            width: Float(PhoneFrameMetrics.dynamicIslandWidth),
            height: Float(PhoneFrameMetrics.dynamicIslandHeight),
            normalZ: 1.0,
            material: .dynamicIslandBody,
            segments: 20
        )
        // Front TrueDepth sapphire lens on the right side of the Dynamic Island pill.
        addDisk(
            &dynamicIsland,
            center: SIMD3(38.0, diCenterY, zFront + 0.10),
            radius: 7.4,
            normalZ: 1.0,
            material: .frontCameraLens,
            segments: 24
        )

        // 10. Front Cover Glass Fresnel Reflection Quad (exact front glass continuous loop at z = frontGlassZ + 0.14).
        var glassSheen = PhoneSubMesh()
        addFlatLoopCap(&glassSheen, loop: glassLoop, z: zFront + 0.14, normalZ: 1.0, material: .blackGlassBezel)

        return PhoneFrameMesh(
            chassis: chassis,
            dynamicIsland: dynamicIsland,
            glassSheen: glassSheen
        )
    }

    /// Fills a closed 2D CCW loop as a flat fan cap facing `+Z` (`normalZ > 0`) or `-Z` (`normalZ < 0`).
    private static func addFlatLoopCap(
        _ mesh: inout PhoneSubMesh,
        loop: [(point: SIMD2<Float>, normal: SIMD2<Float>, t: Float)],
        z: Float,
        normalZ: Float,
        material: PhoneMaterialID
    ) {
        guard loop.count >= 3 else { return }
        let n = SIMD3<Float>(0, 0, normalZ >= 0 ? 1 : -1)
        let center = mesh.add(SIMD3(0, 0, z), n, SIMD2(0.5, 0.5), material)
        let start = UInt32(mesh.vertices.count)
        let invW = Float(1.0 / PhoneFrameMetrics.bodyWidth)
        let invH = Float(1.0 / PhoneFrameMetrics.bodyHeight)
        for sample in loop {
            let uv = SIMD2(sample.point.x * invW + 0.5, sample.point.y * invH + 0.5)
            mesh.add(SIMD3(sample.point.x, sample.point.y, z), n, uv, material)
        }
        let count = UInt32(loop.count)
        for i in 0..<count {
            let next = (i + 1) % count
            if normalZ >= 0 {
                mesh.triangle(center, start + i, start + next)
            } else {
                mesh.triangle(center, start + next, start + i)
            }
        }
    }

    /// Adds a flat capsule (pill) facing `+Z` or `-Z`.
    private static func addCapsulePlate(
        _ mesh: inout PhoneSubMesh,
        center: SIMD3<Float>,
        width: Float,
        height: Float,
        normalZ: Float,
        material: PhoneMaterialID,
        segments: Int = 14
    ) {
        let r = min(width, height) * 0.5
        let halfStraight = max(width * 0.5 - r, 0)
        var ring: [SIMD2<Float>] = []
        ring.reserveCapacity(segments * 2 + 2)
        // Right semicircle (-90° .. +90°)
        for i in 0...segments {
            let a = -Float.pi * 0.5 + Float(i) / Float(segments) * Float.pi
            ring.append(SIMD2(halfStraight + cos(a) * r, sin(a) * r))
        }
        // Left semicircle (+90° .. +270°)
        for i in 0...segments {
            let a = Float.pi * 0.5 + Float(i) / Float(segments) * Float.pi
            ring.append(SIMD2(-halfStraight + cos(a) * r, sin(a) * r))
        }
        let n = SIMD3<Float>(0, 0, normalZ >= 0 ? 1 : -1)
        let cIdx = mesh.add(center, n, SIMD2(0.5, 0.5), material)
        let start = UInt32(mesh.vertices.count)
        for pt in ring {
            let uv = SIMD2(pt.x / max(width, 1e-4) + 0.5, pt.y / max(height, 1e-4) + 0.5)
            mesh.add(SIMD3(center.x + pt.x, center.y + pt.y, center.z), n, uv, material)
        }
        let count = UInt32(ring.count)
        for i in 0..<count {
            let next = (i + 1) % count
            if normalZ >= 0 {
                mesh.triangle(cIdx, start + i, start + next)
            } else {
                mesh.triangle(cIdx, start + next, start + i)
            }
        }
    }

    /// Adds a circular disk facing `+Z` or `-Z`.
    private static func addDisk(
        _ mesh: inout PhoneSubMesh,
        center: SIMD3<Float>,
        radius: Float,
        normalZ: Float,
        material: PhoneMaterialID,
        segments: Int = 24
    ) {
        let n = SIMD3<Float>(0, 0, normalZ >= 0 ? 1 : -1)
        let cIdx = mesh.add(center, n, SIMD2(0.5, 0.5), material)
        let start = UInt32(mesh.vertices.count)
        for i in 0..<segments {
            let a = Float(i) / Float(segments) * 2.0 * Float.pi
            let dx = cos(a), dy = sin(a)
            mesh.add(
                SIMD3(center.x + dx * radius, center.y + dy * radius, center.z),
                n,
                SIMD2(dx * 0.5 + 0.5, dy * 0.5 + 0.5),
                material
            )
        }
        let count = UInt32(segments)
        for i in 0..<count {
            let next = (i + 1) % count
            if normalZ >= 0 {
                mesh.triangle(cIdx, start + i, start + next)
            } else {
                mesh.triangle(cIdx, start + next, start + i)
            }
        }
    }

    /// Adds a chamfered 3D pill button protruding from the left (`-X`) or right (`+X`) titanium rail.
    private static func addSideButton(
        _ mesh: inout PhoneSubMesh,
        button: PhoneFrameMetrics.SideButton,
        bodyHalfWidth: Float,
        screenHalfHeight: Float,
        centerZ: Float
    ) {
        let signX: Float = button.isRight ? 1.0 : -1.0
        let baseX = signX * (bodyHalfWidth - 0.8) // slightly tucked into sidewall so no gap
        let outDist = Float(button.protrusion) + 0.8
        let centerY = screenHalfHeight - Float(button.yFromScreenTop + button.length * 0.5)
        let halfL = Float(button.length) * 0.5
        let halfT = Float(button.thicknessZ) * 0.5
        let mat: PhoneMaterialID = button.isCameraControl ? .cameraControlSapphire : .titaniumButton

        // Build 2D capsule cross-section in the YZ plane (length along Y, thickness along Z).
        let r = min(halfL, halfT)
        let straightY = max(halfL - r, 0)
        let segs = 10
        var loopYZ: [(pt: SIMD2<Float>, n: SIMD2<Float>)] = []
        // Top semicircle
        for i in 0...segs {
            let a = Float(i) / Float(segs) * Float.pi
            let nz = cos(a), ny = sin(a)
            loopYZ.append((SIMD2(straightY + ny * r, nz * r), SIMD2(ny, nz)))
        }
        // Bottom semicircle
        for i in 0...segs {
            let a = Float.pi + Float(i) / Float(segs) * Float.pi
            let nz = cos(a), ny = sin(a)
            loopYZ.append((SIMD2(-straightY + ny * r, nz * r), SIMD2(ny, nz)))
        }

        // Sweep 3 rings along outward X: base -> chamfer shoulder -> outer flat cap.
        let bevel: Float = button.isCameraControl ? 0.35 : 0.95
        let stops: [(xOff: Float, inset: Float, nX: Float, nRad: Float)] = [
            (0.0, 0.0, 0.0, 1.0),
            (outDist - bevel, 0.0, 0.15, 0.988),
            (outDist, -bevel, 0.85, 0.52),
        ]

        let count = loopYZ.count
        let countU = UInt32(count)
        var starts: [UInt32] = []
        for (sIdx, stop) in stops.enumerated() {
            let start = UInt32(mesh.vertices.count)
            starts.append(start)
            let v = Float(sIdx) / Float(stops.count - 1)
            for (i, sample) in loopYZ.enumerated() {
                let u = Float(i) / Float(count)
                let yz = sample.pt + sample.n * stop.inset
                let pos = SIMD3(baseX + signX * stop.xOff, centerY + yz.x, centerZ + yz.y)
                let norm = SIMD3(signX * stop.nX, sample.n.x * stop.nRad, sample.n.y * stop.nRad)
                mesh.add(pos, norm, SIMD2(u, v), mat)
            }
        }
        for sIdx in 0..<(stops.count - 1) {
            let r0 = starts[sIdx]
            let r1 = starts[sIdx + 1]
            for i in 0..<countU {
                let next = (i + 1) % countU
                if button.isRight {
                    mesh.quad(r0 + i, r1 + i, r1 + next, r0 + next)
                } else {
                    mesh.quad(r0 + i, r0 + next, r1 + next, r1 + i)
                }
            }
        }
        // Flat outer cap of the button facing ±X.
        let capNormal = SIMD3<Float>(signX, 0, 0)
        let capX = baseX + signX * outDist
        let cIdx = mesh.add(SIMD3(capX, centerY, centerZ), capNormal, SIMD2(0.5, 0.5), mat)
        let capStart = UInt32(mesh.vertices.count)
        for sample in loopYZ {
            let yz = sample.pt - sample.n * bevel
            mesh.add(SIMD3(capX, centerY + yz.x, centerZ + yz.y), capNormal, SIMD2(0.5, 0.5), mat)
        }
        for i in 0..<countU {
            let next = (i + 1) % countU
            if button.isRight {
                mesh.triangle(cIdx, capStart + next, capStart + i)
            } else {
                mesh.triangle(cIdx, capStart + i, capStart + next)
            }
        }
    }

    /// Adds the rear iPhone 18 Pro horizontal machined camera plateau, triple Pro lenses, LiDAR, and flash.
    private static func addRearCameraSystem(_ mesh: inout PhoneSubMesh, bodyWidth: Float, bodyHeight: Float, zRear: Float) {
        let plateauW: Float = bodyWidth - 52.0
        let plateauH: Float = 216.0
        let plateauR: Float = 54.0
        let plateauY: Float = bodyHeight * 0.5 - 26.0 - plateauH * 0.5
        let plateauDepth: Float = 10.5

        let plateauLoop = PhoneFrameMetrics.continuousRoundedRectLoop(
            width: Double(plateauW),
            height: Double(plateauH),
            cornerRadius: Double(plateauR),
            segmentsPerCorner: 14
        )
        let count = plateauLoop.count
        let countU = UInt32(count)

        // Swept chamfered skirt from rear glass to raised plateau top (extending toward -Z).
        let skirt: [(inset: Float, zOff: Float, nOut: Float, nZ: Float)] = [
            (3.0, 0.2, 0.65, -0.76),
            (0.0, -plateauDepth + 3.0, 0.96, -0.28),
            (-2.5, -plateauDepth, 0.45, -0.89),
        ]
        var starts: [UInt32] = []
        for (sIdx, stop) in skirt.enumerated() {
            let start = UInt32(mesh.vertices.count)
            starts.append(start)
            for sample in plateauLoop {
                let pt = sample.point + sample.normal * stop.inset
                mesh.add(
                    SIMD3(pt.x, pt.y + plateauY, zRear + stop.zOff),
                    SIMD3(sample.normal.x * stop.nOut, sample.normal.y * stop.nOut, stop.nZ),
                    SIMD2(sample.t, Float(sIdx) / 2.0),
                    .cameraPlateau
                )
            }
        }
        for sIdx in 0..<(skirt.count - 1) {
            let r0 = starts[sIdx]
            let r1 = starts[sIdx + 1]
            for i in 0..<countU {
                let next = (i + 1) % countU
                mesh.quad(r0 + i, r1 + i, r1 + next, r0 + next)
            }
        }
        // Flat rear face of the camera plateau facing -Z.
        let topZ = zRear - plateauDepth
        let cIdx = mesh.add(SIMD3(0, plateauY, topZ), SIMD3(0, 0, -1), SIMD2(0.5, 0.5), .cameraPlateau)
        let capStart = UInt32(mesh.vertices.count)
        for sample in plateauLoop {
            let pt = sample.point - sample.normal * 2.5
            mesh.add(SIMD3(pt.x, pt.y + plateauY, topZ), SIMD3(0, 0, -1), SIMD2(0.5, 0.5), .cameraPlateau)
        }
        for i in 0..<countU {
            let next = (i + 1) % countU
            mesh.triangle(cIdx, capStart + next, capStart + i)
        }

        // Triple Pro lenses (seen from rear -Z, positioned on the left side of the rear = +X in front model space).
        let lensXLeft: Float = 112.0
        let lensXRight: Float = 24.0
        let lensCenters: [SIMD2<Float>] = [
            SIMD2(lensXLeft, plateauY + 48.0),
            SIMD2(lensXLeft, plateauY - 48.0),
            SIMD2(lensXRight, plateauY),
        ]
        for lc in lensCenters {
            addCameraLens(&mesh, centerXY: lc, baseZ: topZ, outerRadius: 43.0, height: 6.5)
        }

        // True Tone flash diffuser & LiDAR scanner on the opposite side of the plateau (-X in front model space).
        addDisk(&mesh, center: SIMD3(-118.0, plateauY + 48.0, topZ - 0.35), radius: 14.0, normalZ: -1.0, material: .flashDiffuser, segments: 20)
        addDisk(&mesh, center: SIMD3(-118.0, plateauY - 48.0, topZ - 0.35), radius: 15.0, normalZ: -1.0, material: .lidarScanner, segments: 20)
    }

    /// Adds one stepped titanium Pro camera ring with recessed sapphire lens glass.
    private static func addCameraLens(_ mesh: inout PhoneSubMesh, centerXY: SIMD2<Float>, baseZ: Float, outerRadius: Float, height: Float) {
        let segs = 28
        let segsU = UInt32(segs)
        let innerR = outerRadius * 0.78
        // Stepped ring profile extending toward -Z.
        let rings: [(r: Float, zOff: Float, nRad: Float, nZ: Float)] = [
            (outerRadius + 1.5, 0.2, 0.7, -0.7),
            (outerRadius, -height + 1.5, 1.0, 0.0),
            (outerRadius - 1.2, -height, 0.5, -0.86),
            (innerR + 1.2, -height, -0.2, -0.98),
            (innerR, -height + 2.2, -1.0, 0.0),
        ]
        var starts: [UInt32] = []
        for (rIdx, ring) in rings.enumerated() {
            let start = UInt32(mesh.vertices.count)
            starts.append(start)
            for i in 0..<segs {
                let a = Float(i) / Float(segs) * 2.0 * Float.pi
                let cx = cos(a), sy = sin(a)
                mesh.add(
                    SIMD3(centerXY.x + cx * ring.r, centerXY.y + sy * ring.r, baseZ + ring.zOff),
                    SIMD3(cx * ring.nRad, sy * ring.nRad, ring.nZ),
                    SIMD2(Float(i) / Float(segs), Float(rIdx) / Float(rings.count - 1)),
                    .cameraRing
                )
            }
        }
        for rIdx in 0..<(rings.count - 1) {
            let r0 = starts[rIdx]
            let r1 = starts[rIdx + 1]
            for i in 0..<segsU {
                let next = (i + 1) % segsU
                mesh.quad(r0 + i, r1 + i, r1 + next, r0 + next)
            }
        }
        // Recessed sapphire glass disk inside the camera barrel.
        addDisk(&mesh, center: SIMD3(centerXY.x, centerXY.y, baseZ - height + 2.0), radius: innerR, normalZ: -1.0, material: .cameraLensGlass, segments: segs)
    }
}
