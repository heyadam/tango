import AppKit
import Foundation
import PaperEngine
import PaperGallery
import PaperModel
@testable import PaperRender
import QuartzCore
import Testing

/// A busy frame split into the runtime's tick and the renderer's
/// sync, for every gallery example. `FRAME_PERF=1` prints microseconds for each.
@Suite struct FramePerformanceTests {
    @Test func tickAgainstRender() {
        let environment = ProcessInfo.processInfo.environment
        guard environment["FRAME_PERF"] != nil else { return }
        let only = environment["FRAME_PERF_ONLY"].map { Set($0.split(separator: ",").map(String.init)) }
        let frames = environment["FRAME_PERF_FRAMES"].flatMap { Int($0) } ?? 600
        let mode = environment["FRAME_PERF_MODE"] ?? "both"
        var lines: [String] = []
        var tickTotal = 0.0, renderTotal = 0.0
        for item in Gallery.items where only?.contains(item.id) ?? true {
            let document = item.make()
            let runtime = Runtime(document: document)
            let renderer = LayerRenderer()
            renderer.contentsScale = 2
            renderer.waitsForGPU = false
            let size = document.screen.value(.size).sizeValue
            renderer.rootLayer.bounds = CGRect(x: 0, y: 0, width: size.width, height: size.height)
            for _ in 0..<12 {
                runtime.tick(dt: 1.0 / 60)
                renderer.render(runtime.resolved)
            }
            var views = 0
            func count(_ node: ResolvedLayer) { views += 1; node.children.forEach(count) }
            count(runtime.resolved)
            var tick = 0.0, render = 0.0
            var down = false
            for frame in 0..<frames {
                let t = Double(frame) / 60
                let point = Point2(x: size.width * (0.5 + 0.3 * sin(t * 2.1)), y: size.height * (0.5 + 0.3 * sin(t * 1.3)))
                if frame % 90 == 0 {
                    if down { runtime.send(.touchUp(point)) }
                    runtime.send(.touchDown(point))
                    down = true
                } else {
                    runtime.send(.touchMoved(point))
                }
                let a = CACurrentMediaTime()
                if mode != "render" { runtime.tick(dt: 1.0 / 60) }
                let b = CACurrentMediaTime()
                if mode != "tick" {
                    renderer.render(runtime.resolved)
                    CATransaction.flush()
                }
                let c = CACurrentMediaTime()
                tick += b - a
                render += c - b
            }
            // Left alone, does it come to rest?
            runtime.send(.touchUp(Point2(x: size.width / 2, y: size.height / 2)))
            var rests = false
            for _ in 0..<600 where !rests { rests = !runtime.tick(dt: 1.0 / 60) }
            let tickUs = tick / Double(frames) * 1e6, renderUs = render / Double(frames) * 1e6
            tickTotal += tickUs
            renderTotal += renderUs
            lines.append("\(item.id)\tviews \(views)\ttick \(Int(tickUs))\trender \(Int(renderUs))\t\(rests ? "rests" : "never rests")")
        }
        print("FRAME_PERF tick \(Int(tickTotal)) us, render \(Int(renderTotal)) us\n" + lines.joined(separator: "\n"))
    }
}
