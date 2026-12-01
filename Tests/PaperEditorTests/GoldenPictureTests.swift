import AppKit
import Foundation
import ImageIO
import Metal
import QuartzCore
import PaperEngine
import PaperGallery
import PaperHost
import PaperModel
import Testing
import UniformTypeIdentifiers
@testable import PaperEditor

/// Every gallery example drawn by the real renderer at three moments of the session
/// `GoldenFrameTests` plays (`GoldenSession`, the brief one: at the start, in the middle
/// of a drag, and at the end, after a pinch and after each view a patch reads touches of
/// has been hovered over, dragged and tapped), compared with the pictures in
/// `Tests/Fixtures/golden/pictures`. Between the frames looked at the renderer is given
/// every eighth frame (`drawEvery`), so what it keeps from one frame to the next, and
/// brings up to date, is part of what is checked. A change to the renderer that is meant to change nothing
/// passes this untouched; one that is meant to change a picture records again, and the
/// pictures that changed show in the commit:
///
///     GOLDEN_RECORD=1 swift test --filter GoldenPictureTests
///
/// `GOLDEN_ONLY=list,kit` draws only those. A picture that differs is written with the
/// recorded one and a picture of where they differ to `.build/golden-failures`.
///
/// The pictures are four tenths of the screen's points each way (161 by 350 for a phone)
/// so that they stay small. They are compared with a small allowance (`allowance`) rather than exactly:
/// text is antialiased and shader and scene views are drawn by the GPU, neither to the
/// last bit the same everywhere. On another machine even that is too strict, so the
/// recording says which it was made on (`probe.txt`: which fonts it had and how a text
/// measured in them, by Core Text alone as `GoldenProbe` says, and the GPU's name) and
/// anywhere else the comparison is skipped, and says so once with the line that differs.
@Suite struct GoldenPictureTests {
    static let fixtures = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Fixtures/golden/pictures")
    static let failures = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent(".build/golden-failures")

    /// Pixels of a picture for each point of the screen, each way.
    static let scale = 0.4

    /// How far a picture may be from the recorded one. A pixel is far when a channel is
    /// more than `far` of 255 away; at most `mostFar` of the pixels may be, and the mean
    /// distance of a channel may be at most `mostMean` of 255. On the machine that
    /// recorded, every picture came out the same to the bit run after run, so this is
    /// room for an update of the system, not for the renderer: a view moved by a point, a
    /// shadow gone or a text in another weight is far outside it. `GOLDEN_PRINT=1` says
    /// how far each picture that is not the same to the bit is.
    static let allowance = (far: 12, mostFar: 0.0005, mostMean: 0.1)

    /// Which frames of the session are drawn, besides the ones looked at: every one would
    /// take a minute and more for the whole gallery (the scenes are ray traced), and every
    /// test waits on these.
    static let drawEvery = ProcessInfo.processInfo.environment["GOLDEN_DRAW_EVERY"].flatMap { Int($0) } ?? 8

    /// The moments of the session that are pictured.
    static let looks: Set<String> = ["start", "drag across", "end"]

    // MARK: Drawing

    /// The session played on a host with no window, as `ViewerSnapshot` makes one, and a
    /// picture taken wherever the session says to look.
    static func pictures(of item: GalleryItem) async -> [(name: String, picture: CGImage)] {
        let document = item.make()
        let host = ViewerSnapshot.host(of: document, assets: item.assets(), registry: .standard, margin: 0, startScreen: nil)
        var session = GoldenSession(document, brief: true)
        var pictures: [(String, CGImage)] = []
        var count = 0
        // Where the time goes, for `GOLDEN_PRINT`: frames only run, frames drawn, pictures.
        var spent = (ran: 0.0, drew: 0.0, looked: 0.0)
        while let frame = session.next(host.runtime.resolved) {
            // Every test of this target runs on the main actor, and some of them wait
            // there for a pipe or a socket with a time limit: held for the whole session,
            // example after example, it made those give up. So it is let go every frame.
            await Task.yield()
            for event in frame.events { host.runtime.send(event) }
            count += 1
            let began = CACurrentMediaTime()
            if let look = frame.look, looks.contains(look) {
                host.step(dt: GoldenSession.frameLength)
                // What a turn of the run loop does in the app: a text whose words changed
                // is drawn again. Without it a text is pictured as it was drawn last, which
                // may be some frames ago, or not, from one run to the next.
                CATransaction.flush()
                if let picture = host.picture(scale: scale) { pictures.append(("\(pictures.count + 1) \(look)", picture)) }
                spent.looked += CACurrentMediaTime() - began
            } else if count % drawEvery == 0 {
                // As a display link draws: without waiting for the GPU.
                host.step(dt: GoldenSession.frameLength, waits: false)
                CATransaction.flush()
                spent.drew += CACurrentMediaTime() - began
            } else {
                host.runtime.tick(dt: GoldenSession.frameLength)
                spent.ran += CACurrentMediaTime() - began
            }
        }
        if ProcessInfo.processInfo.environment["GOLDEN_PRINT"] != nil {
            print("GOLDEN time \(item.id): \(count) frames, \(Int(spent.ran * 1000)) ms run, \(Int(spent.drew * 1000)) ms drawn, \(Int(spent.looked * 1000)) ms pictured")
        }
        return pictures
    }

    /// A picture's pixels, four bytes each, red first.
    struct Pixels {
        var width: Int
        var height: Int
        var bytes: [UInt8]

        init?(_ image: CGImage) {
            width = image.width
            height = image.height
            bytes = [UInt8](repeating: 0, count: width * height * 4)
            let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
                guard let context = CGContext(
                    data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                    bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ) else { return false }
                context.interpolationQuality = .none
                context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
                return true
            }
            guard drawn else { return nil }
        }
    }

    struct Difference {
        /// The share of pixels with a channel more than `allowance.far` away.
        var far: Double
        /// The mean distance of a channel, of 255.
        var mean: Double
        /// The largest distance of any channel.
        var most: Int
        /// The box round the far pixels, in pixels from the top left.
        var box: CGRect?

        var isAllowed: Bool { far <= allowance.mostFar && mean <= allowance.mostMean }
    }

    static func difference(_ a: Pixels, _ b: Pixels) -> Difference? {
        guard a.width == b.width, a.height == b.height else { return nil }
        if a.bytes == b.bytes { return Difference(far: 0, mean: 0, most: 0, box: nil) }
        var far = 0, sum = 0, most = 0
        var (left, top, right, bottom) = (Int.max, Int.max, -1, -1)
        a.bytes.withUnsafeBufferPointer { x in
            b.bytes.withUnsafeBufferPointer { y in
                for pixel in 0..<(a.width * a.height) {
                    var worst = 0
                    for channel in 0..<4 {
                        let distance = abs(Int(x[pixel * 4 + channel]) - Int(y[pixel * 4 + channel]))
                        sum += distance
                        if distance > worst { worst = distance }
                    }
                    if worst > most { most = worst }
                    if worst > allowance.far {
                        far += 1
                        let (column, row) = (pixel % a.width, pixel / a.width)
                        left = min(left, column); right = max(right, column)
                        top = min(top, row); bottom = max(bottom, row)
                    }
                }
            }
        }
        let count = Double(a.width * a.height)
        return Difference(
            far: Double(far) / count, mean: Double(sum) / (count * 4), most: most,
            box: right >= 0 ? CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1) : nil
        )
    }

    /// Where two pictures differ: white where a pixel is far, grey by how far elsewhere.
    static func map(_ a: Pixels, _ b: Pixels) -> CGImage? {
        var bytes = [UInt8](repeating: 255, count: a.width * a.height * 4)
        for pixel in 0..<(a.width * a.height) {
            var worst = 0
            for channel in 0..<4 { worst = max(worst, abs(Int(a.bytes[pixel * 4 + channel]) - Int(b.bytes[pixel * 4 + channel]))) }
            let shade = worst > allowance.far ? 255 : UInt8(min(worst * 10, 160))
            (bytes[pixel * 4], bytes[pixel * 4 + 1], bytes[pixel * 4 + 2]) = (shade, shade, shade)
        }
        return bytes.withUnsafeMutableBytes { buffer in
            CGContext(
                data: buffer.baseAddress, width: a.width, height: a.height, bitsPerComponent: 8, bytesPerRow: a.width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )?.makeImage()
        }
    }

    static func png(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    static func image(at file: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    /// What tells the machine that recorded from another: which fonts it has and how a
    /// text measures in them, by Core Text alone (`GoldenProbe`: never by Tango's own
    /// measuring or drawing, whose changes this suite is here to catch), and which GPU
    /// draws shader and scene views.
    static func probe() -> String {
        GoldenProbe.text() + "gpu " + (MTLCreateSystemDefaultDevice()?.name ?? "none") + "\n"
    }

    /// Whether this is the machine that recorded. The first time it is asked and it is
    /// not, it says so, once, with the first line that differs, so a skip is never silent.
    static let isRecordersMachine: Bool = {
        let (recorded, here) = ((try? String(contentsOf: probeFile, encoding: .utf8)) ?? "(no probe.txt)", probe())
        guard recorded != here else { return true }
        print("""
            GoldenPictureTests: not compared, this is not the machine the pictures were recorded on: \
            \(GoldenProbe.firstDifference(recorded: recorded, here: here))
            """)
        return false
    }()

    static let probeFile = fixtures.appendingPathComponent("probe.txt")

    static func file(_ id: String, _ name: String) -> URL {
        fixtures.appendingPathComponent("\(id).\(name.replacingOccurrences(of: " ", with: "-")).png")
    }

    // MARK: The tests

    nonisolated static var examples: [String] {
        let only = ProcessInfo.processInfo.environment["GOLDEN_ONLY"].map { Set($0.split(separator: ",").map(String.init)) }
        return Gallery.items.map(\.id).filter { only?.contains($0) ?? true }
    }

    static var isRecording: Bool { ProcessInfo.processInfo.environment["GOLDEN_RECORD"] != nil }

    /// One example at a time: together they would each keep a renderer, and its scenes
    /// and surfaces on the GPU, for as long as all of them take.
    @Test(.serialized, arguments: examples) func anExampleIsDrawnAsRecorded(id: String) async throws {
        let item = try #require(Gallery.items.first { $0.id == id })
        if Self.isRecording {
            try FileManager.default.createDirectory(at: Self.fixtures, withIntermediateDirectories: true)
            try Self.probe().write(to: Self.probeFile, atomically: true, encoding: .utf8)
        } else if !Self.isRecordersMachine {
            // Another machine: its text and its GPU do not draw to within the allowance
            // of the recorder's (see the suite's comment). Said once, for every example.
            return
        }
        let pictures = await Self.pictures(of: item)
        #expect(pictures.count == Self.looks.count, "\(id): a picture for each moment looked at")
        for (name, picture) in pictures {
            let file = Self.file(id, name)
            if Self.isRecording {
                try #require(Self.png(picture)).write(to: file, options: .atomic)
                continue
            }
            let recorded = try #require(Self.image(at: file), "\(id): no picture recorded for \(name)")
            let was = try #require(Self.Pixels(recorded))
            let now = try #require(Self.Pixels(picture))
            guard let difference = Self.difference(was, now) else {
                Issue.record("\(id), \(name): the picture is \(now.width) by \(now.height); recorded: \(was.width) by \(was.height)")
                continue
            }
            if ProcessInfo.processInfo.environment["GOLDEN_PRINT"] != nil, difference.most > 0 {
                print("GOLDEN \(id) \(name): far \(difference.far), mean \(difference.mean), most \(difference.most)")
            }
            guard !difference.isAllowed else { continue }
            // Left where a person can look at them.
            try? FileManager.default.createDirectory(at: Self.failures, withIntermediateDirectories: true)
            let stem = file.deletingPathExtension().lastPathComponent
            try? Self.png(picture)?.write(to: Self.failures.appendingPathComponent("\(stem).played.png"))
            try? Self.png(recorded)?.write(to: Self.failures.appendingPathComponent("\(stem).recorded.png"))
            if let map = Self.map(was, now) { try? Self.png(map)?.write(to: Self.failures.appendingPathComponent("\(stem).difference.png")) }
            let box = difference.box.map { " inside x \(Int($0.minX))...\(Int($0.maxX)), y \(Int($0.minY))...\(Int($0.maxY)) of the picture" } ?? ""
            Issue.record("""
                \(id) is no longer drawn as recorded at "\(name)": \(String(format: "%.2f", difference.far * 100))% of the pixels \
                are far from the recorded ones\(box) (allowed: \(Self.allowance.mostFar * 100)%), a channel is \
                \(String(format: "%.3f", difference.mean)) of 255 away on average (allowed: \(Self.allowance.mostMean)) and \
                \(difference.most) at most. See \(Self.failures.path)/\(stem).*.png
                """)
        }
    }

    /// Nothing recorded is left behind for an example that is gone.
    @Test func thereArePicturesForEveryExampleAndNoOther() throws {
        guard !Self.isRecording else { return }
        let files = try FileManager.default.contentsOfDirectory(atPath: Self.fixtures.path).filter { $0.hasSuffix(".png") }
        let examples = Set(files.map { String($0.prefix { $0 != "." }) })
        #expect(examples == Set(Gallery.items.map(\.id)))
        #expect(files.count == Gallery.items.count * Self.looks.count)
    }

    /// The comparison itself: the same picture is no distance away, antialiasing's worth
    /// of difference is allowed, and a view moved by one point is not.
    @Test func aPictureThatDiffersIsFound() throws {
        let item = try #require(Gallery.items.first { $0.id == "card" })
        var document = item.make()
        func picture(_ document: PaperModel.Document) throws -> Pixels {
            let host = ViewerSnapshot.host(of: document, assets: [:], registry: .standard, margin: 0, startScreen: nil)
            let picture = try #require(host.picture(scale: Self.scale))
            return try #require(Pixels(picture))
        }
        let first = try picture(document)
        let same = try #require(Self.difference(first, try picture(document)))
        #expect(same.isAllowed)
        // One view of it, a white row with a picture and two texts in it, one point lower.
        let index = try #require(document.screen.children.firstIndex { $0.name == "Row" })
        var place = document.screen.children[index].value(.position).pointValue
        place.y += 1
        document.screen.children[index].properties[.position] = .point(place)
        let moved = try #require(Self.difference(first, try picture(document)))
        #expect(!moved.isAllowed)
        #expect(moved.box != nil)
    }
}
