import Foundation
import Metal
import MetalKit
import PaperEngine

/// A material's maps as the scene's shaders read them: color (sRGB), a normal map
/// (OpenGL's convention, green up) and ambient occlusion, roughness and metalness in red,
/// green and blue. Any may be missing.
struct SceneMaterialMaps {
    var baseColor: MTLTexture?
    var normal: MTLTexture?
    var arm: MTLTexture?

    var emission: MTLTexture?
    var height: MTLTexture?
    var mask: MTLTexture?
}

/// Pictures read from files for scenes' materials, kept for every renderer: a texture is
/// read once however many objects and views show it.
final class SceneTextures {
    private let loader: MTKTextureLoader
    private var kept: [Key: MTLTexture?] = [:]
    private var order: [Key] = []
    /// A 4K map is 64 MB with its mips: a few dozen at most.
    static let mostKept = 24
    /// The largest file read as a picture.
    static let mostBytes = 64 * 1024 * 1024

    private struct Key: Hashable {
        var url: URL
        var isColor: Bool
    }

    init(device: MTLDevice) {
        loader = MTKTextureLoader(device: device)
    }

    /// The picture in a file, as color (sRGB) or as data (linear).
    func texture(at url: URL, isColor: Bool) -> MTLTexture? {
        let key = Key(url: url, isColor: isColor)
        if let known = kept[key] {
            if let index = order.firstIndex(of: key) { order.remove(at: index); order.append(key) }
            return known
        }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        var made: MTLTexture?
        if size > 0, size <= Self.mostBytes {
            made = try? loader.newTexture(URL: url, options: [
                .SRGB: isColor, .generateMipmaps: true,
                .textureUsage: MTLTextureUsage.shaderRead.rawValue,
                .textureStorageMode: MTLStorageMode.private.rawValue,
            ])
        }
        kept[key] = .some(made)
        order.append(key)
        while order.count > Self.mostKept { kept[order.removeFirst()] = nil }
        return made
    }

    func maps(_ files: PolyHaven.TextureSet<URL>, emission: URL?, height: URL? = nil, mask: URL? = nil) -> SceneMaterialMaps {
        SceneMaterialMaps(
            baseColor: files.baseColor.flatMap { texture(at: $0, isColor: true) },
            normal: files.normal.flatMap { texture(at: $0, isColor: false) },
            arm: files.arm.flatMap { texture(at: $0, isColor: false) },
            emission: emission.flatMap { texture(at: $0, isColor: true) },
            height: height.flatMap { texture(at: $0, isColor: false) },
            mask: mask.flatMap { texture(at: $0, isColor: false) }
        )
    }
}
