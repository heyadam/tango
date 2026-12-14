import Foundation
import PaperEditor
import PaperRender

struct SceneProfile {
    typealias Comparison = SceneReplay.Comparison
    static let usage = """
    papertool profile <RayRoom|Midnight|Cloudline|document.tango>
      [--compare shadows|rays|clouds|hud|counters] [--runs 3] [--warmup 10] [--frames 90]
      [--scale 1|2] [--out report.json] [--revision string]
      [--capture folder [--frame zero-based-index] [--view \(SceneDebugMode.allCases.map(\.rawValue).joined(separator: "|"))]]
    See docs/scene-profile.md for scenarios, overhead comparisons and limitations.
    """

    private let document: String
    private let name: String
    private let comparison: Comparison?
    private let runs, warmup, frames, scale, frame: Int
    private let revision: String
    private let output, captures: URL?
    private let view: SceneDebugMode

    init(_ arguments: [String]) {
        guard let source = arguments.first, !source.hasPrefix("--") else { fail(Self.usage) }
        let aliases = ["RayRoom", "Midnight", "Cloudline"]
        document = aliases.contains(source) ? ".build/scene-studies/Examples/\(source).tango" : source
        if aliases.contains(source), !FileManager.default.fileExists(atPath: document) {
            fail("Run scripts/scene-studies.sh to install the optional profiles, or pass a document path.")
        }
        name = URL(fileURLWithPath: document).deletingPathExtension().lastPathComponent
        var options: [String: String] = [:]
        var args = arguments.dropFirst()
        while let key = args.popFirst() {
            guard let value = args.popFirst(), !value.hasPrefix("--"), options[key] == nil else { fail(Self.usage) }
            options[key] = value
        }
        func number(_ key: String, _ standard: Int, _ range: ClosedRange<Int>) -> Int {
            guard let text = options.removeValue(forKey: key) else { return standard }
            guard let value = Int(text), range.contains(value) else { fail("\(key) must be in \(range)") }
            return value
        }
        runs = number("--runs", 3, 1...20)
        frames = number("--frames", 90, 1...3600)
        warmup = number("--warmup", 10, 1...600)
        scale = number("--scale", 2, 1...2)
        revision = options.removeValue(forKey: "--revision") ?? "unspecified"
        output = options.removeValue(forKey: "--out").map { URL(fileURLWithPath: $0) }
        captures = options.removeValue(forKey: "--capture").map { URL(fileURLWithPath: $0) }
        if captures == nil, options["--frame"] != nil || options["--view"] != nil { fail("Use --capture with --frame or --view") }
        frame = number("--frame", name == "RayRoom" ? min(24, frames - 1) : frames / 2, 0...(frames - 1))
        let mode = options.removeValue(forKey: "--view") ?? "normal"
        guard let view = SceneDebugMode(rawValue: mode) else { fail(Self.usage) }
        self.view = view
        if let key = options.removeValue(forKey: "--compare") {
            guard let comparison = Comparison(rawValue: key), comparison != .quality else { fail(Self.usage) }
            self.comparison = comparison
        } else {
            comparison = nil
        }
        guard options.isEmpty else { fail(Self.usage) }
    }

    func run() async throws {
        let replay = SceneReplay(document: document, name: name, comparison: comparison, runs: runs,
                                 warmup: warmup, frames: frames, scale: scale, frame: frame, revision: revision, view: view)
        let result = try await replay.run(loadDocument(document), captures: captures)
        let data = result.data
        if let output {
            try data.write(to: output, options: .atomic)
            print("Wrote \(output.path)")
        } else {
            FileHandle.standardOutput.write(data)
        }
        if !result.complete { fail("Incomplete profile. Check the rejected frame counts in the report.") }
    }
}
