import AppKit
import AVFoundation
import Testing
import PaperEngine
import PaperModel
@testable import PaperEditor

@Suite struct RecordingTouchTests {
    private func event(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.mouseEvent(
            with: type, location: NSPoint(x: x, y: y), modifierFlags: flags, timestamp: 0, windowNumber: 0,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        )!
    }

    private func viewer(_ document: PaperModel.Document = PaperModel.Document()) -> ViewerView {
        let view = ViewerView(store: DocumentStore(package: DocumentPackage(document: document)))
        view.fillsWindow = true
        view.frame = NSRect(x: 0, y: 0, width: 390, height: 844)
        view.layoutSubtreeIfNeeded()
        return view
    }

    private func movie() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("touch-\(UUID().uuidString.prefix(8)).mov")
    }

    @Test func aRecordingShowsFingersWhileTheyTouchAndFadesThemOut() async throws {
        let view = viewer()
        let url = movie()
        try view.startRecording(to: url, wallClock: false, touches: true)
        #expect(view.recordedTouches(advancing: 0).isEmpty)

        // A pointer that only rests over the Viewer is not a touch.
        view.mouseMoved(with: event(.mouseMoved, 100, 300))
        #expect(view.recordedTouches(advancing: 0).isEmpty)

        view.mouseDown(with: event(.leftMouseDown, 100, 300))
        #expect(view.recordedTouches(advancing: 0) == [.init(position: CGPoint(x: 100, y: 300), opacity: 1)])
        view.mouseDragged(with: event(.leftMouseDragged, 140, 320))
        #expect(view.recordedTouches(advancing: 0).first?.position == CGPoint(x: 140, y: 320))

        view.mouseUp(with: event(.leftMouseUp, 140, 320))
        let justLifted = view.recordedTouches(advancing: ViewerView.touchLinger / 2)
        #expect(justLifted == [.init(position: CGPoint(x: 140, y: 320), opacity: 1)])
        let fading = view.recordedTouches(advancing: ViewerView.touchLinger)
        #expect(abs((fading.first?.opacity ?? 0) - 0.5) < 0.001)
        #expect(view.recordedTouches(advancing: 0).isEmpty)

        // Two fingers: both are in the picture.
        view.mouseDown(with: event(.leftMouseDown, 245, 422, .option))
        #expect(view.recordedTouches(advancing: 0).map(\.position) == [CGPoint(x: 245, y: 422), CGPoint(x: 145, y: 422)])
        view.mouseUp(with: event(.leftMouseUp, 245, 422, .option))
        #expect(view.recordedTouches(advancing: 1).count == 2)
        _ = await view.stopRecording()
        try? FileManager.default.removeItem(at: url)
    }

    @Test func touchesCanBeLeftOut() async throws {
        let view = viewer()
        let url = movie()
        try view.startRecording(to: url, wallClock: false, touches: false)
        view.mouseDown(with: event(.leftMouseDown, 100, 300))
        #expect(view.recordedTouches(advancing: 0).isEmpty)
        view.mouseUp(with: event(.leftMouseUp, 100, 300))
        #expect(view.recordedTouches(advancing: 0).isEmpty)
        _ = await view.stopRecording()
        try? FileManager.default.removeItem(at: url)

        // Out of a recording nothing lingers either.
        view.mouseDown(with: event(.leftMouseDown, 100, 300))
        view.mouseUp(with: event(.leftMouseUp, 100, 300))
        #expect(view.recordedTouches(advancing: 0).isEmpty)
    }

    /// The color in the middle of a recorded tap, a few frames in. The screen is white.
    private func tappedPixel(touches: Bool) async throws -> (red: Int, green: Int, blue: Int) {
        let view = viewer()
        let url = movie()
        defer { try? FileManager.default.removeItem(at: url) }
        try view.startRecording(to: url, wallClock: false, touches: touches)
        view.advance(by: 1.0 / 60.0)
        view.tap(at: Point2(x: 195, y: 422))
        for _ in 0..<30 { view.advance(by: 1.0 / 60.0) }
        #expect(await view.stopRecording() != nil)

        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let image = try await generator.image(at: CMTime(seconds: 3.0 / 60.0, preferredTimescale: 600)).image
        let bitmap = NSBitmapImageRep(cgImage: image)
        let color = try #require(bitmap.colorAt(x: image.width / 2, y: image.height / 2)?.usingColorSpace(.sRGB))
        return (Int(color.redComponent * 255), Int(color.greenComponent * 255), Int(color.blueComponent * 255))
    }

    @Test func theMovieItselfHasTheFingerInItOrNot() async throws {
        let with = try await tappedPixel(touches: true)
        let without = try await tappedPixel(touches: false)
        // White screen: untouched it stays white, touched it is greyed by the finger.
        #expect(without.red > 245 && without.green > 245 && without.blue > 245)
        #expect(with.red < 225 && with.red > 100)
    }

    private func renderLayer2x(_ layer: CALayer, size: CGSize) -> NSBitmapImageRep? {
        let scale: CGFloat = 2
        let width = max(Int(size.width * scale), 2)
        let height = max(Int(size.height * scale), 2)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil, width: width, height: height,
                  bitsPerComponent: 8, bytesPerRow: 0, space: space,
                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
              ) else { return nil }
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: scale, y: scale)
        layer.render(in: context)
        return context.makeImage().map { NSBitmapImageRep(cgImage: $0) }
    }

    private func pixelsMatch(_ lhs: NSColor, _ rhs: NSColor, tolerance: CGFloat = 0.02) -> Bool {
        abs(lhs.redComponent - rhs.redComponent) <= tolerance
            && abs(lhs.greenComponent - rhs.greenComponent) <= tolerance
            && abs(lhs.blueComponent - rhs.blueComponent) <= tolerance
    }

    @Test func aRecordingDuringAgentReplayLeavesOutTheAgentBadge() async throws {
        func verifyCleanCapture(on view: ViewerView, baseline: NSBitmapImageRep, isTapFrame: Bool, touches: Bool) throws {
            #expect(view.showsAgentBadge)
            if isTapFrame { #expect(!view.agentFingerPositions.isEmpty) }
            let badgeFrame = view.agentBadgeFrame
            #expect(!badgeFrame.isEmpty)

            var renderedBitmap: NSBitmapImageRep?
            view.withCleanCaptureLayer { layer in
                #expect(!view.showsAgentBadge)
                if isTapFrame {
                    #expect(!view.agentFingerPositions.isEmpty == touches)
                }
                renderedBitmap = renderLayer2x(layer, size: view.bounds.size)
            }

            #expect(view.showsAgentBadge)
            if isTapFrame { #expect(!view.agentFingerPositions.isEmpty) }

            let bitmap = try #require(renderedBitmap)
            #expect(bitmap.pixelsWide == baseline.pixelsWide)
            #expect(bitmap.pixelsHigh == baseline.pixelsHigh)
            let viewBounds = view.bounds
            let scaleX = CGFloat(bitmap.pixelsWide) / viewBounds.width
            let scaleY = CGFloat(bitmap.pixelsHigh) / viewBounds.height
            let minX = max(0, Int(floor(badgeFrame.minX * scaleX)))
            let maxX = min(bitmap.pixelsWide - 1, Int(ceil(badgeFrame.maxX * scaleX)))
            let minY = max(0, Int(floor((viewBounds.height - badgeFrame.maxY) * scaleY)))
            let maxY = min(bitmap.pixelsHigh - 1, Int(ceil((viewBounds.height - badgeFrame.minY) * scaleY)))
            let columns = [minX + 4, (minX + maxX) / 2, maxX - 4].map { min(max($0, minX), maxX) }
            let rows = Array(stride(from: minY, through: maxY, by: 2)) + [maxY]
            // Top-center badge rectangle must match the pre-replay clean capture during recording.
            for x in columns {
                for y in rows {
                    let pixel = try #require(bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                    let basePixel = try #require(baseline.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                    #expect(pixelsMatch(pixel, basePixel))
                }
            }
            if isTapFrame {
                let cx = bitmap.pixelsWide / 2
                let cy = bitmap.pixelsHigh / 2
                let tapPixel = try #require(bitmap.colorAt(x: cx, y: cy)?.usingColorSpace(.sRGB))
                let baseCenter = try #require(baseline.colorAt(x: cx, y: cy)?.usingColorSpace(.sRGB))
                if touches {
                    // Accent-tinted agent finger stays visible over the baseline when recording touches.
                    #expect(!pixelsMatch(tapPixel, baseCenter, tolerance: 0.05))
                } else {
                    #expect(pixelsMatch(tapPixel, baseCenter))
                }
            }
        }

        for touches in [true, false] {
            let view = viewer()
            let url = movie()
            defer { try? FileManager.default.removeItem(at: url) }
            try view.startRecording(to: url, wallClock: false, touches: touches)
            view.advance(by: 1.0 / 60.0)
            var baselineBitmap: NSBitmapImageRep?
            view.withCleanCaptureLayer { layer in
                baselineBitmap = renderLayer2x(layer, size: view.bounds.size)
            }
            let baseline = try #require(baselineBitmap)
            let center = Point2(x: view.bounds.width / 2, y: view.bounds.height / 2)
            view.replay([.tap(center), .wait(0.5)])
            var t = 1.0 / 60.0
            var tapSampleTime: Double?
            var checkedTap = false
            var checkedWait = false
            var frames = 0
            while view.isReplaying, frames < 600 {
                frames += 1
                view.advance(by: 1.0 / 60.0)
                t += 1.0 / 60.0
                if !checkedTap, !view.agentFingerPositions.isEmpty {
                    try verifyCleanCapture(on: view, baseline: baseline, isTapFrame: true, touches: touches)
                    tapSampleTime = t
                    checkedTap = true
                } else if !checkedWait, let firstTime = tapSampleTime, t - firstTime >= 0.25 {
                    try verifyCleanCapture(on: view, baseline: baseline, isTapFrame: false, touches: touches)
                    checkedWait = true
                }
            }
            #expect(!view.isReplaying)
            #expect(checkedTap && checkedWait)
            #expect(await view.stopRecording() != nil)
        }
    }

    @Test func cleanCaptureRestoresBadgeVisibilityAfterEarlyReturn() {
        let view = viewer()
        let center = Point2(x: view.bounds.width / 2, y: view.bounds.height / 2)
        view.replay([.tap(center), .wait(0.2)])
        view.advance(by: 1.0 / 60.0)
        #expect(view.showsAgentBadge)
        view.withCleanCaptureLayer { _ in
            #expect(!view.showsAgentBadge)
            return
        }
        #expect(view.showsAgentBadge)
    }

    @Test func touchesAreShownUnlessTheSettingSaysOtherwise() {
        let defaults = UserDefaults.standard
        let before = defaults.object(forKey: ViewerView.recordsTouchesKey)
        defer { defaults.set(before, forKey: ViewerView.recordsTouchesKey) }
        defaults.removeObject(forKey: ViewerView.recordsTouchesKey)
        #expect(ViewerView.recordsTouchesByDefault)
        defaults.set(false, forKey: ViewerView.recordsTouchesKey)
        #expect(!ViewerView.recordsTouchesByDefault)
    }
}
