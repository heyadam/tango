import CoreText
import Foundation
import Testing
import PaperModel
@testable import PaperEngine
@testable import PaperGallery

/// Every gallery example played through one fixed session, and every frame of it compared
/// with how it played when `Tests/Fixtures/golden/frames` was recorded: the whole resolved
/// tree, value for value, and whether the runtime wanted another frame. Nothing is rounded:
/// a number is written the way Swift prints a `Double`, which is the shortest text that
/// reads back as exactly the same bits. A change to the engine that is meant to change
/// nothing (making it faster) passes this untouched; one that is meant to change how
/// something plays records again and shows the difference in the commit:
///
///     GOLDEN_RECORD=1 swift test --filter GoldenFrameTests
///
/// `GOLDEN_ONLY=list,kit` plays only those. A recording is text, kept compressed (zlib:
/// uncompressed they are megabytes, most of it a few numbers changing every frame).
/// `GOLDEN_OUT=<folder>` writes how each example plays now as that text, to read or to
/// compare by hand; a recording itself reads with
/// `python3 -c "import sys,zlib;sys.stdout.buffer.write(zlib.decompress(open(sys.argv[1],'rb').read(),-15))" card.frames.txt.z`.
///
/// Text is measured by Core Text, so a machine whose fonts measure differently lays out
/// differently. `probe.txt` beside the recordings says which fonts the recorder had and
/// how a text measured in them (`GoldenProbe`, made with Core Text alone, never with
/// Tango's own measuring, so a change to that fails here rather than being taken for
/// another machine); where that comes out differently the comparison is skipped and a line
/// says why, since every number after a text could differ. On the machine that recorded,
/// and on any with the same fonts, the comparison is exact. (Recordings made before the
/// probe had a file of its own still carry a `probe` line; it is not read.)
@Suite struct GoldenFrameTests {
    static let fixtures = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Fixtures/golden/frames")

    static let frameLength = GoldenSession.frameLength

    // MARK: Writing a frame down

    static func escaped(_ text: String) -> String {
        var out = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\t": out += "\\t"
            case "\r": out += "\\r"
            default:
                if scalar.value < 0x20 { out += "\\u{\(String(scalar.value, radix: 16))}" } else { out.unicodeScalars.append(scalar) }
            }
        }
        return out + "\""
    }

    /// A value as text: exact (see the suite's comment), and the same in every process, so
    /// an object's keys are in order.
    static func text(_ value: Value) -> String {
        switch value {
        case let .number(number): "\(number)"
        case let .bool(flag): flag ? "true" : "false"
        case let .pulse(flag): flag ? "pulse!" : "pulse"
        case let .text(text): escaped(text)
        case let .color(color): "rgba(\(color.red),\(color.green),\(color.blue),\(color.alpha))"
        case let .point(point): "(\(point.x),\(point.y))"
        case let .size(size): "<\(size.width),\(size.height)>"
        case let .array(items): "[" + items.map(text).joined(separator: ",") + "]"
        case let .object(fields):
            "{" + fields.sorted { $0.key < $1.key }.map { escaped($0.key) + ":" + text($0.value) }.joined(separator: ",") + "}"
        }
    }

    static func text(_ values: [String: Value]) -> String { text(.object(values)) }

    /// The properties in the order they are written: by name, so a new one changes no line
    /// it is not on.
    static let properties = LayerProperty.allCases.sorted { $0.rawValue < $1.rawValue }

    /// Every property of a view that is not simply its default, as `name=value` fields.
    /// What a view resolves to is what counts, whether the runtime wrote it over the stored
    /// value or left the stored one, so a default that is written and one that is left
    /// unwritten read the same.
    static func values(of layer: ResolvedLayer) -> String {
        var fields: [String] = []
        for property in properties {
            let value = layer.value(property)
            // One that follows another (the left padding follows the horizontal) is written
            // only where it has a value of its own.
            if let followed = property.follows {
                if value == layer.value(followed) { continue }
            } else if value == property.defaultValue(for: layer.kind) {
                continue
            }
            fields.append(property.rawValue + "=" + text(value))
        }
        return fields.joined(separator: "\t")
    }

    /// Writes frames down, remembering what does not change from one to the next: most
    /// views are the same most frames.
    struct Scribe {
        /// What a view's properties were written as the last time it was at a path.
        private var kept: [String: (id: LayerID, instance: Int, overrides: [LayerProperty: Value], values: String)] = [:]
        private var scenes: [String: (scene: SceneUse, text: String)] = [:]
        private let encoder: JSONEncoder = {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            return encoder
        }()

        /// One line for each view, in the order they are drawn, as (path, line). A view is
        /// known by where it is in the tree (`0.2.1`: the root's third child's second
        /// child), not by its id: an example is built with new ids every time.
        mutating func lines(of root: ResolvedLayer) -> [(path: String, line: String)] {
            var lines: [(String, String)] = []
            walk(root, path: "0", into: &lines)
            return lines
        }

        private mutating func walk(_ layer: ResolvedLayer, path: String, into lines: inout [(String, String)]) {
            var fields = [escaped(layer.name), layer.kind.rawValue + "#\(layer.instance)"]
            if layer.isPage { fields.append("page") }
            if layer.isEditing { fields.append("editing") }
            if layer.contentLength != 0 { fields.append("contentLength=\(layer.contentLength)") }
            if let shader = layer.shader {
                fields.append("shader=\(GoldenFrameTests.hash(shader.source))@\(shader.time)" + GoldenFrameTests.text(shader.values))
            }
            if let custom = layer.custom {
                fields.append("custom=" + GoldenFrameTests.escaped(custom.kind) + GoldenFrameTests.text(custom.values))
            }
            if let scene = layer.scene {
                if let known = scenes[path], known.scene == scene {
                    fields.append(known.text)
                } else {
                    let json = (try? encoder.encode(scene)).map { String(decoding: $0, as: UTF8.self) } ?? "?"
                    scenes[path] = (scene, "scene=" + json)
                    fields.append("scene=" + json)
                }
            }
            if let playhead = layer.playhead {
                fields.append("playhead=\(playhead.time)" + (playhead.isPlaying ? " playing" : " stopped"))
            }
            // What an extension's view drew is not written: a drawing is known by a stamp
            // that counts every drawing made in the process, which another test moves.
            if let drawing = layer.drawing { fields.append("drawing=\(drawing.commands.count) steps") }
            let values: String
            if let known = kept[path], known.id == layer.id, known.instance == layer.instance, known.overrides == layer.overrides {
                values = known.values
            } else {
                values = GoldenFrameTests.values(of: layer)
                kept[path] = (layer.id, layer.instance, layer.overrides, values)
            }
            if !values.isEmpty { fields.append(values) }
            lines.append((path, fields.joined(separator: "\t")))
            for (index, child) in layer.children.enumerated() {
                walk(child, path: path + ".\(index)", into: &lines)
            }
        }
    }

    /// FNV-1a, for a shader's source: long, and the same every frame.
    static func hash(_ text: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return String(hash, radix: 16)
    }

    // MARK: A recording

    /// One frame: whether another was wanted after it, and every view's line by its path.
    struct Frame {
        var wantsAnother: Bool
        var paths: [String]
        var lines: [String: String]
    }

    /// The session (`GoldenSession`) played on a new runtime.
    static func play(_ document: Document, atMost limit: Int = .max) -> [Frame] {
        let runtime = Runtime(document: document)
        var session = GoldenSession(document)
        var scribe = Scribe()
        var frames: [Frame] = []
        var before: ResolvedLayer?
        while frames.count < limit, let frame = session.next(runtime.resolved) {
            for event in frame.events { runtime.send(event) }
            runtime.tick(dt: frameLength)
            // A tree equal to the last frame's is written as the last frame was. (A drawing
            // by an extension is equal by its stamp, which is new with every drawing.)
            if let last = frames.last, before == runtime.resolved {
                frames.append(Frame(wantsAnother: runtime.needsAnotherFrame, paths: last.paths, lines: last.lines))
                continue
            }
            before = runtime.resolved
            let lines = scribe.lines(of: runtime.resolved)
            frames.append(Frame(
                wantsAnother: runtime.needsAnotherFrame, paths: lines.map(\.path),
                lines: Dictionary(lines.map { ($0.path, $0.line) }, uniquingKeysWith: { first, _ in first })
            ))
        }
        return frames
    }

    /// What tells a machine whose fonts are the recorder's from one whose fonts are not
    /// (`GoldenProbe`), and where the recorder's is kept.
    static let probeFile = fixtures.appendingPathComponent("probe.txt")
    static let probe = GoldenProbe.text()

    /// Whether this machine's fonts are the recorder's. The first time it is asked and
    /// they are not, it says so, once, with the first line that differs, so a skip is never
    /// silent.
    static let isRecordersMachine: Bool = {
        let recorded = (try? String(contentsOf: probeFile, encoding: .utf8)) ?? "(no probe.txt)"
        guard recorded != probe else { return true }
        print("""
            GoldenFrameTests: not compared, text measures differently here than where the frames were \
            recorded: \(GoldenProbe.firstDifference(recorded: recorded, here: probe))
            """)
        return false
    }()

    /// The frames as a file: the first whole, and of each one after only the lines that are
    /// not the frame before's (`+path` and its line for a view that is new there or
    /// changed, `-path` for one that is gone), which is most of what keeps it small.
    static func recording(_ frames: [Frame]) -> String {
        var out = "golden frames 2\n"
        var before: [String: String] = [:]
        for (index, frame) in frames.enumerated() {
            out += "@\(index) \(frame.wantsAnother ? "wants another" : "rests") views=\(frame.paths.count)\n"
            for path in frame.paths where before[path] != frame.lines[path] {
                out += "+\(path)\t\(frame.lines[path] ?? "")\n"
            }
            for path in before.keys.filter({ frame.lines[$0] == nil }).sorted() { out += "-\(path)\n" }
            before = frame.lines
        }
        return out
    }

    /// A file read back into frames. (The `probe` line a recording of the first version
    /// has is passed over, as the header is: `probe.txt` is read instead.)
    static func frames(ofRecording text: String) -> [Frame] {
        var frames: [Frame] = []
        var lines: [String: String] = [:]
        var header: Substring?
        func close() {
            guard let header else { return }
            frames.append(Frame(wantsAnother: header.contains("wants another"), paths: [], lines: lines))
        }
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            if line.hasPrefix("@") {
                close()
                header = line
            } else if line.hasPrefix("+") {
                let parts = line.dropFirst().split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
                lines[String(parts[0])] = parts.count > 1 ? String(parts[1]) : ""
            } else if line.hasPrefix("-") {
                lines[String(line.dropFirst())] = nil
            }
        }
        close()
        return frames
    }

    /// Paths in the order of the tree: `0.2` before `0.10`.
    static func inTreeOrder(_ a: String, _ b: String) -> Bool {
        let (x, y) = (a.split(separator: ".").map { Int($0) ?? 0 }, b.split(separator: ".").map { Int($0) ?? 0 })
        return x.lexicographicallyPrecedes(y)
    }

    /// What is different in the first frame that differs, for a person to read: the first
    /// few views that differ, and of each only the fields that do.
    static func difference(recorded: [Frame], played: [Frame]) -> String? {
        if recorded.count != played.count { return "recorded \(recorded.count) frames, played \(played.count)" }
        for (index, (was, now)) in zip(recorded, played).enumerated() {
            guard was.wantsAnother != now.wantsAnother || was.lines != now.lines else { continue }
            var report = ["frame \(index) (\(String(format: "%.3f", Double(index + 1) * frameLength)) s) is the first that differs"]
            if was.wantsAnother != now.wantsAnother {
                report.append("  after it the runtime \(now.wantsAnother ? "wants another frame" : "rests"); recorded: \(was.wantsAnother ? "wants another frame" : "rests")")
            }
            if was.lines.count != now.lines.count { report.append("  \(now.lines.count) views; recorded: \(was.lines.count)") }
            let paths = Set(was.lines.keys).union(now.lines.keys).filter { was.lines[$0] != now.lines[$0] }.sorted(by: inTreeOrder)
            for path in paths.prefix(4) {
                switch (was.lines[path], now.lines[path]) {
                case let (old?, new?):
                    let (oldFields, newFields) = (old.split(separator: "\t").map(String.init), new.split(separator: "\t").map(String.init))
                    report.append("  view \(path) \(newFields.prefix(2).joined(separator: " "))")
                    func named(_ fields: [String]) -> [String: String] {
                        var result: [String: String] = [:]
                        for (place, field) in fields.enumerated() {
                            // The name and the kind have no `=` before them; a property has.
                            let name = place < 2 ? ["name", "kind"][place] : String(field.prefix { $0 != "=" })
                            result[name] = field
                        }
                        return result
                    }
                    let (a, b) = (named(oldFields), named(newFields))
                    for name in Set(a.keys).union(b.keys).sorted() where a[name] != b[name] {
                        report.append("    recorded: \(a[name] ?? "(\(name) not written: its default)")")
                        report.append("    played:   \(b[name] ?? "(\(name) not written: its default)")")
                    }
                case let (old?, nil):
                    report.append("  view \(path) is gone; recorded: \(old.split(separator: "\t").prefix(2).joined(separator: " "))")
                case let (nil, new?):
                    report.append("  view \(path) is new: \(new.split(separator: "\t").prefix(2).joined(separator: " "))")
                case (nil, nil): break
                }
            }
            if paths.count > 4 { report.append("  and \(paths.count - 4) more views") }
            return report.joined(separator: "\n")
        }
        return nil
    }

    // MARK: The tests

    static var examples: [String] {
        let only = ProcessInfo.processInfo.environment["GOLDEN_ONLY"].map { Set($0.split(separator: ",").map(String.init)) }
        return Gallery.items.map(\.id).filter { only?.contains($0) ?? true }
    }

    /// The examples run beside one another, as this target's tests do: about five seconds
    /// together, three times that one after another (`swift test --no-parallel`).
    @Test(arguments: examples) func anExamplePlaysFrameForFrameAsRecorded(id: String) throws {
        let item = try #require(Gallery.items.first { $0.id == id })
        let environment = ProcessInfo.processInfo.environment
        let played = Self.play(item.make())
        let file = Self.fixtures.appendingPathComponent("\(id).frames.txt.z")
        if environment["GOLDEN_RECORD"] != nil {
            try FileManager.default.createDirectory(at: Self.fixtures, withIntermediateDirectories: true)
            try Self.probe.write(to: Self.probeFile, atomically: true, encoding: .utf8)
            let text = Data(Self.recording(played).utf8)
            try (text as NSData).compressed(using: .zlib).write(to: file, options: .atomic)
            return
        }
        if let folder = environment["GOLDEN_OUT"] {
            try Self.recording(played).write(toFile: "\(folder)/\(id).frames.txt", atomically: true, encoding: .utf8)
        }
        let text = try (Data(contentsOf: file) as NSData).decompressed(using: .zlib) as Data
        let recorded = Self.frames(ofRecording: String(decoding: text, as: UTF8.self))
        // Other fonts: every size after a text may differ, so nothing here can be held to
        // the recording (see the suite's comment). Saying so is done once, for every example.
        guard Self.isRecordersMachine else { return }
        if let difference = Self.difference(recorded: recorded, played: played) {
            Issue.record("\(id) no longer plays as recorded: \(difference)")
        }
    }

    /// Nothing recorded is left behind for an example that is gone, and none is missing.
    @Test func thereIsARecordingForEveryExampleAndNoOther() throws {
        guard ProcessInfo.processInfo.environment["GOLDEN_RECORD"] == nil else { return }
        let files = try FileManager.default.contentsOfDirectory(atPath: Self.fixtures.path).filter { $0.hasSuffix(".frames.txt.z") }
        #expect(Set(files) == Set(Gallery.items.map { "\($0.id).frames.txt.z" }))
    }

    /// What decides "this is the recorder's machine" is Core Text's, not Tango's: the
    /// probe's file can reach nothing of Tango's, so a change to how Tango measures text
    /// (`TextMeasurer`, `FontBook`) cannot change the probe and make both golden suites
    /// skip; it fails them instead. And the sizes in it are Core Text's own: a single line
    /// is as wide as Core Text lays the sample out in that font.
    @Test func theProbeIsCoreTextsNotTangos() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("GoldenProbe.swift")
        let source = try String(contentsOf: file, encoding: .utf8)
        let imports = source.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.hasPrefix("import ") || $0.hasPrefix("@testable import ") || $0.hasPrefix("@_exported import ") }
        #expect(imports.sorted() == ["import CoreText", "import Foundation"])

        let lines = Self.probe.split(separator: "\n").map(String.init)
        #expect(lines.count == GoldenProbe.fonts.count)
        for (line, asked) in zip(lines, GoldenProbe.fonts) where asked.width == nil {
            let font = GoldenProbe.font(family: asked.family, size: asked.size, weight: asked.weight)
            let set = CTLineCreateWithAttributedString(NSAttributedString(
                string: GoldenProbe.sample, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font]
            ))
            let width = CTLineGetTypographicBounds(set, nil, nil, nil)
            #expect(line.contains(CTFontCopyPostScriptName(font) as String))
            #expect(line.contains(" \(width)x"), "\(line): Core Text sets the sample \(width) wide")
        }
    }

    /// The comparison itself: it finds a frame that differs and says what differs in it.
    @Test func aFrameThatDiffersIsFoundAndDescribed() throws {
        let item = try #require(Gallery.items.first { $0.id == "card" })
        var document = item.make()
        let played = Self.play(document, atMost: 30)
        // Written and read back, a recording is the frames it was made from.
        let read = Self.frames(ofRecording: Self.recording(played))
        #expect(read.map(\.lines) == played.map(\.lines))
        #expect(read.map(\.wantsAnother) == played.map(\.wantsAnother))
        #expect(Self.difference(recorded: read, played: played) == nil)
        // One of the first version, with a probe line of its own, reads the same.
        let older = Self.recording(played).replacingOccurrences(of: "golden frames 2\n", with: "golden frames 1\nprobe 1.0x2.0\n")
        #expect(Self.frames(ofRecording: older).map(\.lines) == played.map(\.lines))
        // The smallest change there is to one number of one view.
        let first = try #require(document.screen.children.first)
        let opacity = first.value(.opacity).numberValue
        document.screen.children[0].properties[.opacity] = .number(opacity.nextDown)
        let changed = Self.play(document, atMost: 30)
        let difference = try #require(Self.difference(recorded: read, played: changed))
        #expect(difference.contains("frame 0 "))
        #expect(difference.contains("view 0.0"))
        #expect(difference.contains("opacity="))
    }
}
