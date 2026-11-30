import Foundation
import simd

/// Procedural 3D assets for the Ski Track 3D example: a sculpted alpine massif with crisp
/// snow slopes, dark-slate topographic cutaway plinth, faceted summit granite spires,
/// timberline spruce clusters and pitched-roof alpine lodges in one self-contained USDA
/// file (`mountain.usda`), plus three tubular ski run ribbons (`run0.obj`, `run1.obj`,
/// `run2.obj`) aligned to the exact same relief.
public enum SkiModels {
    public static let mountainName = "mountain.usda"
    public static let runNames = ["run0.obj", "run1.obj", "run2.obj"]

    public static var assets: [String: Data] {
        var result: [String: Data] = [mountainName: Data(mountainUSDA.utf8)]
        for (index, name) in runNames.enumerated() {
            result[name] = Data(runMeshes[index].obj.utf8)
        }
        return result
    }

    public typealias P = SIMD3<Double>
    public typealias Q = SIMD2<Double>

    /// One recorded ski run: its display metadata and sampled spline along the mountain.
    public struct RunSpec: Sendable {
        public let name: String
        public let shortName: String
        public let difficulty: String
        public let difficultyGlyph: String
        public let accentHex: String
        public let verticalFt: Int
        public let distanceMi: Double
        public let topSpeedMph: Int
        public let durationSec: Int
        public let startElevFt: Int
        public let endElevFt: Int
        /// Control points in mountain (x, z) space from summit to base, each in [-0.88, 0.88].
        public let controlXZ: [Q]
        /// Sampled 3D points, speed (mph), slope pitch (deg) and elevation (ft), 33 stops.
        public let samples: [(pos: P, speed: Double, gradeDeg: Double, elevFt: Int)]
    }

    /// Exact placement of a trail OBJ in scene coordinates given the mountain's own placement.
    public struct Placement: Sendable {
        public let x: Double
        public let y: Double
        public let z: Double
        public let scale: Double
    }

    /// The mountain's generator bounding box: x, z in [-1, 1], y from plinth bottom to peak.
    public static let plinthBottom = -0.22
    public static let mountainBounds: (low: P, high: P, center: P, longest: Double) = {
        var low = P(-1.0, plinthBottom, -1.0)
        var high = P(1.0, plinthBottom, 1.0)
        for p in mountainParts.flatMap(\.mesh.points) {
            low = pointwiseMin(low, p)
            high = pointwiseMax(high, p)
        }
        let size = high - low
        return (low, high, (low + high) / 2, max(size.x, size.y, size.z))
    }()

    /// Maps a point in generator space onto the scene space of a mountain placed at
    /// `(0, mountainY, 0)` with uniform `scale`. Matches `SceneMesh.fitting` exactly.
    public static func scenePoint(_ p: P, mountainY: Double, mountainScale: Double) -> P {
        let b = mountainBounds
        let k = mountainScale / b.longest
        return P(
            (p.x - b.center.x) * k,
            mountainY + (p.y - b.center.y) * k,
            (p.z - b.center.z) * k
        )
    }

    /// Exact placement for run `index` so its fitted OBJ aligns to the mountain relief.
    public static func runPlacement(_ index: Int, mountainY: Double, mountainScale: Double) -> Placement {
        let rb = runMeshes[index].box
        let center = scenePoint(rb.middle, mountainY: mountainY, mountainScale: mountainScale)
        let scale = mountainScale * (rb.longest / mountainBounds.longest)
        return Placement(x: center.x, y: center.y, z: center.z, scale: scale)
    }

    // MARK: Sculpted Alpine Terrain

    private static func smoothstep(_ a: Double, _ b: Double, _ x: Double) -> Double {
        let t = min(max((x - a) / (b - a), 0), 1)
        return t * t * (3 - 2 * t)
    }

    private static func ridgeNoise(_ x: Double, _ z: Double) -> Double {
        let n1 = 1 - abs(sin(x * 3.1 + z * 1.9 + 0.4) * cos(x * 1.7 - z * 2.8 - 0.5))
        let n2 = 1 - abs(sin(x * 6.4 - z * 4.7 + 1.2) * cos(x * 5.2 + z * 5.9 + 0.8))
        let n3 = 1 - abs(sin(x * 12.8 + z * 9.3 - 0.6) * cos(x * 11.1 - z * 13.4 + 0.3))
        return n1 * 0.56 + n2 * 0.30 + n3 * 0.14
    }

    /// Height of the alpine massif at (x, z) in [-1, 1]².
    /// Sculpted with crisp alpine arêtes, twin summits, a sunlit central glacial bowl, and
    /// a broad lower apron so raking sunlight carves deep natural light-and-shadow relief.
    public static func alpineHeight(_ x: Double, _ z: Double) -> Double {
        // Main Matterhorn-inspired pyramid peak back-left (-0.22, -0.32) with three sharp arêtes.
        let mx = x + 0.22, mz = z + 0.32
        let md = hypot(mx, mz)
        let mAngle = atan2(mz, mx)
        let aretes = 0.095 * cos(mAngle * 3.0 + 0.55) + 0.04 * cos(mAngle * 5.0 - 0.9)
        let mainPeak = 0.84 * exp(-pow(md / (0.63 + aretes), 1.38))

        // Secondary eastern peak around (0.48, -0.38) framing the glacial bowl.
        let ex = x - 0.48, ez = z + 0.38
        let ed = hypot(ex, ez)
        let eAngle = atan2(ez, ex)
        let eastAretes = 0.055 * cos(eAngle * 3.0 - 0.8)
        let eastPeak = 0.56 * exp(-pow(ed / (0.52 + eastAretes), 1.48))

        // Western flank ridge sweeping forward around (-0.64, 0.16).
        let wx = x + 0.64, wz = z - 0.16
        let wd = hypot(wx * 1.15, wz * 0.85)
        let westShoulder = 0.35 * exp(-pow(wd / 0.52, 1.55))

        // High connecting arête saddle between main and eastern peaks.
        let sx = (x - 0.14) / 0.48, sz = (z + 0.36) / 0.24
        let saddle = 0.24 * exp(-(sx * sx + sz * sz))

        // Carved central glacial bowl descending toward the front-right valley (+0.20, +0.62).
        let bx = (x - 0.08) / 0.42, bz = (z - 0.14) / 0.58
        let bowlCarve = 0.12 * exp(-(bx * bx + bz * bz))

        // Broad sunlit snow apron sloping gently toward the front village.
        let apron = 0.13 * smoothstep(0.95, -0.35, z) * (1 - 0.28 * abs(x))

        // Ridged alpine couloir detail strongest on upper slopes.
        let detailMask = smoothstep(0.04, 0.52, mainPeak + eastPeak + westShoulder)
        let detail = (ridgeNoise(x, z) - 0.5) * 0.09 * detailMask

        let edge = max(abs(x), abs(z))
        let rimDrop = smoothstep(0.86, 1.0, edge) * 0.045

        let raw = max(mainPeak, eastPeak * 0.96) + westShoulder * 0.52 + saddle * 0.42
            + apron - bowlCarve + detail - rimDrop
        return max(-0.04, raw - 0.06)
    }

    /// Surface normal of the terrain at (x, z), pointing upward.
    public static func alpineNormal(_ x: Double, _ z: Double) -> P {
        let e = 0.011
        let hx = alpineHeight(min(1, x + e), z) - alpineHeight(max(-1, x - e), z)
        let hz = alpineHeight(x, min(1, z + e)) - alpineHeight(x, max(-1, z - e))
        return normalize(P(-hx, 2 * e, -hz))
    }

    // MARK: Ski Runs (Splines + Telemetry)

    private static func catmullRom(_ p0: Q, _ p1: Q, _ p2: Q, _ p3: Q, t: Double) -> Q {
        let t2 = t * t, t3 = t2 * t
        return 0.5 * (
            (2 * p1)
            + (-p0 + p2) * t
            + (2 * p0 - 5 * p1 + 4 * p2 - p3) * t2
            + (-p0 + 3 * p1 - 3 * p2 + p3) * t3
        )
    }

    private static func samplePolyline(_ pts: [Q], t: Double) -> Q {
        let clamped = min(max(t, 0), 1)
        let segments = pts.count - 1
        let scaled = clamped * Double(segments)
        let i = min(Int(floor(scaled)), segments - 1)
        let u = scaled - Double(i)
        let p0 = pts[max(0, i - 1)]
        let p1 = pts[i]
        let p2 = pts[min(pts.count - 1, i + 1)]
        let p3 = pts[min(pts.count - 1, i + 2)]
        return catmullRom(p0, p1, p2, p3, t: u)
    }

    private static func makeRun(
        name: String, shortName: String, difficulty: String, glyph: String, accentHex: String,
        verticalFt: Int, distanceMi: Double, topSpeedMph: Int, durationSec: Int,
        startElevFt: Int, endElevFt: Int, gradeRange: ClosedRange<Double>, controlXZ: [Q]
    ) -> RunSpec {
        let stops = 32
        var rawPts: [P] = []
        rawPts.reserveCapacity(stops + 1)
        for i in 0...stops {
            let t = Double(i) / Double(stops)
            let q = samplePolyline(controlXZ, t: t)
            let h = alpineHeight(q.x, q.y) + 0.022
            rawPts.append(P(q.x, h, q.y))
        }
        let hMax = rawPts.first!.y, hMin = rawPts.last!.y
        let hSpan = max(hMax - hMin, 0.001)
        var rawGrades: [Double] = []
        for i in 0...stops {
            let prev = rawPts[max(0, i - 1)]
            let next = rawPts[min(stops, i + 1)]
            let horiz = max(hypot(next.x - prev.x, next.z - prev.z), 0.001)
            let drop = max(0, prev.y - next.y)
            rawGrades.append(atan(drop / horiz) * 180 / .pi)
        }
        let gMin = rawGrades.min() ?? 10, gMax = max((rawGrades.max() ?? 30), gMin + 0.01)
        var samples: [(pos: P, speed: Double, gradeDeg: Double, elevFt: Int)] = []
        for i in 0...stops {
            let p = rawPts[i]
            let gNorm = min(max((rawGrades[i] - gMin) / (gMax - gMin), 0), 1)
            let gradeDeg = gradeRange.lowerBound + gNorm * (gradeRange.upperBound - gradeRange.lowerBound)
            let t = Double(i) / Double(stops)
            let gate = smoothstep(0.0, 0.14, t)
            let finish = smoothstep(1.0, 0.86, t)
            let carveWave = 0.06 * sin(t * .pi * 7.0)
            let speedFrac = (0.36 + 0.64 * gNorm + carveWave) * gate * finish
            let speed = max(8, min(Double(topSpeedMph), Double(topSpeedMph) * (0.24 + 0.80 * speedFrac)))
            let normElev = min(max((p.y - hMin) / hSpan, 0), 1)
            let elevFt = Int((Double(endElevFt) + normElev * Double(startElevFt - endElevFt)).rounded())
            samples.append((p, speed, gradeDeg, elevFt))
        }
        return RunSpec(
            name: name, shortName: shortName, difficulty: difficulty, difficultyGlyph: glyph,
            accentHex: accentHex, verticalFt: verticalFt, distanceMi: distanceMi,
            topSpeedMph: topSpeedMph, durationSec: durationSec,
            startElevFt: startElevFt, endElevFt: endElevFt, controlXZ: controlXZ, samples: samples
        )
    }

    public static let runs: [RunSpec] = [
        // Run 0: Glacier Bowl — dramatic black diamond plunging off the main summit face.
        makeRun(
            name: "Glacier Bowl", shortName: "Glacier", difficulty: "Black Diamond", glyph: "◆",
            accentHex: "#FF451A", verticalFt: 2480, distanceMi: 2.4, topSpeedMph: 48, durationSec: 374,
            startElevFt: 11420, endElevFt: 8940, gradeRange: 22...39,
            controlXZ: [
                Q(-0.18, -0.24), Q(-0.08, -0.08), Q(-0.20, 0.08), Q(-0.02, 0.22),
                Q(-0.14, 0.38), Q(0.04, 0.52), Q(0.16, 0.68), Q(0.24, 0.78),
            ]
        ),
        // Run 1: Timberline — flowing blue square carving across the western shoulder and glades.
        makeRun(
            name: "Timberline", shortName: "Timber", difficulty: "Blue Square", glyph: "■",
            accentHex: "#0A84FF", verticalFt: 1820, distanceMi: 3.1, topSpeedMph: 39, durationSec: 522,
            startElevFt: 10760, endElevFt: 8940, gradeRange: 15...27,
            controlXZ: [
                Q(-0.28, -0.18), Q(-0.46, -0.02), Q(-0.56, 0.16), Q(-0.44, 0.34),
                Q(-0.52, 0.50), Q(-0.30, 0.64), Q(-0.04, 0.72), Q(0.20, 0.78),
            ]
        ),
        // Run 2: Valley Cruiser — scenic green cruiser sweeping from the east shoulder down the sunny basin.
        makeRun(
            name: "Valley Cruiser", shortName: "Valley", difficulty: "Green Circle", glyph: "●",
            accentHex: "#10B981", verticalFt: 1140, distanceMi: 1.9, topSpeedMph: 29, durationSec: 425,
            startElevFt: 10080, endElevFt: 8940, gradeRange: 8...16,
            controlXZ: [
                Q(0.42, -0.26), Q(0.54, -0.06), Q(0.36, 0.10), Q(0.56, 0.28),
                Q(0.34, 0.44), Q(0.48, 0.58), Q(0.36, 0.72), Q(0.24, 0.78),
            ]
        ),
    ]

    // MARK: Mesh Builder

    public struct Mesh: Sendable {
        public var points: [P] = []
        public var normals: [P] = []
        public var triangles: [SIMD3<Int>] = []

        public var box: (low: P, high: P, middle: P, longest: Double) {
            var low = P(repeating: .infinity), high = P(repeating: -.infinity)
            for p in points { low = pointwiseMin(low, p); high = pointwiseMax(high, p) }
            let size = high - low
            return (low, high, (low + high) / 2, max(size.x, size.y, size.z))
        }

        mutating func addVertex(_ p: P, _ n: P) -> Int {
            let idx = points.count
            points.append(p)
            normals.append(n)
            return idx
        }

        mutating func addTriangle(_ a: Int, _ b: Int, _ c: Int) {
            triangles.append(SIMD3(a, b, c))
        }

        mutating func addFlatTriangle(_ a: P, _ b: P, _ c: P) {
            let n = normalize(cross(b - a, c - a))
            let normal = n.x.isFinite ? n : P(0, 1, 0)
            let ia = addVertex(a, normal)
            let ib = addVertex(b, normal)
            let ic = addVertex(c, normal)
            addTriangle(ia, ib, ic)
        }

        mutating func addFlatQuad(_ a: P, _ b: P, _ c: P, _ d: P) {
            addFlatTriangle(a, b, c)
            addFlatTriangle(a, c, d)
        }

        /// Adds a cone standing upright from `base` with height `h` and radius `r`.
        mutating func addCone(base: P, radius r: Double, height h: Double, sides: Int = 6) {
            let apex = base + P(0, h, 0)
            let ring = (0..<sides).map { i -> P in
                let a = Double(i) / Double(sides) * 2 * .pi
                return base + P(cos(a) * r, 0, sin(a) * r)
            }
            for i in 0..<sides {
                let next = (i + 1) % sides
                addFlatTriangle(apex, ring[next], ring[i])
            }
        }

        /// Adds a faceted rocky outcrop pyramid peeking cleanly out of a ridge slope.
        mutating func addCrag(center: P, rx: Double, ry: Double, rz: Double, yaw: Double) {
            let c = cos(yaw), s = sin(yaw)
            func pt(_ lx: Double, _ ly: Double, _ lz: Double) -> P {
                center + P(lx * c - lz * s, ly, lx * s + lz * c)
            }
            let apex = pt(0.08 * rx, ry, -0.06 * rz)
            let sides = 5
            let ring = (0..<sides).map { i -> P in
                let a = Double(i) / Double(sides) * 2 * .pi
                let bump = 0.85 + 0.25 * sin(Double(i) * 2.3)
                return pt(cos(a) * rx * bump, -ry * 0.45, sin(a) * rz * bump)
            }
            for i in 0..<sides {
                let next = (i + 1) % sides
                addFlatTriangle(apex, ring[next], ring[i])
            }
        }

        /// Adds a chalet box with walls and a pitched gable roof in separate meshes.
        mutating func addWalls(base: P, width w: Double, height h: Double, depth d: Double, yaw: Double) {
            let c = cos(yaw), s = sin(yaw)
            func pt(_ lx: Double, _ ly: Double, _ lz: Double) -> P {
                base + P(lx * c - lz * s, ly, lx * s + lz * c)
            }
            let hw = w / 2, hd = d / 2
            let p000 = pt(-hw, 0, -hd), p100 = pt(hw, 0, -hd), p101 = pt(hw, 0, hd), p001 = pt(-hw, 0, hd)
            let p010 = pt(-hw, h, -hd), p110 = pt(hw, h, -hd), p111 = pt(hw, h, hd), p011 = pt(-hw, h, hd)
            addFlatQuad(p001, p101, p111, p011)
            addFlatQuad(p100, p000, p010, p110)
            addFlatQuad(p101, p100, p110, p111)
            addFlatQuad(p000, p001, p011, p010)
        }

        mutating func addGableRoof(base: P, width w: Double, wallH: Double, roofH: Double, depth d: Double, yaw: Double) {
            let c = cos(yaw), s = sin(yaw)
            func pt(_ lx: Double, _ ly: Double, _ lz: Double) -> P {
                base + P(lx * c - lz * s, ly, lx * s + lz * c)
            }
            let hw = w * 0.58, hd = d * 0.58
            let l0 = pt(-hw, wallH, -hd), l1 = pt(-hw, wallH, hd)
            let r0 = pt(hw, wallH, -hd), r1 = pt(hw, wallH, hd)
            let top0 = pt(0, wallH + roofH, -hd), top1 = pt(0, wallH + roofH, hd)
            // Two pitched roof slopes + two gable ends
            addFlatQuad(r1, r0, top0, top1)
            addFlatQuad(l0, l1, top1, top0)
            addFlatTriangle(l1, r1, top1)
            addFlatTriangle(r0, l0, top0)
        }

        public var obj: String {
            func f(_ v: Double) -> String { String(format: "%.4f", v) }
            var lines = ["# Made by tango for the Ski Track 3D example."]
            lines.reserveCapacity(points.count * 2 + triangles.count + 2)
            for p in points { lines.append("v \(f(p.x)) \(f(p.y)) \(f(p.z))") }
            for n in normals { lines.append("vn \(f(n.x)) \(f(n.y)) \(f(n.z))") }
            for t in triangles {
                let a = t.x + 1, b = t.y + 1, c = t.z + 1
                lines.append("f \(a)//\(a) \(b)//\(b) \(c)//\(c)")
            }
            return lines.joined(separator: "\n") + "\n"
        }
    }

    // MARK: Multi-Material Mountain Parts (USDA)

    struct Part: Sendable {
        let name: String
        let materialName: String
        let color: P // linear RGB
        let roughness: Double
        let metallic: Double
        let mesh: Mesh
    }

    private static func distanceToRuns(_ x: Double, _ z: Double) -> Double {
        var best = Double.infinity
        for run in runs {
            for s in run.samples {
                let d = hypot(x - s.pos.x, z - s.pos.z)
                if d < best { best = d }
            }
        }
        return best
    }

    static let mountainParts: [Part] = {
        let gridN = 72
        var heights = [Double](repeating: 0, count: (gridN + 1) * (gridN + 1))
        var normals = [P](repeating: P(0, 1, 0), count: (gridN + 1) * (gridN + 1))
        func idx(_ i: Int, _ j: Int) -> Int { j * (gridN + 1) + i }
        func coord(_ i: Int) -> Double { -1.0 + 2.0 * Double(i) / Double(gridN) }

        for j in 0...gridN {
            let z = coord(j)
            for i in 0...gridN {
                let x = coord(i)
                heights[idx(i, j)] = alpineHeight(x, z)
                normals[idx(i, j)] = alpineNormal(x, z)
            }
        }

        var snow = Mesh()
        var granite = Mesh()
        var pines = Mesh()
        var lodge = Mesh()

        // Continuous, smooth high-resolution alpine snow relief across the entire massif
        // (no stair-stepped grid-aligned color seams; directional light & shadows sculpt every ridge).
        for j in 0...gridN {
            for i in 0...gridN {
                let k = idx(i, j)
                _ = snow.addVertex(P(coord(i), heights[k], coord(j)), normals[k])
            }
        }
        for j in 0..<gridN {
            for i in 0..<gridN {
                let a = idx(i, j), b = idx(i + 1, j), c = idx(i, j + 1), d = idx(i + 1, j + 1)
                snow.addTriangle(a, c, d)
                snow.addTriangle(a, d, b)
            }
        }

        // Subtle low-profile granite ridge outcrops nestled naturally into the steep upper arêtes.
        let crags: [(Double, Double, Double, Double, Double, Double)] = [
            // (x, z, rx, ry, rz, yaw)
            (0.08, -0.34, 0.15, 0.068, 0.11, 0.35),
            (0.20, -0.26, 0.12, 0.056, 0.10, -0.4),
            (-0.46, -0.44, 0.14, 0.064, 0.12, 0.8),
            (-0.66, -0.22, 0.13, 0.058, 0.11, 1.2),
            (0.68, -0.48, 0.13, 0.060, 0.10, -0.7),
            (0.26, -0.54, 0.15, 0.066, 0.12, 0.2),
            (-0.08, -0.58, 0.14, 0.062, 0.11, -0.5),
            (0.76, -0.14, 0.11, 0.048, 0.10, 0.6),
        ]
        for (x, z, rx, ry, rz, yaw) in crags {
            let h = alpineHeight(x, z)
            granite.addCrag(center: P(x, h - 0.018, z), rx: rx, ry: ry, rz: rz, yaw: yaw)
        }

        // Sleek dark-slate topographic cutaway skirt around all 4 sides + flat plinth floor.
        let yBot = plinthBottom
        for i in 0..<gridN {
            let x0 = coord(i), x1 = coord(i + 1)
            let h0 = heights[idx(i, gridN)], h1 = heights[idx(i + 1, gridN)]
            granite.addFlatQuad(P(x0, yBot, 1), P(x1, yBot, 1), P(x1, h1, 1), P(x0, h0, 1))
        }
        for i in 0..<gridN {
            let x0 = coord(i), x1 = coord(i + 1)
            let h0 = heights[idx(i, 0)], h1 = heights[idx(i + 1, 0)]
            granite.addFlatQuad(P(x1, yBot, -1), P(x0, yBot, -1), P(x0, h0, -1), P(x1, h1, -1))
        }
        for j in 0..<gridN {
            let z0 = coord(j), z1 = coord(j + 1)
            let h0 = heights[idx(gridN, j)], h1 = heights[idx(gridN, j + 1)]
            granite.addFlatQuad(P(1, yBot, z1), P(1, yBot, z0), P(1, h0, z0), P(1, h1, z1))
        }
        for j in 0..<gridN {
            let z0 = coord(j), z1 = coord(j + 1)
            let h0 = heights[idx(0, j)], h1 = heights[idx(0, j + 1)]
            granite.addFlatQuad(P(-1, yBot, z0), P(-1, yBot, z1), P(-1, h1, z1), P(-1, h0, z0))
        }
        granite.addFlatQuad(P(-1, yBot, -1), P(1, yBot, -1), P(1, yBot, 1), P(-1, yBot, 1))

        // Clustered alpine evergreen spruce trees along the lower timberline flanks.
        for slot in 0..<220 {
            let u = (Double(slot) * 0.61803398875).truncatingRemainder(dividingBy: 1.0)
            let v = (Double(slot) * 0.38196601125 + 0.27).truncatingRemainder(dividingBy: 1.0)
            let x = -0.90 + u * 1.80
            let z = -0.90 + v * 1.80
            let h = alpineHeight(x, z)
            let n = alpineNormal(x, z)
            guard h < 0.25 && h > -0.02 && n.y > 0.78 else { continue }
            guard distanceToRuns(x, z) > 0.09 else { continue }
            guard hypot(x - 0.24, z - 0.78) > 0.16 else { continue }
            let scale = 0.85 + 0.45 * (Double(slot * 37 % 100) / 100.0)
            let base = P(x, h - 0.008, z)
            pines.addCone(base: base, radius: 0.026 * scale, height: 0.062 * scale, sides: 6)
            pines.addCone(base: base + P(0, 0.032 * scale, 0), radius: 0.019 * scale, height: 0.052 * scale, sides: 6)
        }

        // Base Village Chalets + Summit Gondola Hut (warm timber walls + dark slate gable roofs).
        let baseX = 0.29, baseZ = 0.83
        let baseH = alpineHeight(baseX, baseZ) - 0.006
        lodge.addWalls(base: P(baseX, baseH, baseZ), width: 0.090, height: 0.032, depth: 0.066, yaw: -0.32)
        granite.addGableRoof(base: P(baseX, baseH, baseZ), width: 0.090, wallH: 0.032, roofH: 0.024, depth: 0.066, yaw: -0.32)

        let chalet2X = baseX - 0.095, chalet2Z = baseZ - 0.035
        let chalet2H = alpineHeight(chalet2X, chalet2Z) - 0.006
        lodge.addWalls(base: P(chalet2X, chalet2H, chalet2Z), width: 0.066, height: 0.026, depth: 0.054, yaw: 0.22)
        granite.addGableRoof(base: P(chalet2X, chalet2H, chalet2Z), width: 0.066, wallH: 0.026, roofH: 0.020, depth: 0.054, yaw: 0.22)

        let sumX = -0.25, sumZ = -0.29
        let sumH = alpineHeight(sumX, sumZ) - 0.014
        lodge.addWalls(base: P(sumX, sumH, sumZ), width: 0.062, height: 0.026, depth: 0.050, yaw: 0.45)
        granite.addGableRoof(base: P(sumX, sumH, sumZ), width: 0.062, wallH: 0.026, roofH: 0.018, depth: 0.050, yaw: 0.45)

        return [
            // Cool sculptural snow albedo kept below 1.0 under sunlight so ridges shade crisply without blooming.
            Part(name: "Snow", materialName: "SnowMat", color: P(0.58, 0.67, 0.78), roughness: 0.78, metallic: 0.0, mesh: snow),
            Part(name: "Granite", materialName: "GraniteMat", color: P(0.06, 0.09, 0.14), roughness: 0.86, metallic: 0.06, mesh: granite),
            Part(name: "Pines", materialName: "PineMat", color: P(0.025, 0.13, 0.08), roughness: 0.88, metallic: 0.0, mesh: pines),
            Part(name: "Lodge", materialName: "LodgeMat", color: P(0.46, 0.24, 0.11), roughness: 0.68, metallic: 0.04, mesh: lodge),
        ]
    }()

    /// Self-contained ASCII USD (`.usda`) carrying all 4 alpine meshes and their PBR materials.
    public static let mountainUSDA: String = {
        func f(_ v: Double) -> String { String(format: "%.4f", v) }
        var out = """
        #usda 1.0
        (
            defaultPrim = "AlpineMountain"
            upAxis = "Y"
        )

        def Xform "AlpineMountain"
        {
            def Scope "Materials"
            {

        """
        for part in mountainParts {
            out += """
                    def Material "\(part.materialName)"
                    {
                        token outputs:surface.connect = </AlpineMountain/Materials/\(part.materialName)/Shader.outputs:surface>
                        def Shader "Shader"
                        {
                            uniform token info:id = "UsdPreviewSurface"
                            color3f inputs:diffuseColor = (\(f(part.color.x)), \(f(part.color.y)), \(f(part.color.z)))
                            float inputs:metallic = \(f(part.metallic))
                            float inputs:roughness = \(f(part.roughness))
                            token outputs:surface
                        }
                    }

            """
        }
        out += "    }\n\n"

        for part in mountainParts {
            let m = part.mesh
            guard !m.triangles.isEmpty else { continue }
            let pts = m.points.map { "(\(f($0.x)), \(f($0.y)), \(f($0.z)))" }.joined(separator: ", ")
            let nrms = m.normals.map { "(\(f($0.x)), \(f($0.y)), \(f($0.z)))" }.joined(separator: ", ")
            let counts = Array(repeating: "3", count: m.triangles.count).joined(separator: ", ")
            let indices = m.triangles.map { "\($0.x), \($0.y), \($0.z)" }.joined(separator: ", ")
            out += """
                def Mesh "\(part.name)" (
                    prepend apiSchemas = ["MaterialBindingAPI"]
                )
                {
                    rel material:binding = </AlpineMountain/Materials/\(part.materialName)>
                    int[] faceVertexCounts = [\(counts)]
                    int[] faceVertexIndices = [\(indices)]
                    point3f[] points = [\(pts)]
                    normal3f[] normals = [\(nrms)] (
                        interpolation = "vertex"
                    )
                    uniform token subdivisionScheme = "none"
                }

            """
        }
        out += "}\n"
        return out
    }()

    // MARK: 3D Ski Run Trail Ribbon Meshes

    /// Sweeps a plump rounded 3D ribbon tube along a ski run spline, hugging the snow surface.
    private static func buildRibbon(for run: RunSpec) -> Mesh {
        let steps = 96
        let sides = 8
        let rx = 0.019, ry = 0.013
        var centers: [P] = []
        centers.reserveCapacity(steps + 1)
        for i in 0...steps {
            let t = Double(i) / Double(steps)
            let q = samplePolyline(run.controlXZ, t: t)
            let y = alpineHeight(q.x, q.y) + 0.020
            centers.append(P(q.x, y, q.y))
        }

        var mesh = Mesh()
        var ringStart: [Int] = []
        ringStart.reserveCapacity(steps + 1)

        for i in 0...steps {
            let c = centers[i]
            let prev = centers[max(0, i - 1)]
            let next = centers[min(steps, i + 1)]
            let tangent = normalize(next - prev)
            let up = alpineNormal(c.x, c.z)
            let right = normalize(cross(tangent, up))
            let binormal = normalize(cross(right, tangent))
            let t = Double(i) / Double(steps)
            let taper = 0.72 + 0.28 * sin(min(max(t, 0.02), 0.98) * .pi)
            ringStart.append(mesh.points.count)
            for s in 0..<sides {
                let a = Double(s) / Double(sides) * 2 * .pi
                let ca = cos(a), sa = sin(a)
                let offset = right * (ca * rx * taper) + binormal * (sa * ry * taper)
                let normal = normalize(right * ca + binormal * sa)
                _ = mesh.addVertex(c + offset, normal)
            }
        }

        for i in 0..<steps {
            let r0 = ringStart[i], r1 = ringStart[i + 1]
            for s in 0..<sides {
                let sNext = (s + 1) % sides
                let a = r0 + s, b = r0 + sNext, c = r1 + sNext, d = r1 + s
                mesh.addTriangle(a, c, b)
                mesh.addTriangle(a, d, c)
            }
        }
        let firstTangent = normalize(centers[1] - centers[0])
        let startCenter = mesh.addVertex(centers[0], -firstTangent)
        for s in 0..<sides {
            mesh.addTriangle(startCenter, ringStart[0] + s, ringStart[0] + (s + 1) % sides)
        }
        let lastTangent = normalize(centers[steps] - centers[steps - 1])
        let endCenter = mesh.addVertex(centers[steps], lastTangent)
        for s in 0..<sides {
            mesh.addTriangle(endCenter, ringStart[steps] + (s + 1) % sides, ringStart[steps] + s)
        }
        return mesh
    }

    public static let runMeshes: [Mesh] = runs.map { buildRibbon(for: $0) }
}
