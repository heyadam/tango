#if os(macOS)
import CoreImage
import Metal

/// CPU-owned thumbnail. Keeping a frozen frame alive must never pin a Metal
/// texture, CIImage graph or command buffer.
package struct SceneIntermediateImage {
    package let name: String
    package let width, height: Int
    package let image: CGImage

    static func capture(_ surfaces: [SceneSurface]) -> [Self] {
        var images: [Self] = []
        var context: CIContext?
        for (index, surface) in surfaces.enumerated() {
            for (stage, texture) in surface.inspectionTargets {
                if context == nil { context = CIContext(mtlDevice: texture.device, options: [.cacheIntermediates: false]) }
                guard let context, let thumbnail = thumbnail(texture, context: context) else { continue }
                let name = surfaces.count == 1 ? stage : "\(index + 1) · \(surface.display.name ?? "Scene") · \(stage)"
                images.append(Self(name: name, width: texture.width, height: texture.height, image: thumbnail))
                if images.count == 12 { return images }
            }
        }
        return images
    }

    private static func thumbnail(_ texture: MTLTexture, context: CIContext) -> CGImage? {
        let scale = min(1, 512 / CGFloat(max(texture.width, texture.height)))
        let width = max(1, Int(CGFloat(texture.width) * scale))
        let height = max(1, Int(CGFloat(texture.height) * scale))
        guard let color = CGColorSpace(name: CGColorSpace.sRGB),
              let linear = CGColorSpace(name: CGColorSpace.linearSRGB),
              let source = CIImage(mtlTexture: texture, options: [.colorSpace: linear]),
              let bitmap = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                     bytesPerRow: 0, space: color, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let bytes = bitmap.data else { return nil }
        let image = source.transformed(by: .init(scaleX: scale, y: scale))
        // Metal's first row is the top of the scene. Reading directly into
        // bitmap memory keeps it the top row of the resulting CGImage.
        context.render(image, toBitmap: bytes, rowBytes: bitmap.bytesPerRow,
                       bounds: CGRect(x: 0, y: 0, width: width, height: height), format: .RGBA8, colorSpace: color)
        return bitmap.makeImage()
    }
}
#endif
