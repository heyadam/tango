import Foundation
import PaperEngine
import PaperModel
import PaperRender

/// What a host hands its renderer for the files scenes show: a model, an HDRI, a
/// material's maps. A name is the document's asset first; a Poly Haven name
/// (`polyhaven:<id>@1k`) is then its copy in the document (`web.polyhaven.…`), the copy on
/// this device, or (when the host may, `fetches`) downloaded, and nothing until it arrives.
public struct SceneAssetClient {
    public var assets: () -> [String: Data]
    public var fetches: () -> Bool

    public init(assets: @escaping () -> [String: Data], fetches: @escaping () -> Bool) {
        self.assets = assets
        self.fetches = fetches
    }

    public init(assets: @escaping () -> [String: Data], fetches: Bool) {
        self.init(assets: assets, fetches: { fetches })
    }

    public func model(_ name: String) -> URL? {
        if let poly = PolyHaven.Name(name) { return PolyHavenFiles.shared.model(poly, assets: assets(), fetches: fetches()) }
        return VideoFiles.assetURL(for: name, assets: assets())
    }

    public func environment(_ name: String) -> URL? {
        if let poly = PolyHaven.Name(name) { return PolyHavenFiles.shared.hdri(poly, assets: assets(), fetches: fetches()) }
        return VideoFiles.assetURL(for: name, assets: assets())
    }

    /// A Poly Haven texture's (or model's) maps, or a picture asset as a color.
    public func texture(_ name: String) -> PolyHaven.TextureSet<URL>? {
        if let poly = PolyHaven.Name(name) { return PolyHavenFiles.shared.texture(poly, assets: assets(), fetches: fetches()) }
        return VideoFiles.assetURL(for: name, assets: assets()).map { PolyHaven.TextureSet(baseColor: $0) }
    }

    /// A Poly Haven model's normal and ARM maps.
    public func modelMaps(_ name: String) -> PolyHaven.TextureSet<URL>? {
        guard let poly = PolyHaven.Name(name) else { return nil }
        return PolyHavenFiles.shared.texture(poly, as: .model, assets: assets(), fetches: fetches())
    }

    public func attach(to renderer: LayerRenderer) {
        let client = self
        renderer.modelURL = { client.model($0) }
        renderer.environmentURL = { client.environment($0) }
        renderer.shaderTextureURL = { VideoFiles.assetURL(for: $0, assets: client.assets()) }
        renderer.textureFiles = { client.texture($0) }
        renderer.modelMaps = { client.modelMaps($0) }
    }
}
