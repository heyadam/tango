import Foundation
import PaperModel

extension AssistantToolbox {
    /// Build one editable graph for the batch, sharing the clock, tap and curves.
    /// A second request never silently replaces a designer's cable.
    func animateScene(_ raw: Any, id: LayerID, scene: SceneUse) throws {
        var graph = store.document.graph
        guard let view = graph.viewNode(layer: id), let tracks = raw as? [[String: Any]], (1...32).contains(tracks.count) else {
            throw Problem("Specify 1–32 animation tracks.")
        }
        var clock: PortRef?, toggle: PortRef?
        var loops = [Double: PortRef](), eases = [Double: PortRef]()
        func source(_ kind: String, _ output: String, _ name: String, inputs: [String: Value] = [:],
                    from: PortRef? = nil, into: String = "") -> PortRef {
            let node = graph.add(PatchNode(kind: kind, name: name, inputs: inputs, valueType: kind == "transition" ? .number : nil,
                                           layerID: kind == PatchKind.tap ? id : nil))
            if let from { graph.connect(from: from, to: PortRef(node: node, port: into)) }
            return PortRef(node: node, port: output)
        }
        func time() -> PortRef {
            if let clock { return clock }
            let result = source("time", "time", "Scene seconds")
            clock = result
            return result
        }
        func tapped() -> PortRef {
            if let toggle { return toggle }
            let tap = source(PatchKind.tap, "tapped", "Tap scene")
            let result = source("switch", "on", "Change scene", from: tap, into: "flip")
            toggle = result
            return result
        }
        for track in tracks {
            guard let input = track["input"] as? String else { throw Problem("Animation needs an input id.") }
            var key = SceneUse.Key(input: input)
            if let target = track["object"] {
                guard let name = target as? String, let object = scene.object(name) ?? scene.object(named: name),
                      SceneObject.inputs(for: object.shape).contains(where: { $0.id == input }) else {
                    throw Problem("No such object or input \(input).")
                }
                key.object = object.id
            }
            let destination = PortRef(node: view.id, port: key.port)
            guard scene.input(for: key)?.type == .number, graph.connection(into: destination) == nil else {
                throw Problem("Animate an uncabled numeric input. Check \(input) and its drivers.")
            }
            let output: PortRef
            if track["mode"] as? String == "clock" {
                output = time()
            } else {
                guard let seconds = Self.number(track["seconds"] ?? 1), seconds > 0,
                      let a = Self.number(track["from"] ?? scene.value(for: key)?.numberValue as Any),
                      let b = Self.number(track["to"]) else { throw Problem("Use numeric from, to and positive seconds.") }
                let progress: PortRef
                switch (track["mode"] ?? "tap") as? String {
                case "tap":
                    progress = eases[seconds] ?? source("easing", "value", "Ease over \(seconds)s",
                        inputs: ["duration":.number(seconds)], from: tapped(), into: "target")
                    eases[seconds] = progress
                case "loop":
                    if let loop = loops[seconds] { progress = loop }
                    else {
                        let cycles = source("divide", "result", "Cycle length", inputs: ["b":.number(seconds)], from: time(), into: "a")
                        progress = source("mod", "result", "Repeat", inputs: ["b":.number(1)], from: cycles, into: "a")
                        loops[seconds] = progress
                    }
                default: throw Problem("Animation mode is tap, loop or clock.")
                }
                let title = track["name"] as? String ?? [track["object"] as? String, input].compactMap { $0 }.joined(separator: " ")
                output = source("transition", "value", title, inputs: ["start":.number(a), "end":.number(b)], from: progress, into: "progress")
            }
            graph.connect(from: output, to: destination)
        }
        store.apply("Animate Scene") { $0.graph = graph }
    }
}
