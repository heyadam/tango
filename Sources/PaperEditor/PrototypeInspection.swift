import Foundation
import PaperEngine
import PaperModel
import QuartzCore

/// Only fingerprints survive a request. Each editor owns its own bounded cursor history.
final class InspectionHistory {
    struct Snapshot {
        let cursor = UUID().uuidString
        let mode: String
        let scope: ComponentID?
        let viewer: Bool
        let stamps: [String: Int]
    }
    private var snapshots: [Snapshot] = []

    func previous(_ cursor: String?, mode: String, scope: ComponentID?) -> Snapshot? {
        snapshots.first { $0.cursor == cursor && $0.mode == mode && $0.scope == scope }
    }

    func remember(_ snapshot: Snapshot) {
        snapshots.append(snapshot)
        guard snapshots.count > 8 else { return }
        // A burst of frame reads should not evict the only document cursor.
        // Preserve the latest snapshot per mode and scope within the global cap.
        let redundant = snapshots.indices.first { index in
            let older = snapshots[index]
            return snapshots.dropFirst(index + 1).contains { $0.mode == older.mode && $0.scope == older.scope }
        }
        snapshots.remove(at: redundant ?? 0)
    }
}

extension AssistantToolbox {
    private typealias Row = [String: Any]
    private enum Mode: String {
        case changes, render_tree, runtime_values, performance
    }

    func inspectPrototype(_ input: [String: Any]) -> AssistantToolResult {
        func error(_ message: String) -> AssistantToolResult {
            AssistantToolResult(text: message, isError: true, summary: "Could not inspect prototype")
        }
        guard let mode = Mode(rawValue: input["mode"] as? String ?? "") else {
            return error("Choose changes, render_tree, runtime_values or performance.")
        }
        var allowed: Set<String> = ["mode", "document", "variation"]
        switch mode {
        case .changes, .render_tree: allowed.formUnion(["since", "baseline_only"])
        case .runtime_values: allowed.formUnion(["patch", "port", "row"])
        case .performance: allowed.insert("frames")
        }
        guard Set(input.keys).isSubset(of: allowed) else { return error("Unexpected arguments for \(mode.rawValue).") }
        for key in ["patch", "port", "since"] where input[key] != nil {
            guard let text = input[key] as? String, !text.isEmpty else { return error("\(key) must be nonempty text.") }
        }
        func integer(_ name: String, _ range: ClosedRange<Int>) -> Int? {
            guard let number = input[name] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                  let value = Int(exactly: number.doubleValue), range.contains(value) else { return nil }
            return value
        }
        var answer: Row = ["mode": mode.rawValue, "revision": store.documentRevision]
        if let scope = store.scope { answer["component"] = scope.uuidString }
        func reply(_ detail: Row) -> AssistantToolResult {
            let text = Self.json(answer.merging(detail) { _, new in new })
            guard text.utf8.count <= 128 * 1024 else {
                return error("Result too large. Narrow the port or row, or refresh with get_document.")
            }
            return AssistantToolResult(text: text, summary: "Inspected " + mode.rawValue.replacingOccurrences(of: "_", with: " "))
        }
        let since = input["since"] as? String
        var baseline = false
        if let raw = input["baseline_only"] {
            guard let flag = raw as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID() else {
                return error("baseline_only must be a boolean.")
            }
            baseline = flag.boolValue
            if baseline && since != nil { return error("Omit since when saving a baseline.") }
        }
        let snapshot = store.inspectionHistory.previous(since, mode: mode.rawValue, scope: store.scope)
        let previous = snapshot?.stamps
        if since != nil && previous == nil {
            return reply(["resync_required": true, "reason": "Unknown or expired cursor. Repeat without since."])
        }
        if mode == .changes { return reply(delta(mode, previous: previous, runtime: nil, baseline: baseline)) }
        if mode == .performance {
            guard let frames = input["frames"] == nil ? 12 : integer("frames", 1...60) else { return error("frames must be an integer from 1 to 60.") }
            return reply(profilePrototype(frames))
        }
        let row = integer("row", 0...9999)
        if input["row"] != nil && row == nil { return error("row must be an integer from 0 to 9999.") }
        let requested: PatchNode?
        if mode == .runtime_values {
            guard let key = input["patch"] as? String else { return error("Supply patch with an id or unique name from get_document.") }
            do { requested = try inspectionNode(key) }
            catch let problem { return error(String(describing: problem)) }
        } else {
            requested = nil
        }
        let runtime: Runtime
        func matches(_ live: Runtime) -> Bool {
            let document = live.document
            if let viewer = store.runningViewers.first(where: { $0.runtime === live }) {
                // Entering a component changes the preview root without an edit.
                let root = store.scope.map { ComponentExpansion.derive($0, $0) } ?? store.fullDocument.screen.id
                return viewer.lastDocumentRevision == store.documentRevision && document.screen.id == root
            }
            // Headless previews have no Viewer revision. Their generated outer graph
            // gets fresh node ids on each read, so compare the inputs to that graph.
            let expected = store.runtimeDocument
            if store.scope == nil { return document == expected }
            return document.screen == expected.screen && document.components == expected.components
        }
        let live = store.runtime.flatMap { $0.frameCount > 0 && matches($0) ? $0 : nil }
        if let snapshot, snapshot.viewer != (live != nil) {
            return reply(["resync_required": true, "reason": "Viewer availability changed. Repeat without since."])
        }
        if let live {
            runtime = live
            answer["source"] = "viewer"
        } else {
            runtime = freshRuntime()
            for _ in 0..<3 where runtime.needsAnotherFrame { runtime.tick(dt: 1 / 60) }
            answer["source"] = "isolated"
            answer["needs_another_frame"] = runtime.needsAnotherFrame
        }
        answer["frame"] = runtime.frameCount
        guard let node = requested else { return reply(delta(mode, previous: previous, runtime: runtime, baseline: baseline)) }
        let port = input["port"] as? String
        let ports = inspectionPorts(node)
        let measured = node.kind == PatchKind.view ? runtime.inspectionOutputs(of: node.id) : [:]
        var found = false, hasRow = false, clipped = false
        // Share a byte budget across inputs and outputs, including JSON escaping.
        // Leave room for the envelope and keep port counts even for oversized rows.
        var remaining = 120 * 1024
        func read(_ list: [PaperEngine.Port], output: Bool) -> Row {
            var result: Row = [:]
            for p in list where port == nil || port == p.id {
                found = true
                if result.count >= 64 { clipped = true; break }
                let ref = PortRef(node: node.id, port: p.id)
                let values = output ? (measured[p.id] ?? runtime.outputValues(ref)) : runtime.inputValues(ref)
                let start = row ?? 0
                if start < values.count { hasRow = true }
                let sample = values.dropFirst(start).prefix(row == nil ? 16 : 1)
                if row == nil && sample.count < values.count { clipped = true }
                let header = Self.json([p.id: ["type": p.type.rawValue, "count": values.count, "values": [Any]()] as Row])
                guard header.utf8.count <= remaining else { clipped = true; break }
                remaining -= header.utf8.count
                var previews: [Any] = []
                for value in sample {
                    let preview = Self.previewValue(value, clipped: &clipped)
                    let size = Self.json([preview]).utf8.count
                    guard size <= remaining else { clipped = true; break }
                    remaining -= size
                    previews.append(preview)
                }
                result[p.id] = ["type": p.type.rawValue, "count": values.count, "values": previews] as Row
            }
            return result
        }
        let inputs = read(ports.inputs, output: false), outputs = read(ports.outputs, output: true)
        guard found else { return error("No matching port on this patch.") }
        guard row == nil || hasRow else { return error("No value at that loop row.") }
        return reply(["patch": node.id.uuidString, "inputs": inputs, "outputs": outputs, "truncated": clipped])
    }

    private static func previewValue(_ value: Value, clipped: inout Bool, depth: Int = 0) -> Any {
        if depth >= 3 { clipped = true; return "…" }
        switch value {
        case let .text(text):
            let head = String(text.prefix(512))
            if head != text { clipped = true }
            return head
        case let .array(items):
            if items.count > 8 { clipped = true }
            return items.prefix(8).map { previewValue($0, clipped: &clipped, depth: depth + 1) }
        case let .object(object):
            var row: Row = [:]
            if object.count > 8 { clipped = true }
            for key in object.keys.sorted().prefix(8) {
                guard let item = object[key] else { continue }
                row[key] = previewValue(item, clipped: &clipped, depth: depth + 1)
            }
            return row
        default: return plain(value)
        }
    }

    private func freshRuntime() -> Runtime {
        let runtime = Runtime(document: store.runtimeDocument, registry: store.runtimeRegistry)
        store.configureInspection(runtime)
        return runtime
    }

    private func delta(_ mode: Mode, previous: [String: Int]?, runtime: Runtime?, baseline: Bool) -> Row {
        var stamps: [String: Int] = [:], changed: [Row] = []
        var remaining = 96 * 1024, clipped = false
        func record(_ key: String, _ stamp: Int, _ details: () -> Row) {
            guard !clipped else { return }
            guard stamps.count < 50_000 else { clipped = true; return }
            stamps[key] = stamp
            guard !baseline, previous?[key] != stamp else { return }
            guard changed.count < 500, remaining > 0 else { clipped = true; return }
            var entry = details()
            entry["key"] = key
            remaining -= Self.json(entry).utf8.count + 1
            if remaining >= 0 { changed.append(entry) } else { clipped = true }
        }
        if let runtime {
            var copies: [String: Int] = [:]
            func visit(_ layer: ResolvedLayer, _ transform: CGAffineTransform, _ parent: String, _ order: Int, _ alpha: Double) {
                guard !clipped else { return }
                let base = layer.id.uuidString + "#" + String(layer.instance)
                let occurrence = copies[base, default: 0]
                copies[base] = occurrence + 1
                let key = occurrence == 0 ? base : base + "/" + String(occurrence)
                let opacity = layer.opacity * alpha
                // Fingerprint the full values before shortening previews.
                // Saving a baseline or revisiting unchanged rows needs no JSON encoding.
                let matrix: [Double] = [transform.a, transform.b, transform.c, transform.d, transform.tx, transform.ty]
                let content: String? = switch layer.kind {
                case .text: layer.value(.text).textValue
                case .image: layer.value(.image).textValue
                default: nil
                }
                let fill = layer.value(.fill)
                var stamp = Hasher()
                // Hash each resolved view once, including styles, scene and shader inputs.
                // Children have their own keys and must not invalidate their parent.
                var leaf = layer
                leaf.children = []
                stamp.combine(leaf)
                stamp.combine(parent)
                stamp.combine(order)
                stamp.combine(opacity)
                stamp.combine(matrix)
                record(key, stamp.finalize()) {
                    let bounds = CGRect(x: 0, y: 0, width: layer.size.width, height: layer.size.height).applying(transform)
                    var row: Row = ["id": layer.id.uuidString, "name": layer.name, "kind": layer.kind.rawValue,
                                    "instance": layer.instance, "parent": parent, "order": order, "opacity": Self.coordinate(opacity),
                                    "bounds": [bounds.minX, bounds.minY, bounds.width, bounds.height].map(Self.coordinate),
                                    "transform": matrix.map(Self.coordinate), "clips": layer.clips, "enabled": layer.isEnabled,
                                    "fill": Self.plain(fill)]
                    if let content {
                        let preview = String(content.prefix(256))
                        row[layer.kind == .text ? "text" : "image"] = preview
                        if preview != content { row["content_truncated"] = true }
                    }
                    return row
                }
                for (index, child) in layer.children.enumerated() {
                    visit(child, child.transformToParent.concatenating(transform), key, index, opacity)
                }
            }
            visit(runtime.resolved, .identity, "", 0, 1)
        } else {
            let document = store.document
            func visit(_ layer: Layer, parent: String, index: Int) {
                guard !clipped else { return }
                var leaf = layer
                leaf.children = []
                var stamp = Hasher()
                stamp.combine(leaf)
                stamp.combine(parent)
                stamp.combine(index)
                record("view/" + layer.id.uuidString, stamp.finalize()) {
                    ["view": describe(leaf, in: document, fullScenes: false), "parent": parent, "order": index]
                }
                for (offset, child) in layer.children.enumerated() { visit(child, parent: layer.id.uuidString, index: offset) }
            }
            visit(document.screen, parent: "", index: 0)
            for patch in document.graph.nodes {
                record("patch/" + patch.id.uuidString, patch.hashValue) {
                    var item: Row = ["kind": patch.kind, "title": store.title(for: patch), "id": Self.short(patch.id),
                                     "position": Self.plain(.point(patch.position)), "inputs": patch.inputs.mapValues(Self.plain)]
                    if let view = patch.layerID { item["view"] = Self.short(view) }
                    if let home = patch.home { item["home"] = Self.short(home) }
                    return item
                }
            }
            func end(_ ref: PortRef) -> String { ref.node.uuidString + "." + ref.port }
            for cable in document.graph.connections {
                record("cable/" + end(cable.to), cable.hashValue) { ["from": end(cable.from), "to": end(cable.to)] }
            }
            for comment in document.graph.comments {
                record("comment/" + comment.id.uuidString, comment.hashValue) { ["text": comment.text] }
            }
            for component in store.fullDocument.components {
                record("component/" + component.id.uuidString, component.hashValue) { ["name": component.name] }
            }
            for (name, data) in store.assets.sorted(by: { $0.key < $1.key }) {
                record("asset/" + name, store.assetStamps[name] ?? 0) { ["bytes": data.count] }
            }
            let full = store.fullDocument
            var settings = Hasher()
            settings.combine(full.designSystem)
            settings.combine(full.sketch)
            settings.combine(full.resizable)
            record("settings", settings.finalize()) { ["resizable": full.resizable] }
            record("tools", document.graph.tools.hashValue) { ["count": document.graph.tools.count] }
        }
        let removed = clipped ? [] : previous?.keys.filter { stamps[$0] == nil }.sorted() ?? []
        // A partial inventory must never become the base for a delta. In particular,
        // entries after the cut-off have not necessarily been deleted.
        guard !clipped, removed.count + changed.count <= 500, Self.json(removed).utf8.count <= remaining else {
            return ["changed": changed, "removed": [String](), "full": false,
                    "resync_required": true, "truncated": true,
                    "reason": stamps.count >= 50_000 ? "More than 50000 entries. Inspect a smaller component."
                        : "Incomplete inventory. Use baseline_only:true without since to track subsequent changes."]
        }
        let snapshot = InspectionHistory.Snapshot(mode: mode.rawValue, scope: store.scope,
                                                  viewer: runtime != nil && runtime === store.runtime, stamps: stamps)
        store.inspectionHistory.remember(snapshot)
        return ["changed": changed, "removed": removed, "full": previous == nil && !baseline,
                "baseline_only": baseline, "entry_count": stamps.count,
                "cursor": snapshot.cursor, "resync_required": false, "truncated": false]
    }

    func profilePrototype(_ count: Int, budget: Double = 0.1) -> [String: Any] {
        // This synchronous chat/MCP entry point shares the editor's main actor.
        // Include startup in the deadline and never begin another tick after it.
        let start = CACurrentMediaTime()
        let runtime = freshRuntime()
        let construction = CACurrentMediaTime() - start
        let profiler = PatchProfiler(now: { CACurrentMediaTime() })
        runtime.patchProfiler = profiler
        var frames = 0, peak = 0.0, warmPeak = 0.0
        for _ in 0..<count {
            let before = CACurrentMediaTime()
            if before - start >= budget { break }
            runtime.tick(dt: 1 / 60)
            frames += 1
            let elapsed = (CACurrentMediaTime() - before) * 1000
            peak = max(peak, elapsed)
            if frames > 1 { warmPeak = max(warmPeak, elapsed) }
        }
        let ranked = profiler.samples.sorted { $0.value.totalMilliseconds > $1.value.totalMilliseconds }
        let total = ranked.reduce(0) { $0 + $1.value.averageMilliseconds }
        let editingIDs = Dictionary(store.document.graph.nodes.map { node in
            (runtime.inspectionMap?(node.id) ?? node.id, node.kind == PatchKind.view ? node.layerID ?? node.id : node.id)
        }, uniquingKeysWith: { first, _ in first })
        func label(_ id: NodeID) -> String { Self.short(editingIDs[id] ?? id) }
        var findings: [String] = []
        if frames == 0 { findings.append("Runtime construction exhausted the sample budget. Try a smaller component.") }
        if warmPeak > 1000 / 60 { findings.append("A tick after startup exceeded 16.7 ms. Compare the peak patch times with the full tick including layout.") }
        if let (id, top) = ranked.first, top.averageMilliseconds >= 0.25 {
            findings.append("Inspect \(top.kind) \(label(id)) first. It had the highest average patch cost.")
        }
        if let (id, sample) = ranked.first(where: { $0.value.maxRows >= 64 }) {
            findings.append("\(sample.kind) \(label(id)) produced \(sample.maxRows) rows. Try limiting the loop before expensive work.")
        }
        if frames > 1, let (id, sample) = ranked.first(where: { $0.value.activeFrames == frames }) {
            findings.append("\(sample.kind) \(label(id)) requested every next frame. Check its stop condition if motion should settle.")
        }
        let patches: [Row] = ranked.prefix(20).map { id, sample in
            ["id": (editingIDs[id] ?? id).uuidString, "runtime_id": id.uuidString, "kind": sample.kind, "mean_ms": sample.averageMilliseconds,
             "peak_ms": sample.peakMilliseconds, "evaluations": sample.evaluations, "max_rows": sample.maxRows,
             "requested_frames": sample.activeFrames]
        }
        return ["source": "isolated", "construction_ms": construction * 1000, "frames": frames,
                "budget_ms": budget * 1000, "time_limited": frames < count, "requested_frames": count, "peak_tick_ms": peak, "post_startup_peak_ms": warmPeak,
                "mean_patch_total_ms": total, "patches": patches, "findings": findings,
                "scope": "Fresh engine ticks at 60 Hz including startup. No rendering, device or network I/O."]
    }
}
