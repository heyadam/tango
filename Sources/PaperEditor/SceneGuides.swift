import PaperEngine
import PaperModel
import SwiftUI
import simd

/// Draw guides over the editor's preview only. Read the last tick without
/// advancing a gesture, running a patch or changing the prototype's camera.
struct SceneGuides: View {
    let scene: SceneUse
    let size: Size2
    let store: DocumentStore

    private typealias V = SIMD3<Float>

    var body: some View {
        let space = SceneSpace(scene)
        let paths = outlines()
        return Canvas { context, bounds in
            context.stroke(Path(CGRect(origin: .zero, size: bounds).insetBy(dx: 1, dy: 1)), with: .color(.white.opacity(0.6)))
            func project(_ v: V) -> CGPoint? {
                guard let p = SceneMath.screenPoint(v, in: scene, size: size), p.x.isFinite, p.y.isFinite else { return nil }
                return CGPoint(x: p.x, y: p.y)
            }
            if let target = project(SceneMath.cameraTarget(of: scene)) {
                context.draw(Text(Image(systemName: "scope")).foregroundStyle(.white), at: target)
            }
            for light in scene.objects where light.shape == .light {
                guard let pose = space[light.id], pose.visible else { continue }
                let p = pose.world[3]
                if let center = project(V(p.x,p.y,p.z)) {
                    context.draw(Text(Image(systemName: "sun.max.fill")).foregroundStyle(.yellow), at: center)
                    context.draw(Text(light.name).font(.caption).foregroundStyle(.yellow),
                                 at: CGPoint(x: center.x, y: center.y + 18))
                }
            }
            for (line, color) in paths {
                var path = Path(), connected = false
                for v in line {
                    guard let p = project(v) else { connected = false; continue }
                    if connected { path.addLine(to: p) } else { path.move(to: p) }
                    connected = true
                }
                context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 1.5, dash: [5, 3]))
            }
        }.allowsHitTesting(false)
    }

    private func outlines() -> [([V], Color)] {
        var result: [([V], Color)] = []
        for node in store.document.graph.nodes where node.kind == "path3D" || node.kind == "collider3D" {
            func input(_ name: String) -> Value {
                store.runtime?.inputValue(.init(node: node.id, port: name)) ?? node.inputs[name]
                    ?? store.registry.definition(node.kind)?.inputs.first { $0.id == name }?.defaultValue ?? .number(0)
            }
            func vector(_ name: String) -> V {
                let a = input(name).arrayValue
                guard a.count >= 3 else { return .zero }
                return V(Float(a[0].numberValue), Float(a[1].numberValue), Float(a[2].numberValue))
            }
            if node.kind == "path3D" {
                let a = vector("start"), b = vector("first"), c = vector("second"), d = vector("end")
                var points: [V] = []
                for i in 0...48 {
                    let t = Float(i) / 48, u = 1 - t
                    let left = a * (u*u*u) + b * (3*t*u*u)
                    let right = c * (3*t*t*u) + d * (t*t*t)
                    points.append(left + right)
                }
                result.append((points, .cyan))
                continue
            }
            let center = vector("center"), half = abs(vector("size")) / 2
            let shape = input("shape").textValue
            func line(_ a: V, _ b: V) { result.append(([center + a, center + b], .orange)) }
            if shape == "Plane" {
                let n = simd_normalize(vector("normal"))
                let x = simd_normalize(simd_cross(n, abs(n.y) < 0.9 ? V(0,1,0) : V(1,0,0)))
                let y = simd_cross(x,n)
                for i in -2...2 {
                    let p = Float(i) / 2
                    line(x * p - y, x * p + y)
                    line(y * p - x, y * p + x)
                }
            } else if shape == "Box" {
                for i in 0..<3 {
                    for x: Float in [-1,1] {
                        for y: Float in [-1,1] {
                            var start = V.zero
                            start[(i+1)%3] = x
                            start[(i+2)%3] = y
                            var end = start
                            start[i] = -1
                            end[i] = 1
                            line(start * half, end * half)
                        }
                    }
                }
            } else {
                let radius = Float(input("radius").numberValue)
                let span = shape == "Capsule" ? max(half.y - radius, 0) : 0
                for i in 0..<3 {
                    var ring: [V] = []
                    for j in 0...64 {
                        let angle = Float(j) * .pi / 32
                        var p = V.zero
                        p[i] = cos(angle) * radius
                        p[(i+1)%3] = sin(angle) * radius
                        if i != 2 { p.y += p.y < 0 ? -span : span }
                        ring.append(center + p)
                    }
                    result.append((ring, .orange))
                }
            }
        }
        return result
    }
}
