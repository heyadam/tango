import Foundation
import Testing
import PaperModel
@testable import PaperEditor

@Suite struct SceneReviewTests {
    @Test func welcomeRoutesChipToOneWindow() throws {
        let launch = WelcomePromptLaunch()
        launch.enqueue(prompt: "A crane", model: .standard, force3D: true)
        let request = try #require(launch.consume(for: NSObject()))
        #expect(request.force3D)
        #expect(request.prompt == "A crane")
        #expect(launch.consume(for: NSObject()) == nil)
    }

    @Test func routingUsesIntentAndSelection() {
        #expect(SceneDirection.detect("A bonsai in a black photo studio") == .botanical)
        #expect(SceneDirection.detect("Make the mountain more realistic", existing: true) == .landscape)
        #expect(SceneDirection.detect("Better lighting", existing: true) == .general)
        #expect(SceneDirection.detect("Make it prettier", selected: true) == .general)
        #expect(SceneDirection.detect("Make it prettier") == nil)
        #expect(SceneDirection.detect("Make the 3D icon prettier", selected: true) == nil)
        for ui in ["Create a mesh gradient", "Add camera controls", "Make the 3D card better",
                   "Improve the product page layout", "A 2D mountain wallpaper"] {
            #expect(SceneDirection.detect(ui, existing: true, selected: true) == nil)
        }
        #expect(SceneDirection.detect("Orbit the camera", existing: true) != nil)
        #expect(SceneDirection.detect("Build a 3D scene with a toolbar") != nil)
        #expect(SceneDirection.detect("Build a 3-D scene") == .general)
        #expect(SceneDirection.detect("Make a 3‑D icon") == nil)
        #expect(SceneDirection.detect("Build a 3D scene with a sneaker as the hero product and an expandable card.") == .product)
        #expect(SceneDirection.detect("Make it 3D") == .general)
        #expect(SceneDirection.detect("Render a sports car") == .automotive)
        #expect(SceneDirection.detect("A photorealistic room") == .architecture)
        #expect(SceneDirection.detect("3D product shot of a watch") == .product)
    }

    @Test func manualChipTravelsWithOneQueuedMessageOnDefaultModel() async throws {
        let line = FakeTransport()
        let session = AssistantSession(store: DocumentStore()) { line }
        session.force3D = true
        await session.send("  ")
        #expect(session.force3D)
        #expect(session.enqueue("Create an origami crane"))
        #expect(!session.force3D)
        #expect(session.queued.first?.force3D == true)
        await session.sendNext()
        let start = try #require(line.sent("start").first)
        #expect(start["model"] == nil)
        let system = try #require(start["systemPrompt"] as? String)
        #expect(!system.contains(AssistantPrompt.scenes))
        let first = try #require(line.sent("user").first?["text"] as? String)
        #expect(first.contains(AssistantPrompt.scenes))
        #expect(first.count < 30_000)
        #expect(!system.contains(AssistantPrompt.sceneCreation))
        #expect((line.sent("user").first?["text"] as? String)?.contains(AssistantPrompt.sceneCreation) == true)
        #expect((line.sent("user").first?["text"] as? String)?.contains("designer selected 3D") == true)
        line.onMessage?(["type": "done"])
        await session.send("Change the button")
        let followup = try #require(line.sent("user").last?["text"] as? String)
        #expect(followup.contains("`spring`"))
        #expect(!followup.contains("3D art direction"))
        #expect(!followup.contains(AssistantPrompt.sceneCreation))
        line.onMessage?(["type": "done"])
        session.force3D = true
        await session.send("A bonsai")
        #expect(line.sent("start").count == 1)
        #expect((line.sent("user").last?["text"] as? String)?.contains("[Tango reference") == false)
        #expect((line.sent("user").last?["text"] as? String)?.contains("Bonsai technique") == true)
    }

    @Test func reviewPreservesCameraAndTracksOnlyHeroShots() async throws {
        typealias Fields = [String: Any]
        let store = DocumentStore()
        var tools = AssistantToolbox(store: store)
        let review = SceneReview()
        tools.sceneReview = review
        let op: Fields = ["op":"add_view", "kind":"scene", "name":"Stage",
                          "objects":[["name":"Marble","shape":"sphere"]],
                          "properties":["width":320,"height":320], "inputs":["cameraYaw":15]]
        let input: Fields = ["operations":[op], "preview":["scene":"Stage","review":true] as Fields]
        let plan = try #require(ScenePreparation.Plan.work("edit_document", input))
        tools.preparation = await plan.prepare()
        var edit = tools.call("edit_document", input: input)
        #expect(edit.pendingShots.count == 2)
        await edit.finishShots()
        try #require(edit.images.count == 1 && edit.text.contains("Contact sheet"), "\(edit.text)")
        #expect(!review.needsSheet)
        for invalid in ["true", 1] as [Any] {
            let bad = tools.call("view_prototype", input: ["scene":"Stage", "review":invalid])
            #expect(bad.isError && bad.text.contains("true or false"))
        }
        let again = tools.call("view_prototype", input: ["scene":"Stage", "review":true])
        #expect(again.pendingShots.isEmpty)
        #expect(again.images == edit.images)
        #expect(again.text.contains("Reused unchanged"))
        store.assets["New.txt"] = Data([42])
        let newAssets = tools.call("view_prototype", input: ["scene":"Stage", "review":true])
        #expect(newAssets.pendingShots.count == 2)
        store.assets["New.txt"] = nil
        let document = store.document
        #expect(document.screen.children.first?.scene?.number("cameraYaw") == 15)
        tools.preparation = nil
        let custom = tools.call("view_prototype", input: ["scene":"Stage","shots":[[:],["yaw":60]]])
        #expect(custom.images.count == 2)
        #expect(!custom.text.contains("previous preview"))
        review.reference = SceneDiagnostics.metrics(try #require(custom.image))
        let hero = tools.call("view_prototype", input: ["scene":"Stage","shots":[[:]]])
        #expect(hero.images.count == 1)
        #expect(hero.text.contains("Hero vs attachment"))
        #expect(hero.text.contains("Hero vs previous preview"))
        #expect(!hero.text.contains("Contact sheet"))
        #expect(store.document == document)
        let bad = tools.call("view_prototype", input: ["scene":"Stage","shots":[["yaw":20]],"review":true])
        #expect(bad.isError)
    }

    @Test func pendingChipSurvivesModelChangesInAnUnusedChat() {
        let chats = AssistantChats(store: DocumentStore()) { FakeTransport() }
        defer { chats.closeAll() }
        let draft = chats.current
        draft.force3D = true
        chats.setModel(draft.model == .haiku ? .sonnet : .haiku)
        #expect(chats.current === draft)
        #expect(draft.force3D)
        draft.newChat()
        #expect(!draft.force3D)
    }

    @Test func chipFollowsModelButIsNotConsumedByPhone() async {
        let chats = AssistantChats(store: DocumentStore()) { FakeTransport() }
        let original = chats.current
        await original.send("Hi")
        original.force3D = true
        chats.setModel(.haiku)
        let current = chats.current
        #expect(current.force3D)
        #expect(!original.force3D)
        #expect(current.enqueue("From phone", references: [], fromPhone: true))
        #expect(current.queued.first?.force3D == false)
        #expect(current.force3D)
        #expect(current.enqueue("A crane"))
        #expect(current.queued.last?.force3D == true)
        #expect(!current.force3D)
        chats.closeAll()
    }

    @Test func sheetUsesTheCabledHeroAndInvalidatesAfterAnEdit() async throws {
        typealias Fields = [String: Any]
        let store = DocumentStore()
        var tools = AssistantToolbox(store: store)
        tools.sceneReview = SceneReview()
        let operations: [Fields] = [
            ["op":"add_view", "kind":"scene", "name":"Stage", "ref":"stage",
             "properties":["width":240, "height":240], "inputs":["cameraYaw":15]],
            ["op":"add_patch", "kind":"value", "ref":"turn", "inputs":["value":47]],
            ["op":"connect", "from":"turn", "output":"value", "to":"stage", "input":"cameraYaw"]
        ]
        let edit = tools.call("edit_document", input: ["operations":operations])
        try #require(!edit.isError, "\(edit.text)")
        let document = store.document
        let query: Fields = ["scene":"Stage", "review":true]
        let first = tools.call("view_prototype", input: query)
        #expect(first.text.contains("Hero yaw 47°"))
        #expect(first.images.count == 1)
        #expect(store.document == document)
        let custom = tools.call("view_prototype", input: ["scene":"Stage","shots":[[:],["yaw":79]]])
        try #require(custom.images.count == 2)
        #expect(first.image == SceneReview.sheet(hero: custom.images[0], alternate: custom.images[1]))
        let change: Fields = ["op":"set_scene", "view":"Stage", "inputs":["cameraPitch":25]]
        #expect(!tools.call("edit_document", input: ["operations":[change]]).isError)
        let plan = try #require(ScenePreparation.Plan.work("view_prototype", query))
        tools.preparation = await plan.prepare()
        let next = tools.call("view_prototype", input: query)
        #expect(next.pendingShots.count == 2)
    }
}
