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
