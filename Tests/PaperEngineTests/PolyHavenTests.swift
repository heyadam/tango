import Foundation
import Testing
import PaperModel
@testable import PaperEngine

/// The Poly Haven patches: one listing a run, searched here, each row an asset named for a
/// scene; and the scene inputs those names are cabled into. Nothing here reaches the network.
@Suite struct PolyHavenTests {
    static let listing = #"""
    {
      "sunset_jhbcentral": {"name": "Sunset JHB Central", "type": 0, "download_count": 900,
        "categories": ["outdoor", "urban", "sunrise-sunset"], "tags": ["city", "golden"], "authors": {"Greg Zaal": "All"}},
      "studio_small_09": {"name": "Studio Small 09", "type": 0, "download_count": 5000,
        "categories": ["studio", "indoor"], "tags": ["softbox"], "authors": {"Sergej Majboroda": "All"}},
      "rainforest_trail": {"name": "Rainforest Trail", "type": 0, "download_count": 900,
        "categories": ["outdoor", "nature"], "tags": ["trees", "green"], "authors": {"Andreas Mischok": "All", "Greg Zaal": "Photography"}},
      "../etc/passwd": {"name": "Nope", "type": 0, "download_count": 99999, "categories": [], "tags": []}
    }
    """#

    @Test func aListingWithOverflowingNumbersKeepsTheSameAssetsOffline() throws {
        let data = Data(#"{"sky":{"name":"Sky","authors":{"Ann":{"role":-1e309}},"download_count":-1e309,"tags":["blue"]}}"#.utf8)
        let saved = try #require(PolyHaven.slimmed(data))
        let assets = PolyHaven.assets(in: saved)
        #expect(assets == PolyHaven.assets(in: data))
        let sky = try #require(assets.first)
        #expect(sky.name == "Sky" && sky.authors == "Ann" && sky.tags == ["blue"])
        #expect(sky.downloads == -Double.greatestFiniteMagnitude)
    }

    @Test func namesReadBackAndRefuseWhatIsNotOne() throws {
        let name = try #require(PolyHaven.Name("polyhaven:sunset_jhbcentral@2k"))
        #expect(name.slug == "sunset_jhbcentral" && name.resolution == "2k")
        #expect(name.description == "polyhaven:sunset_jhbcentral@2k")
        #expect(PolyHaven.Name("polyhaven:ArmChair_01")?.resolution == "1k")
        #expect(PolyHaven.Name("Studio") == nil)
        #expect(PolyHaven.Name("polyhaven:../x@1k") == nil)
        #expect(PolyHaven.Name("polyhaven:a/b@1k") == nil)
        #expect(PolyHaven.Name("polyhaven:sky@16k") == nil)
        #expect(name.hdriAsset == "web.polyhaven.sunset_jhbcentral.2k.hdr")
        #expect(name.modelAsset == "web.polyhaven.sunset_jhbcentral.2k.usdz")
        #expect(name.textureAssets.all == [
            "web.polyhaven.sunset_jhbcentral.2k.diff.jpg", "web.polyhaven.sunset_jhbcentral.2k.nor.jpg", "web.polyhaven.sunset_jhbcentral.2k.arm.jpg",
        ])
        // A model's color is in its USDZ: no color map of its own.
        #expect(name.assets(as: .model) == [name.modelAsset, name.textureAssets.normal!, name.textureAssets.arm!])
        #expect(PolyHaven.isAllowed(URL(string: "https://dl.polyhaven.org/file/x.hdr")))
        #expect(!PolyHaven.isAllowed(URL(string: "http://dl.polyhaven.org/file/x.hdr")))
        #expect(!PolyHaven.isAllowed(URL(string: "https://dl.polyhaven.org.evil.example/x")))
    }

    @Test func anHDRIIsListedOnceSearchedHereAndNamedForAScene() throws {
        var document = Document()
        let patch = document.graph.add(PatchNode(kind: PatchKind.polyHavenHDRI, inputs: ["resolution": .text("2K")]))
        let runtime = Runtime(document: document)
        var sent: [NetworkRequest] = []
        runtime.requestHandler = { sent.append($0) }
        runtime.advance(seconds: 0.1)
        let list = try #require(sent.first)
        #expect(sent.count == 1)
        #expect(list.url == "https://api.polyhaven.com/assets?type=hdris")
        #expect(list.service == PolyHaven.service)
        #expect(runtime.outputValue(PortRef(node: patch, port: "loading")) == .bool(true))

        runtime.complete(list.id, with: NetworkResponse(status: 200, body: Data(Self.listing.utf8)))
        runtime.advance(seconds: 0.1)
        // The most downloaded first; a tie goes by id. An id that could leave a folder is dropped.
        #expect(runtime.outputValue(PortRef(node: patch, port: "count")) == .number(3))
        #expect(runtime.outputValue(PortRef(node: patch, port: "environment")) == .text("polyhaven:studio_small_09@2k"))
        #expect(runtime.outputValue(PortRef(node: patch, port: "name")) == .text("Studio Small 09"))
        #expect(runtime.outputValue(PortRef(node: patch, port: "authors")) == .text("Sergej Majboroda"))
        #expect(runtime.outputValue(PortRef(node: patch, port: "id")) == .text("studio_small_09"))
        // Loading until the thumbnail is here.
        #expect(runtime.outputValue(PortRef(node: patch, port: "loading")) == .bool(true))
        let thumbnail = try #require(sent.first { $0.url.hasPrefix("https://cdn.polyhaven.com/") })
        #expect(thumbnail.url == "https://cdn.polyhaven.com/asset_img/thumbs/studio_small_09.png?width=256&height=256")
        #expect(thumbnail.service == PolyHaven.service)
        runtime.complete(thumbnail.id, with: NetworkResponse(status: 200, body: Data([0x89, 0x50]), headers: ["content-type": "image/png"]))
        runtime.advance(seconds: 0.1)
        #expect(runtime.outputValue(PortRef(node: patch, port: "thumbnail")) == .text(NetworkRequest.pictureName(for: thumbnail.id)))
        #expect(runtime.outputValue(PortRef(node: patch, port: "loading")) == .bool(false))

        // A search and a category narrow the listing without asking again.
        func set(_ port: String, _ value: Value) {
            document.graph.nodes[document.graph.nodes.firstIndex { $0.id == patch }!].inputs[port] = value
            runtime.update(document: document)
            runtime.advance(seconds: 0.1)
        }
        set("query", .text("Green trees"))
        #expect(runtime.outputValue(PortRef(node: patch, port: "environment")) == .text("polyhaven:rainforest_trail@2k"))
        set("query", .text(""))
        set("category", .text("Urban"))
        #expect(runtime.outputValue(PortRef(node: patch, port: "environment")) == .text("polyhaven:sunset_jhbcentral@2k"))
        set("category", .text("Night"))
        #expect(runtime.outputValue(PortRef(node: patch, port: "environment")) == .text(""))
        #expect(runtime.outputValue(PortRef(node: patch, port: "error"))?.textValue.isEmpty == false)
        // A resolution it does not offer is the smallest.
        set("category", .text("All"))
        set("resolution", .text("16K"))
        #expect(runtime.outputValue(PortRef(node: patch, port: "environment")) == .text("polyhaven:studio_small_09@1k"))
        #expect(sent.filter { $0.url.contains("/assets") }.count == 1)
        #expect(!runtime.needsAnotherFrame)
    }

    @Test func eachKindListsItsOwnTypeAndALoopIsOneListing() throws {
        var document = Document()
        let model = document.graph.add(PatchNode(kind: PatchKind.polyHavenModel))
        let texture = document.graph.add(PatchNode(kind: PatchKind.polyHavenTexture))
        let loop = document.graph.add(PatchNode(kind: "loop", inputs: ["count": .number(4)]))
        document.graph.connect(from: PortRef(node: loop, port: "index"), to: PortRef(node: model, port: "index"))
        let runtime = Runtime(document: document)
        var sent: [NetworkRequest] = []
        runtime.requestHandler = { sent.append($0) }
        runtime.advance(seconds: 0.1)
        #expect(Set(sent.map(\.url)) == ["https://api.polyhaven.com/assets?type=models", "https://api.polyhaven.com/assets?type=textures"])
        let models = try #require(sent.first { $0.url.hasSuffix("models") })
        runtime.complete(models.id, with: NetworkResponse(status: 200, body: Data(Self.listing.utf8)))
        runtime.advance(seconds: 0.1)
        #expect(runtime.outputValues(PortRef(node: model, port: "model")) == [
            .text("polyhaven:studio_small_09@1k"), .text("polyhaven:rainforest_trail@1k"),
            .text("polyhaven:sunset_jhbcentral@1k"), .text("polyhaven:studio_small_09@1k"),
        ])
        // One thumbnail an asset, however many rows show it.
        #expect(sent.filter { $0.url.hasPrefix("https://cdn.polyhaven.com/") }.count == 3)
        #expect(sent.filter { $0.url.hasSuffix("models") }.count == 1)
        #expect(runtime.outputValue(PortRef(node: texture, port: "loading")) == .bool(true))
    }

    @Test func aRefusedListingIsSaidAndNextAsksAgain() throws {
        var document = Document()
        let patch = document.graph.add(PatchNode(kind: PatchKind.polyHavenTexture))
        let runtime = Runtime(document: document)
        var sent: [NetworkRequest] = []
        runtime.requestHandler = { sent.append($0) }
        runtime.advance(seconds: 0.1)
        runtime.complete(sent[0].id, with: NetworkResponse(status: 429, body: Data()))
        runtime.advance(seconds: 0.5)
        #expect(runtime.outputValue(PortRef(node: patch, port: "error"))?.textValue.contains("busy") == true)
        #expect(sent.count == 1)
        #expect(!runtime.needsAnotherFrame)

        // Next is a pulse input: a stored one never fires, so send it the way a tap would.
        var pulsed = document
        pulsed.graph.nodes[pulsed.graph.nodes.firstIndex { $0.id == patch }!].inputs["next"] = .pulse(true)
        runtime.update(document: pulsed)
        runtime.advance(seconds: 1.0 / 60)
        runtime.update(document: document)
        runtime.advance(seconds: 0.1)
        #expect(sent.count == 2)
        runtime.complete(sent[1].id, with: NetworkResponse(status: 200, body: Data(Self.listing.utf8)))
        runtime.advance(seconds: 0.1)
        #expect(runtime.outputValue(PortRef(node: patch, port: "texture")) == .text("polyhaven:studio_small_09@1k"))
        #expect(runtime.outputValue(PortRef(node: patch, port: "error")) == .text(""))
    }

    // MARK: What a scene takes

    func document(_ scene: SceneUse) -> (Document, Layer) {
        var view = Layer.new(.scene)
        view.scene = scene
        var screen = Layer.new(.screen)
        screen.children = [view]
        return (Document(screen: screen), view)
    }

    @Test func aPatchCablesAModelATextureAndAnEnvironmentIntoAScene() throws {
        let statue = SceneObject(id: "statue", name: "Statue", shape: .model, model: "old.usdz")
        let floor = SceneObject(id: "floor", name: "Floor", shape: .plane)
        let (made, view) = document(SceneUse(objects: [statue, floor]))
        var document = made
        let node = try #require(document.graph.viewNode(layer: view.id))
        let ports = PatchRegistry.standard.ports(for: node)
        #expect(ports.input("scene.statue.model")?.type == .text)
        #expect(ports.input("scene.floor.texture")?.type == .text)
        #expect(ports.input("scene.backdrop")?.type == .bool)
        let model = document.graph.add(PatchNode(kind: "value", inputs: ["value": .text("polyhaven:food_apple_01@1k")], valueType: .text))
        let texture = document.graph.add(PatchNode(kind: "value", inputs: ["value": .text("polyhaven:rock_wall_08@2k")], valueType: .text))
        let sky = document.graph.add(PatchNode(kind: "value", inputs: ["value": .text("polyhaven:sunset_jhbcentral@1k")], valueType: .text))
        for (from, port) in [(model, "scene.statue.model"), (texture, "scene.floor.texture"), (sky, "scene.environment")] {
            let to = PortRef(node: node.id, port: port)
            #expect(PatchRegistry.standard.canConnect(from: PortRef(node: from, port: "value"), to: to, in: document.graph))
            document.graph.connect(from: PortRef(node: from, port: "value"), to: to)
        }
        // Before the cable the file chosen in the Inspector is shown.
        #expect(statue.modelName == "old.usdz")
        let runtime = Runtime(document: document)
        runtime.tick(dt: 1.0 / 60)
        let scene = try #require(runtime.resolved.find(view.id)?.scene)
        #expect(scene.object("statue")?.modelName == "polyhaven:food_apple_01@1k")
        #expect(scene.object("floor")?.textureName == "polyhaven:rock_wall_08@2k")
        #expect(scene.environmentFile == "polyhaven:sunset_jhbcentral@1k")
        #expect(SceneUse().environmentFile == nil)
    }

    @Test func onlyWhatHasASurfaceTakesATextureAndOnlyModelsAModel() {
        #expect(SceneObject.inputs(for: .model).contains { $0.id == "model" })
        #expect(SceneObject.inputs(for: .particles).contains { $0.id == "model" })
        #expect(!SceneObject.inputs(for: .box).contains { $0.id == "model" })
        #expect(SceneObject.inputs(for: .box).contains { $0.id == "texture" })
        #expect(!SceneObject.inputs(for: .cloud).contains { $0.id == "texture" || $0.id == "textureScale" })
        // A model with neither a file nor a cable shows nothing.
        #expect(SceneObject(shape: .model).modelName == nil)
        #expect(SceneObject(shape: .model, model: "").modelName == nil)
    }
}
