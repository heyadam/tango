import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import PaperEngine
import PaperModel

#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

/// The pictures a running prototype shows, by the name a view's `image` gives: the
/// document's assets, pictures a Network Request or an AI patch brought (which live with
/// whoever runs the prototype, not in the document), photos the Camera took, and the files
/// of extensions. A renderer's `imageProvider` asks here.
public final class PictureStore {
    public init() {}

    // Keep only weak identities so metadata never extends the life of a decoded image.
    private final class Sample {
        weak var image: CGImage?
        let info: PictureInfo
        init(_ image: CGImage, _ info: PictureInfo) { self.image = image; self.info = info }
    }
    private var samples: [String: Sample] = [:]
    private var sampleOrder: [String] = []
    private(set) var metadataSamples = 0

    func info(for image: CGImage, named name: String) -> PictureInfo {
        // The decoded, kept and camera caches own these images. Identity also catches
        // a new camera frame or a same-name replacement of exactly the same dimensions.
        if let sample = samples[name], sample.image === image {
            Self.touch(name, in: &sampleOrder)
            return sample.info
        }
        metadataSamples += 1
        let stem = (name as NSString).deletingPathExtension.lowercased()
        let scale = stem.hasSuffix("@3x") ? 3.0 : stem.hasSuffix("@2x") ? 2.0 : 1.0
        let info = PictureInfo(width: Double(image.width) / scale, height: Double(image.height) / scale,
                               scale: scale, color: dominantColor(image))
        if samples[name] != nil {
            Self.touch(name, in: &sampleOrder)
        } else {
            if sampleOrder.count >= 128 { samples[sampleOrder.removeFirst()] = nil }
            sampleOrder.append(name)
        }
        samples[name] = Sample(image, info)
        return info
    }

    /// Group a small thumbnail into RGB buckets. Average the winning bucket, ignoring transparent pixels.
    private func dominantColor(_ image: CGImage) -> ColorValue {
        let side = 24
        guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
            let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return .clear }
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        var buckets = Array(repeating: SIMD4<Int32>.zero, count: 512)
        var best = 0
        for i in stride(from: 0, to: side * side * 4, by: 4) {
            let alpha = Int(pixels[i + 3])
            guard alpha > 32 else { continue }
            let r = Int(pixels[i]) * 255 / alpha, g = Int(pixels[i+1]) * 255 / alpha, b = Int(pixels[i+2]) * 255 / alpha
            let bin = (min(255, r) >> 5) * 64 + (min(255, g) >> 5) * 8 + (min(255, b) >> 5)
            buckets[bin] &+= SIMD4(Int32(r), Int32(g), Int32(b), 1)
            if buckets[bin].w > buckets[best].w { best = bin }
        }
        let bucket = buckets[best]
        guard bucket.w > 0 else { return .clear }
        let total = Double(bucket.w) * 255
        return ColorValue(red: Double(bucket.x) / total, green: Double(bucket.y) / total, blue: Double(bucket.z) / total)
    }

    private var fields: [String: (CGImage, SceneHeightField)] = [:]

    /// Only the Surface Sample patch needs CPU access to a relief map.
    func heightField(_ name: String, assets: [String: Data]) -> SceneHeightField? {
        guard let image = asset(named: name, in: assets) else { return nil }
        if let (source, field) = fields[name], source === image { return field }
        let w = image.width, h = image.height
        guard w > 0, h > 0, w <= 4096, h <= 4096,
              let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var samples = [UInt8](repeating: 0, count: w*h)
        withExtendedLifetime(context) {
            for i in samples.indices { samples[i] = bytes[4*i] }
        }
        guard let field = SceneHeightField(width: w, height: h, samples: samples) else { return nil }
        if fields.count >= 4 { fields.removeAll() }
        fields[name] = (image, field)
        return field
    }

    // MARK: Decoding

    /// A picture file's bytes as a picture, or nil when they are not one. A photo whose
    /// file says it is stored turned (EXIF orientation, as a phone's camera writes it) is
    /// turned upright, on both platforms: `UIImage.cgImage` hands back the pixels as stored.
    public nonisolated static func decode(_ data: Data) -> CGImage? {
        if let upright = uprightIfTurned(data) { return upright }
        #if canImport(AppKit)
        return NSImage(data: data)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        #else
        return UIImage(data: data)?.cgImage
        #endif
    }

    /// The picture drawn upright when its file says it is stored turned, or nil when it is
    /// not turned (or ImageIO cannot read it).
    nonisolated static func uprightIfTurned(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue, orientation > 1, orientation <= 8,
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue, width > 0, height > 0
        else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(width, height),
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// What a decoded picture costs to keep, in bytes.
    nonisolated static func cost(of picture: CGImage?) -> Int {
        guard let picture else { return 0 }
        return max(picture.bytesPerRow * picture.height, picture.width * picture.height * 4)
    }

    // MARK: Finding a picture

    /// Photos the Camera patch took (`capture:N`) that the host's device services keep
    /// themselves (the Mac's `DeviceServices`). A host can keep them here instead
    /// (`keepPhoto`), so they last as long as the prototype rather than the view showing it.
    public var libraryPhoto: ((String) -> CGImage?)?
    public var captured: ((String) -> CGImage?)?

    /// How many photos are kept; past it the oldest goes.
    public static let mostPhotos = 5
    private var photos: [String: CGImage] = [:]
    private var photoOrder: [String] = []
    private var photoCount = 0

    /// Keeps a photo the Camera patch took, and gives the name its Photo output carries.
    public func keepPhoto(_ image: CGImage) -> String {
        photoCount += 1
        let name = "capture:\(photoCount)"
        photos[name] = image
        photoOrder.append(name)
        while photoOrder.count > Self.mostPhotos {
            photos.removeValue(forKey: photoOrder.removeFirst())
        }
        return name
    }

    /// The picture `name` stands for, or nil.
    public func picture(named name: String, assets: [String: Data], registry: PatchRegistry?) -> CGImage? {
        // Photos taken by the Camera patch live with the host, not in the document.
        if name.hasPrefix("capture:") { return photos[name] ?? captured?(name) }
        // So do pictures a Network Request fetched or an AI patch made.
        if name.hasPrefix("fetched:") || name.hasPrefix("ai:") || name.hasPrefix("snapshot:") { return kept(named: name) }
        if name.hasPrefix("library:") {
            if let cached = kept(named: name) { return cached }
            guard let image = libraryPhoto?(name) else { return nil }
            keep(image, named: name)
            return image
        }
        // A picture a view of an extension draws is one of the extension's own files.
        if let image = ExtensionImages.image(name, in: registry) { return image }
        return asset(named: name, in: assets)
    }

    // MARK: Assets

    private var decoded: [String: (data: Data, picture: CGImage?, cost: Int)] = [:]
    /// The decoded assets, the one shown longest ago first.
    private var decodedOrder: [String] = []
    private var decodedBytes = 0
    /// How many decoded assets are remembered at most.
    static let mostDecoded = 256
    /// How many bytes of decoded assets are remembered at most; past it the one shown
    /// longest ago goes first. A picture larger than this alone is still kept, alone.
    static let mostDecodedBytes = 256 * 1024 * 1024

    /// How many times an asset's bytes were made into a picture; for tests.
    private(set) var decodes = 0
    /// How many bytes the decoded assets hold now; for tests.
    var decodedCost: Int { decodedBytes }

    /// An asset of the document as a picture. A renderer asks on every frame it draws, so
    /// the bytes are decoded once and again only when the asset's bytes change.
    public func asset(named name: String, in assets: [String: Data]) -> CGImage? {
        guard let data = assets[name] else { return nil }
        if let known = decoded[name], known.data.count == data.count,
           Self.sameStorage(known.data, data) || known.data == data {
            Self.touch(name, in: &decodedOrder)
            return known.picture
        }
        // Pictures of assets the document no longer has are let go.
        if decoded.count > assets.count {
            for gone in decoded.keys where assets[gone] == nil { forgetDecoded(gone) }
        }
        forgetDecoded(name)
        decodes += 1
        let picture = Self.decode(data)
        let cost = Self.cost(of: picture)
        decoded[name] = (data, picture, cost)
        decodedOrder.append(name)
        decodedBytes += cost
        // The one shown longest ago goes first, one at a time: never all at once, which made
        // every picture of a large document decode again on the next frame.
        while decodedOrder.count > 1, decodedOrder.count > Self.mostDecoded || decodedBytes > Self.mostDecodedBytes {
            forgetDecoded(decodedOrder[0])
        }
        return picture
    }

    private func forgetDecoded(_ name: String) {
        guard let gone = decoded.removeValue(forKey: name) else { return }
        decodedBytes -= gone.cost
        decodedOrder.removeAll { $0 == name }
    }

    private static func touch(_ name: String, in order: inout [String]) {
        guard order.last != name, let index = order.firstIndex(of: name) else { return }
        order.remove(at: index)
        order.append(name)
    }

    private nonisolated static func sameStorage(_ a: Data, _ b: Data) -> Bool {
        a.withUnsafeBytes { first in b.withUnsafeBytes { second in first.baseAddress == second.baseAddress } }
    }

    // MARK: Kept pictures

    private var keptPictures: [String: (picture: CGImage, cost: Int)] = [:]
    private var keptOrder: [String] = []
    private var keptBytes = 0
    /// How many fetched and made pictures are kept; the one shown longest ago goes first.
    public static let mostKept = 64
    /// How many bytes of fetched and made pictures are kept at most, the same way.
    public static let mostKeptBytes = 192 * 1024 * 1024
    /// How many bytes the kept pictures hold now; for tests.
    var keptCost: Int { keptBytes }

    /// A kept picture, which now counts as just shown.
    public func kept(named name: String) -> CGImage? {
        guard let entry = keptPictures[name] else { return nil }
        Self.touch(name, in: &keptOrder)
        return entry.picture
    }

    public func keep(_ picture: CGImage, named name: String) {
        if let old = keptPictures.removeValue(forKey: name) {
            keptBytes -= old.cost
            keptOrder.removeAll { $0 == name }
        }
        let cost = Self.cost(of: picture)
        keptPictures[name] = (picture, cost)
        keptOrder.append(name)
        keptBytes += cost
        while keptOrder.count > 1, keptOrder.count > Self.mostKept || keptBytes > Self.mostKeptBytes {
            let first = keptOrder.removeFirst()
            if let gone = keptPictures.removeValue(forKey: first) { keptBytes -= gone.cost }
        }
    }

    /// What a Network Request patch is told of an answer. One labelled a picture is kept
    /// under the name the patch's Image output gives; one labelled a picture that is not
    /// one (a broken file, an error mislabelled) reaches the patch as text, rather than as
    /// an Image naming nothing.
    public func settle(_ response: NetworkResponse, for id: UUID, keepsPicture: Bool = true) -> NetworkResponse {
        var response = response
        guard keepsPicture, response.error == nil,
              response.headers["content-type"]?.lowercased().hasPrefix("image/") == true else { return response }
        if let picture = Self.decode(response.body) {
            keep(picture, named: NetworkRequest.pictureName(for: id))
        } else {
            response.headers["content-type"] = "application/octet-stream"
        }
        return response
    }
}

/// The pictures that views of extensions draw. A drawing names one as
/// `ext:<extension id>/<path>`, and it is looked for among that extension's files only.
public enum ExtensionImages {
    /// Decoded pictures by what is in their file, so two files of the same length (an
    /// extension changed in place, its version not) are never mistaken for each other.
    private static let cache: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.totalCostLimit = mostBytes
        return cache
    }()
    /// How many bytes of decoded pictures are kept at most.
    static let mostBytes = 64 * 1024 * 1024

    /// The digest of each file last asked for, by extension and path, with its bytes (an
    /// extension's files are small, and holding them keeps their memory from being used for
    /// other bytes): a drawing asks every frame, and they are hashed again only when they change.
    private static var digests: [String: (data: Data, digest: String)] = [:]

    static func digest(of data: Data, at place: String) -> String {
        if let known = digests[place], known.data.count == data.count,
           known.data.withUnsafeBytes({ first in data.withUnsafeBytes { first.baseAddress == $0.baseAddress } }) {
            return known.digest
        }
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        if digests.count >= 512 { digests.removeAll() }
        digests[place] = (data, digest)
        return digest
    }

    public static func image(_ name: String, in registry: PatchRegistry?) -> CGImage? {
        guard name.hasPrefix("ext:"), let registry else { return nil }
        let rest = name.dropFirst(4)
        guard let slash = rest.firstIndex(of: "/") else { return nil }
        let id = String(rest[..<slash]), path = String(rest[rest.index(after: slash)...])
        guard let member = registry.extensions.member(id), member.isAvailable, let data = member.package.files[path] else { return nil }
        let key = digest(of: data, at: "\(id)/\(path)") as NSString
        if let known = cache.object(forKey: key) { return known }
        guard let image = PictureStore.decode(data) else { return nil }
        cache.setObject(image, forKey: key, cost: PictureStore.cost(of: image))
        return image
    }
}
