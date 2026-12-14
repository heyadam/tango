import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Each entry is a four-byte big-endian length followed by an upright JPEG or PNG.
/// A single link frame commits the ordered selection, including on a slow connection.
public nonisolated enum LinkedPhotoSelection {
    public static let maxBytes = 8 << 20
    private static let maxSide = 1600

    @concurrent static func preview(file: URL?, image: CGImage?, budget: Int, sideLimit: Int = maxSide) async throws -> Data {
        let source = file.flatMap { CGImageSourceCreateWithURL($0 as CFURL, nil) }
        var side = sideLimit
        while side > 0 {
            try Task.checkCancellation()
            let data: Data? = autoreleasepool {
                let tile: CGImage?
                if let source {
                    tile = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceThumbnailMaxPixelSize: side
                    ] as CFDictionary)
                } else if let image {
                    let scale = min(1, CGFloat(side) / CGFloat(max(image.width, image.height)))
                    let width = max(1, Int(CGFloat(image.width) * scale))
                    let height = max(1, Int(CGFloat(image.height) * scale))
                    guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                        bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
                    context.interpolationQuality = .high
                    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
                    tile = context.makeImage()
                } else { return nil }
                guard let tile else { return nil }
                let opaque = [.none, .noneSkipFirst, .noneSkipLast].contains((image ?? tile).alphaInfo)
                let bytes = NSMutableData()
                guard let destination = CGImageDestinationCreateWithData(bytes, (opaque ? UTType.jpeg : .png).identifier as CFString, 1, nil) else { return nil }
                CGImageDestinationAddImage(destination, tile, [kCGImageDestinationLossyCompressionQuality: 0.83] as CFDictionary)
                return CGImageDestinationFinalize(destination) ? bytes as Data : nil
            }
            guard let data else { throw CocoaError(.fileReadCorruptFile) }
            if data.count <= budget { return data }
            side /= 2
        }
        throw CocoaError(.fileWriteOutOfSpace)
    }

    @concurrent static func unpack(_ data: Data, into directory: URL) async throws -> [URL] {
        guard !data.isEmpty, data.count <= maxBytes else { throw CocoaError(.fileReadCorruptFile) }
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        var files: [URL] = []
        var offset = data.startIndex
        do {
            while offset < data.endIndex {
                try Task.checkCancellation()
                guard data.endIndex - offset >= 4 else { throw CocoaError(.fileReadCorruptFile) }
                let size = data[offset..<offset + 4].reduce(0) { ($0 << 8) | Int($1) }
                offset += 4
                guard size > 0, size <= data.endIndex - offset else { throw CocoaError(.fileReadCorruptFile) }
                let bytes = data.subdata(in: offset..<offset + size)
                offset += size
                guard let src = CGImageSourceCreateWithData(bytes as CFData, nil), let type = CGImageSourceGetType(src) as String?,
                      [UTType.jpeg.identifier, UTType.png.identifier].contains(type), CGImageSourceGetCount(src) == 1,
                      let properties = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
                      let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int,
                      (1...maxSide).contains(width), (1...maxSide).contains(height),
                      CGImageSourceGetStatusAtIndex(src, 0) == .statusComplete else { throw CocoaError(.fileReadCorruptFile) }
                let file = directory.appendingPathComponent(String(files.count))
                try bytes.write(to: file)
                files.append(file)
            }
            return files
        } catch {
            try? fm.removeItem(at: directory)
            throw error
        }
    }
}

extension PrototypeHost {
    public func photoSelectionPayload(_ names: [String]) async throws -> Data {
        guard !names.isEmpty, names.count <= LinkedPhotoSelection.maxBytes / 4 else { throw CocoaError(.fileWriteOutOfSpace) }
        var batch = Data()
        for (index, name) in names.enumerated() {
            try Task.checkCancellation()
            let remaining = names.count - index
            let budget = (LinkedPhotoSelection.maxBytes - batch.count) / remaining - 4
            let file = photoPicker.files[name]
            let image = file == nil ? renderer.imageProvider?(name) : nil
            let data = try await LinkedPhotoSelection.preview(file: file, image: image, budget: budget)
            var length = UInt32(data.count).bigEndian
            withUnsafeBytes(of: &length) { batch.append(contentsOf: $0) }
            batch.append(data)
        }
        return batch
    }

    public func receivePhotoSelection(_ request: UUID, payload: Data) async throws {
        guard !isStopped, runtime.acceptsPhotoSelection(request) else { return }
        let directory = photoPicker.folder.appendingPathComponent(UUID().uuidString)
        let files = try await LinkedPhotoSelection.unpack(payload, into: directory)
        guard !Task.isCancelled, !isStopped, runtime.acceptsPhotoSelection(request) else {
            try? FileManager.default.removeItem(at: directory)
            return
        }
        runtime.receivePhotoSelection(request, names: photoPicker.registerPhotos(files))
    }
}
