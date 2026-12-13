import Foundation
import PaperEngine
import PaperModel
import Testing
@testable import PaperEditor

extension AgentSceneTests {
    typealias Fields = [String: Any]

    /// Replay the two authoring protocols from blank screens. Both use the same
    /// artist-authored geometry and script. Never open the example as the destination.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SCENE_AUTHORING"] != nil))
    func recreateWeatherStudies() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let out = URL.temporaryDirectory.appending(path: "SceneAuthoring-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        print("Scene authoring output \(out.path)")
        for name in ["Alpine","Midnight"] {
            let package = try DocumentPackage(contentsOf: root.appending(path: "Examples/\(name).tango"))
            let doc = package.document
            let scene = try #require(doc.screen.children.first?.scene)
            let geometry: [Fields] = scene.objects.map { item in
                var fields = item.values.mapValues(AssistantToolbox.plain)
                fields["name"] = item.name
                fields["shape"] = item.shape.rawValue
                fields["model"] = item.modelName
                fields["parent"] = item.parentID
                return fields
            }
            let digest = try stage(JSONSerialization.data(withJSONObject: geometry), in: out)
            let imports = try package.assets.mapValues { try stage($0, in: out) }
            func operations(compact: Bool) throws -> [Fields] {
                var ops: [Fields] = [["op":"set_device","width":900,"height":600]]
                let patches = doc.graph.patches
                let wires = doc.graph.connections
                func destination(_ wire: Connection) throws -> String {
                    guard let key = SceneUse.key(port: wire.to.port) else { return wire.to.port }
                    guard let object = key.object else { return key.input }
                    return object + " " + key.input
                }
                for layer in doc.screen.children {
                    let properties = AssistantToolbox(store: DocumentStore(package: package)).describe(layer, in: doc, fullScenes: false)["properties"]
                    var op: Fields = ["op":"add_view","kind":layer.type.rawValue,"name":layer.name]
                    op["properties"] = properties
                    if let shader = layer.shader {
                        op["shader"] = shader.source
                        op["inputs"] = shader.inputs.mapValues(AssistantToolbox.plain)
                    }
                    if layer.scene != nil {
                        op["inputs"] = scene.values.mapValues(AssistantToolbox.plain)
                        if compact {
                            op["geometry"] = digest
                            op["imports"] = imports
                            var tracks: [Fields] = [["input":"weatherTime","mode":"clock"]]
                            for patch in patches where patch.kind == "transition" {
                                let wire = try #require(wires.first { $0.from.node == patch.id })
                                var track: Fields = ["input":try destination(wire), "seconds":3.6]
                                track["name"] = patch.name
                                track["from"] = patch.inputs["start"]?.numberValue
                                track["to"] = patch.inputs["end"]?.numberValue
                                tracks.append(track)
                            }
                            op["animate"] = tracks
                        } else { op["objects"] = geometry }
                    }
                    ops.append(op)
                }
                var refs = Dictionary(uniqueKeysWithValues: patches.enumerated().map { ($1.id, "p\($0)") })
                for patch in patches {
                    if compact, patch.kind == "time" { refs[patch.id] = "Scene seconds" }
                    if compact, patch.kind != "javascript" { continue }
                    var op: Fields = ["op":"add_patch","kind":patch.kind,"inputs":patch.inputs.mapValues(AssistantToolbox.plain)]
                    op["ref"] = refs[patch.id]
                    op["name"] = patch.name
                    op["script"] = patch.script
                    op["type"] = patch.valueType?.rawValue
                    if patch.layerID != nil { op["view"] = "Stage" }
                    ops.append(op)
                }
                for wire in wires {
                    if compact, doc.graph.node(wire.from.node)?.kind != "javascript",
                       doc.graph.node(wire.to.node)?.kind != "javascript" { continue }
                    let ref = try #require(refs[wire.from.node])
                    ops.append(["op":"connect","from":ref,"output":wire.from.port,
                                "to":refs[wire.to.node] ?? "Stage","input":try destination(wire)])
                }
                return ops
            }

            let requests = try [false,true].map { try operations(compact: $0) }
            var reference = [Data]()
            var samples = [[Double](), [Double]()]
            for pass in 0..<6 {
                for i in [pass % 2, 1 - pass % 2] {
                    let compact = i == 1
                    let label = name + (compact ? "-compact" : "-explicit")
                    let store = DocumentStore()
                    // The legacy interface cannot import files. Give it all the files
                    // before timing and the raised object cap to make replay possible.
                    if !compact { store.assets = package.assets }
                    var tools = AssistantToolbox(store: store)
                    tools.sceneImportFolder = out
                    let opening: Fields = ["seconds":0.5]
                    let clear: Fields = ["tap":["x":400,"y":270],"seconds":4]
                    var args: Fields = ["operations": requests[i]]
                    if pass == 0 {
                        args["preview"] = compact ? ["scene":"Stage","shots":[opening,clear]] as Fields : opening
                    }
                    let start = Date()
                    let edit = tools.call("edit_document", input: args)
                    let elapsed = Date().timeIntervalSince(start) * 1000
                    try #require(!edit.isError && !edit.text.contains("\"errors\""), "\(edit.text.prefix(900))")
                    if pass > 0 { samples[i].append(elapsed) }
                    if pass != 0 { continue }
                    let result = try #require(store.document.screen.children.first?.scene)
                    #expect(result.objects.map(\.name) == scene.objects.map(\.name))
                    #expect(store.assets == package.assets)
                    for wire in store.document.graph.connections {
                        #expect(PatchRegistry.standard.canConnect(from: wire.from, to: wire.to, in: store.document.graph))
                    }
                    var transcript = [AssistantToolbox.json(args), edit.text]
                    var images = edit.images
                    if compact {
                        #expect(edit.text.contains("offscreen_pivots"))
                        #expect(images == reference)
                    } else {
                        let read = tools.call("get_document", input: ["full_scenes":true])
                        let postTap = tools.call("view_prototype", input: clear)
                        transcript += ["{}", read.text, AssistantToolbox.json(clear), postTap.text]
                        images += postTap.images
                        reference = images
                    }
                    let text = transcript.joined(separator: "\n")
                    try Data(text.utf8).write(to: out.appending(path: label + ".txt"))
                    try #require(images.count == 2)
                    #expect(images.first != images.last)
                    for (j, image) in images.enumerated() {
                        try image.write(to: out.appending(path: "\(label)-\(j).jpg"))
                    }
                    try store.package.write(to: out.appending(path: label + ".tango"))
                    print("\(label) operations \(requests[i].count) calls \(transcript.count / 2) total bytes \(text.utf8.count)")
                }
            }
            print("\(name) median edit ms explicit / compact \(samples.map { $0.sorted()[2] })")
        }
    }
}
