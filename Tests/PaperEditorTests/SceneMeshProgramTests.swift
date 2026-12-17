import Foundation
import Testing
import PaperModel
@testable import PaperEditor

extension AgentSceneTests {
    @Test func meshValidationIsLocalAndFailedEditsRestoreAssets() async throws {
        let source = "part('Triangle');mesh([[0,0,0],[1,0,0],[0,1,0]],[[0,1,2]]);"
        let invalid = source + "mesh([[0,0,1],[1,0,1],[0,1,1]],[[-1,1,2]]);"
        #expect(throws: AssistantToolbox.Problem.self) { try SceneMeshProgram.build(invalid) }
        let store = DocumentStore()
        var tools = AssistantToolbox(store: store)
        let operation: Fields = ["op":"add_view", "kind":"scene", "mesh":source, "frame":"Missing"]
        #expect(tools.call("edit_document", input:["operations":[operation]]).isError)
        #expect(store.assets.isEmpty)
        let scripts = (0..<5).map { source + "// \($0)" }
        let operations: [Fields] = scripts.map { ["op":"set_scene", "mesh":$0] }
        let plan = try #require(ScenePreparation.Plan(operations))
        tools.preparation = await plan.prepare()
        #expect(throws: AssistantToolbox.Problem.self) { try tools.meshObjects(scripts[4], scene: SceneUse(objects: [])) }
        #expect(store.assets.isEmpty)
    }

    @Test func meshFitIgnoresVerticesOutsideRetainedFaces() throws {
        let parts = try SceneMeshProgram.build("""
        part("Triangle");
        mesh([[100,0,0],[0,0,0],[1,0,0],[0,1,0]],[[0,0,1],[1,2,3]]);
        """)
        let part = try #require(parts.first)
        #expect(part.center == SIMD3<Float>(0.5, 0.5, 0))
        #expect(part.span == 1)
    }

    @Test func reflectedInstancesPreserveOutwardNormals() throws {
        let parts = try SceneMeshProgram.build("""
        part("Mirrors");
        define("triad",()=>mesh([[0,0,0],[1,0,0],[0,1,0]],[[0,1,2]]));
        instance("triad",[0,0,0],[-1,1,1]);
        instance("triad",[2,0,0],[-1,-1,1]);
        """)
        let obj = String(decoding: try #require(parts.first).data, as: UTF8.self)
        let normals = obj.split(separator: "\n").filter { $0.hasPrefix("vn ") }
        #expect(normals.count == 6)
        #expect(normals.allSatisfy { $0.hasSuffix(" 1.0") })
    }

    @Test func meshRecipeAndIncrementalUpdates() async throws {
        let source = """
        part("Arc",{color:"#887744",surfaceGrain:0.7});
        sweep(bezier([0,0,0,.1],[0,.4,0,.12],[.4,.4,0,.13],[.4,0,0,.05]),12,2,.1);
        part("Pebbles");
        define("ellipsoid",()=>oval([0,0,0],.05,8,6));
        for(let i=0;i<10;i++) instance("ellipsoid",[i*.1,-.1,0],1+rand(),[0,i,0]);
        part("Blend");
        surface([-1,-1,-1],[1,1,1],24,(x,y,z)=>smoothMin(Math.hypot(x+.2,y,z)-.4,Math.hypot(x-.2,y,z)-.4,.1));
        """
        let store = DocumentStore()
        var tools = AssistantToolbox(store:store)
        let op: Fields = ["op":"add_view","kind":"scene","name":"Art","mesh":source,
                          "lighting":"photo","properties":["width":320,"height":320]]
        let plan = try #require(ScenePreparation.Plan([op]))
        tools.preparation = await plan.prepare()
        var reply = tools.call("edit_document", input:["operations":[op],"preview":["scene":"Art","shots":[[:]]] as Fields])
        await reply.finishShots()
        try #require(!reply.isError && reply.images.count == 1, "\(reply.text)")
        let scene = try #require(store.document.screen.children.first?.scene)
        #expect(scene.objects.count == 3)
        #expect(store.assets.count == 3)
        #expect(scene.value("refineStill").boolValue)
        let first = try #require(scene.object(named:"Arc"))
        #expect(first.shape == .model)
        let edit: Fields = ["op":"set_scene","view":"Art","objects":[["name":"Arc","roughness":0.9] as Fields]]
        #expect(!tools.call("edit_document", input:["operations":[edit]]).isError)
        #expect(store.document.screen.children.first?.scene?.object(first.id)?.number("roughness") == 0.9)
        #expect(first.number("surfaceGrain") == 0.7)
        let rebuild: Fields = ["op":"set_scene","view":"Art","mesh":"part('Arc');oval([0,0,0],0.5)"]
        let rebuilt = tools.call("edit_document", input:["operations":[rebuild]])
        try #require(!rebuilt.isError)
        let changed = try #require(store.document.screen.children.first?.scene?.object(first.id))
        #expect(changed.modelName != first.modelName)
        #expect(changed.number("roughness") == 0.9)
        #expect(store.assets.count == 4)
        for script in ["part('Bad');mesh([[0,0,0],[1,0,0],[1,1,1]],[[0,1,4]])","part('Bad');oval([0,NaN,0],1)","fetch('file:')"] {
            let bad: Fields = ["op":"set_scene","view":"Art","mesh":script]
            let result = tools.call("edit_document", input:["operations":[bad]])
            #expect(result.isError || result.text.contains("\"errors\""))
            #expect(store.assets.count == 4)
        }
    }
}

extension AgentSceneTests {
    @Test func studioDiagnosticsAndPrompt() throws {
        let store = DocumentStore()
        let tools = AssistantToolbox(store: store)
        var objects: [Fields] = (0..<6).map { ["shape":"sphere","name":"Ball \($0)","y":0.35,"x":Double($0)*0.4-1,"scale":0.25] }
        objects.append(["shape":"plane","name":"Floor","scale":5])
        objects.append(["shape":"light","name":"Disk","y":2,"z":0.6,"castsShadow":true,"lightRadius":0.35])
        let op: Fields = ["op":"add_view","kind":"scene","name":"Stage","objects":objects,"lighting":"photo",
                          "properties":["width":260,"height":260,"fill":"#000000"] as Fields]
        let result = tools.call("edit_document", input:["operations":[op],"preview":["scene":"Stage","shots":[[:]]] as Fields])
        try #require(!result.isError && result.images.count == 1, "\(result.text)")
        #expect(result.text.contains("floating geometry"))
        #expect(result.text.contains("repeat the same base finish"))
        #expect(result.text.contains("near white"))
        #expect(SceneDirection.detect("Create a 3D scene.") != nil)
        #expect(SceneDirection.detect("Make the 3D icon bigger") == nil)
        let prompt = AssistantPrompt.sceneCreation + AssistantPrompt.sceneQuickStart
        #expect(prompt.contains("sweep("))
        #expect(prompt.count < 30000)
    }

    @Test func isolatedMeshLimitsAndReplay() throws {
        #expect(throws: AssistantToolbox.Problem.self) { try SceneMeshProgram.build("while(true){}") }
        #expect(throws: AssistantToolbox.Problem.self) { try SceneMeshProgram.build("part('Oversized');sweep([[0,0,0,1],[1,1,1,1]],1000000)") }
        let source = "part('Grid');grid(12,8,(u,v)=>[u,noise(u,v,rand()),v]);"
        let a = try SceneMeshProgram.build(source)
        let b = try SceneMeshProgram.build(source)
        #expect(a.first?.data == b.first?.data)
        #expect(a.first?.asset == b.first?.asset)
    }
}
