import Foundation
import PaperEngine
import PaperModel
import Testing
@testable import PaperEditor

@Suite struct SceneAgentToolsTests {
    private func fixture(_ roughness: Double) -> DocumentStore {
        var screen = Layer.new(.screen)
        screen.properties[.size] = .size(Size2(width: 180, height: 120))
        var view = Layer.new(.scene, name: "Studio")
        view.properties[.size] = screen.properties[.size]
        view.scene = SceneUse(objects: [
            SceneObject(id: "finish", name: "Finish", shape: .material, values: ["roughness": .number(roughness)]),
            SceneObject(id: "case", name: "Case", shape: .box, materialID: "finish")
        ], values: ["rayTracing": .bool(false)])
        screen.children = [view]
        return DocumentStore(package: DocumentPackage(document: PaperModel.Document(screen: screen)))
    }

    @Test func diagnosticReplaysUseTheViewersExtensionRegistry() async throws {
        func capture(_ value: Double) async throws -> Data {
            let store = fixture(0.5)
            let ext = try Fixture.package(script: "function evaluate(i, o) { o.total = \(value); }")
            store.setRegistry(Fixture.registry(ext))
            let source = store.addPatch(Fixture.kind)
            let layer = try #require(store.document.screen.children.first)
            let view = try #require(store.viewNode(for: layer.id))
            let input = SceneUse.portID(object: "finish", "roughness")
            try #require(store.connect(from: PortRef(node: source, port: "total"), to: PortRef(node: view.id, port: input)))
            var reply = try AssistantToolbox(store: store).sceneDiagnostic("capture_debug_view",
                input: ["frames": 1, "view": "roughness"], sceneID: layer.id)
            await reply.finishShots()
            try #require(!reply.isError && reply.images.count == 2, "\(reply.text)")
            return try #require(reply.images.last)
        }
        let smooth = try await capture(0.1)
        let rough = try await capture(0.9)
        #expect(smooth != rough)
    }

    @Test func liveToolsDiagnoseAndVerifyTheSameReplayOnTwoSnapshots() async throws {
        var pictures: [Data] = []
        for roughness in [1.5, 0.25] {
            let store = fixture(roughness)
            let before = store.document
            let documents = OpenDocuments()
            documents.open(store, name: "Studio")
            let server = AgentServer(documents: documents)
            func live(_ name: String, _ args: [String: Any]) async throws -> ([String: Any], [Data]) {
                let message: [String: Any] = ["jsonrpc":"2.0", "method":"tools/call", "id":1,
                                              "params":["name":name, "arguments":args]]
                let request = try JSONSerialization.data(withJSONObject: message)
                let response = await server.handleLive(request)
                let data = try #require(response)
                let answer = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
                let result = try #require(answer["result"] as? [String: Any])
                let blocks = try #require(result["content"] as? [[String: Any]])
                let text = try #require(blocks.first?["text"] as? String)
                try #require(result["isError"] as? Bool != true, "\(text)")
                let json = try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
                return (json, blocks.compactMap { ($0["data"] as? String).flatMap { Data(base64Encoded: $0) } })
            }
            let (item, _) = try await live("inspect_material", ["object":"case", "scene":"Studio"])
            #expect(item["material"] as? String == "Finish")
            #expect((item["inputs"] as? [String: String])?["roughness"] == String(roughness))
            #expect((item["warnings"] as? [String])?.isEmpty == (roughness <= 1))
            let (capture, images) = try await live("capture_debug_view", ["view":"roughness", "frames":3, "frame":1])
            #expect(images.count == 2)
            pictures.append(try #require(images.last))
            #expect((capture["captures"] as? [[String: Any]])?.last?["index"] as? Int == 1)
            let (profile, _) = try await live("profile_scene", ["frames":3])
            #expect((profile["runs"] as? [[String: Any]])?.first?["completed"] as? Int == 3)
            let (comparison, _) = try await live("compare_render_quality", ["frames":3, "quality":"Interactive"])
            #expect((comparison["pairedFrameDeltaMS"] as? [Double])?.count == 2)
            #expect(store.document == before)
        }
        #expect(pictures[0] != pictures[1])
    }

    @Test func nestedSceneCannotSilentlyContributeToAnAgentProfile() {
        var package = fixture(0.25).package
        let scene = package.document.screen.children[0].scene
        var child = Layer.new(.scene, name: "Second")
        child.scene = scene
        package.document.screen.children[0].children.append(child)
        let tools = AssistantToolbox(store: DocumentStore(package: package))
        let response = tools.call("profile_scene", input: [:])
        #expect(response.isError && response.pendingDiagnostic == nil)
        #expect(response.text.contains("exactly one"))
    }

    @Test func rejectsInvalidReplaysAndHonorsCancellation() async {
        let tools = AssistantToolbox(store: fixture(0.5))
        for input: [String: Any] in [["frames": 1e300], ["frames": true], ["frames": 0], ["replay":"../invalid"], ["replay":2]] {
            #expect(tools.call("profile_scene", input: input).isError)
        }
        #expect(tools.call("capture_debug_view", input: ["view":"depth", "frame":90]).isError)
        #expect(tools.call("inspect_material", input: ["object":"unknown"]).isError)
        let task = Task { @MainActor in
            var reply = tools.call("profile_scene", input: ["frames":90])
            await reply.finishShots()
            return reply.isError
        }
        task.cancel()
        #expect(await task.value)
    }
}
