import Foundation
import Metal

/// Reads Radiance `.hdr` pictures (RGBE): the format Poly Haven's HDRIs come in. Written
/// here rather than left to ImageIO so it reads the same on the Mac and the phone, and
/// refuses what it does not know rather than guess.
nonisolated enum RadianceHDR {
    struct Picture: Equatable {
        var width: Int
        var height: Int
        /// Linear red, green, blue for each pixel, row by row from the top.
        var pixels: [Float]
    }

    /// The widest picture read, and the most pixels: a 16K HDRI is past both.
    static let mostWidth = 8192
    static let mostPixels = 8192 * 4096

    static func decode(_ data: Data) -> Picture? {
        let bytes = [UInt8](data)
        var at = 0
        func line() -> String? {
            guard at < bytes.count else { return nil }
            let start = at
            while at < bytes.count, bytes[at] != 0x0A { at += 1 }
            guard at < bytes.count else { return nil }
            defer { at += 1 }
            return String(decoding: bytes[start..<at], as: UTF8.self)
        }
        guard let magic = line(), magic.hasPrefix("#?") else { return nil }
        var format = "32-bit_rle_rgbe"
        while let header = line(), !header.isEmpty {
            if header.hasPrefix("FORMAT=") { format = String(header.dropFirst(7)) }
        }
        guard format == "32-bit_rle_rgbe", let size = line() else { return nil }
        let parts = size.split(separator: " ")
        guard parts.count == 4, parts[0] == "-Y", parts[2] == "+X",
              let height = Int(parts[1]), let width = Int(parts[3]),
              width > 0, height > 0, width <= mostWidth, height <= mostPixels / width
        else { return nil }

        var pixels = [Float](repeating: 0, count: width * height * 3)
        var scan = [UInt8](repeating: 0, count: width * 4)
        for row in 0..<height {
            guard at + 4 <= bytes.count else { return nil }
            if width >= 8, width < 32768, bytes[at] == 2, bytes[at + 1] == 2, bytes[at + 2] & 0x80 == 0,
               Int(bytes[at + 2]) << 8 | Int(bytes[at + 3]) == width {
                // New run-length: each of the four channels of the row in turn.
                at += 4
                for channel in 0..<4 {
                    var x = 0
                    while x < width {
                        guard at < bytes.count else { return nil }
                        var count = Int(bytes[at])
                        at += 1
                        if count > 128 {
                            count -= 128
                            guard count <= width - x, at < bytes.count else { return nil }
                            let value = bytes[at]
                            at += 1
                            for _ in 0..<count { scan[x * 4 + channel] = value; x += 1 }
                        } else {
                            guard count > 0, count <= width - x, at + count <= bytes.count else { return nil }
                            for index in 0..<count { scan[(x + index) * 4 + channel] = bytes[at + index] }
                            at += count
                            x += count
                        }
                    }
                }
            } else {
                // Flat: four bytes a pixel (the old run-length is not written by anyone now).
                guard at + width * 4 <= bytes.count else { return nil }
                for index in 0..<(width * 4) { scan[index] = bytes[at + index] }
                at += width * 4
            }
            for x in 0..<width {
                let exponent = scan[x * 4 + 3]
                let place = (row * width + x) * 3
                guard exponent != 0 else { continue }
                let scale = ldexpf(1, Int32(exponent) - 136)
                pixels[place] = Float(scan[x * 4]) * scale
                pixels[place + 1] = Float(scan[x * 4 + 1]) * scale
                pixels[place + 2] = Float(scan[x * 4 + 2]) * scale
            }
        }
        return Picture(width: width, height: height, pixels: pixels)
    }

    /// The picture at most `width` across, averaged down by whole halves.
    static func shrunk(_ picture: Picture, to width: Int) -> Picture {
        var picture = picture
        while picture.width > width, picture.width >= 2, picture.height >= 2 {
            let w = picture.width / 2, h = picture.height / 2
            var out = [Float](repeating: 0, count: w * h * 3)
            for y in 0..<h {
                for x in 0..<w {
                    for c in 0..<3 {
                        var sum: Float = 0
                        for (dx, dy) in [(0, 0), (1, 0), (0, 1), (1, 1)] {
                            sum += picture.pixels[((y * 2 + dy) * picture.width + x * 2 + dx) * 3 + c]
                        }
                        out[(y * w + x) * 3 + c] = sum / 4
                    }
                }
            }
            picture = Picture(width: w, height: h, pixels: out)
        }
        return picture
    }
}

/// An HDRI as the scene's shaders read it.
final class SceneEnvironment {
    /// The picture as it is, with its mips.
    let radiance: MTLTexture
    /// The same, blurred for roughness 0.2, 0.4 … 1: one mip each.
    let blurred: MTLTexture
    /// How many levels `blurred` has.
    static let levels = 5
    static let blurredWidth = 256

    init(radiance: MTLTexture, blurred: MTLTexture) {
        self.radiance = radiance
        self.blurred = blurred
    }
}

/// HDRIs read and made ready once for the device, however many scenes show them.
final class SceneEnvironments {
    private let compiler: ShaderCompiler
    private let library: MTLLibrary
    private var kept: [URL: (environment: SceneEnvironment?, problem: String?)] = [:]
    private var order: [URL] = []
    static let mostKept = 4

    /// The widest HDRI kept on the GPU: a 4K one is 64 MB with its mips at 16 bits a channel.
    #if os(iOS)
    static let mostWidth = 2048
    #else
    static let mostWidth = 4096
    #endif

    init(compiler: ShaderCompiler, library: MTLLibrary) {
        self.compiler = compiler
        self.library = library
    }

    /// The HDRI at `url`, read the first time it is asked for; nil when it cannot be read.
    func environment(at url: URL) -> SceneEnvironment? {
        if let known = kept[url] {
            if let index = order.firstIndex(of: url) { order.remove(at: index); order.append(url) }
            return known.environment
        }
        var problem: String?
        var made: SceneEnvironment?
        if let data = try? Data(contentsOf: url, options: .mappedIfSafe) {
            if let picture = RadianceHDR.decode(data) {
                made = make(RadianceHDR.shrunk(picture, to: Self.mostWidth))
                if made == nil { problem = "The HDRI could not be made ready to draw." }
            } else {
                problem = "The file is not a Radiance HDR picture."
            }
        } else {
            problem = "The file could not be read."
        }
        kept[url] = (made, problem)
        order.append(url)
        while order.count > Self.mostKept { kept[order.removeFirst()] = nil }
        return made
    }

    /// Why the HDRI at `url` shows nothing, or nil.
    func problem(at url: URL) -> String? {
        _ = environment(at: url)
        return kept[url]?.problem
    }

    private func make(_ picture: RadianceHDR.Picture) -> SceneEnvironment? {
        let device = compiler.device
        let mips = Int(log2(Double(max(picture.width, picture.height)))) + 1
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: picture.width, height: picture.height, mipmapped: true)
        descriptor.mipmapLevelCount = mips
        descriptor.usage = .shaderRead
        descriptor.storageMode = .shared
        let blurredWidth = SceneEnvironment.blurredWidth
        let blurredDescriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: blurredWidth, height: blurredWidth / 2, mipmapped: true)
        blurredDescriptor.mipmapLevelCount = SceneEnvironment.levels
        blurredDescriptor.usage = [.shaderRead, .shaderWrite, .pixelFormatView]
        blurredDescriptor.storageMode = .private
        guard let radiance = device.makeTexture(descriptor: descriptor), let blurred = device.makeTexture(descriptor: blurredDescriptor),
              let function = library.makeFunction(name: "environment_prefilter"),
              let pipeline = try? device.makeComputePipelineState(function: function)
        else { return nil }
        var halves = [Float16](repeating: 0, count: picture.width * picture.height * 4)
        for index in 0..<(picture.width * picture.height) {
            for channel in 0..<3 {
                let value = picture.pixels[index * 3 + channel]
                halves[index * 4 + channel] = Float16(value.isFinite ? min(max(value, 0), 65000) : 0)
            }
            halves[index * 4 + 3] = 1
        }
        radiance.replace(region: MTLRegionMake2D(0, 0, picture.width, picture.height), mipmapLevel: 0, withBytes: halves, bytesPerRow: picture.width * 8)

        guard let buffer = compiler.queue.makeCommandBuffer(), let blit = buffer.makeBlitCommandEncoder() else { return nil }
        blit.generateMipmaps(for: radiance)
        blit.endEncoding()
        for level in 0..<SceneEnvironment.levels {
            guard let view = blurred.makeTextureView(pixelFormat: .rgba16Float, textureType: .type2D, levels: level..<(level + 1), slices: 0..<1),
                  let encoder = buffer.makeComputeCommandEncoder() else { return nil }
            var settings = SIMD4<Float>(Float(level + 1) / Float(SceneEnvironment.levels), Float(picture.width), Float(mips - 1), 0)
            encoder.setComputePipelineState(pipeline)
            encoder.setTexture(radiance, index: 0)
            encoder.setTexture(view, index: 1)
            encoder.setBytes(&settings, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
            let group = MTLSize(width: 8, height: 8, depth: 1)
            let groups = MTLSize(width: (view.width + 7) / 8, height: (view.height + 7) / 8, depth: 1)
            encoder.dispatchThreadgroups(groups, threadsPerThreadgroup: group)
            encoder.endEncoding()
        }
        buffer.label = "HDRI"
        // Every scene is drawn on the same queue after this, and the textures' hazards are
        // tracked, so the first scene reads them finished (as the cloud noise is made).
        buffer.commit()
        return SceneEnvironment(radiance: radiance, blurred: blurred)
    }
}
