// Usage: scene-diff expected.png actual.png heatmap.png
// Decode through the same color space before comparing premultiplied bytes.
import CoreGraphics
import Foundation
import ImageIO

struct Pixels {
    let width, height: Int
    var bytes: [UInt8]
    static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    static let format = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue

    init(_ path: String) throws {
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        width = image.width
        height = image.height
        guard width <= 8192, height <= 8192 else { throw CocoaError(.fileReadTooLarge) }
        bytes = Array(repeating: 0, count: width * height * 4)
        let w = width, h = height
        try bytes.withUnsafeMutableBytes { data in
            guard let context = CGContext(data: data.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                          bytesPerRow: w * 4, space: Self.colorSpace, bitmapInfo: Self.format)
            else { throw CocoaError(.fileReadCorruptFile) }
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
    }

    func write(_ path: String) throws {
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: width * 4, space: Self.colorSpace,
                                  bitmapInfo: CGBitmapInfo(rawValue: Self.format),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let output = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, "public.png" as CFString, 1, nil)
        else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(output, image, nil)
        guard CGImageDestinationFinalize(output) else { throw CocoaError(.fileWriteUnknown) }
    }
}

func compare(_ args: [String]) throws {
    guard args.count == 4 else { throw CocoaError(.fileReadInvalidFileName) }
    let expected = try Pixels(args[1])
    var actual = try Pixels(args[2])
    guard actual.width == expected.width && actual.height == expected.height else {
        print(#"{"sizeMismatch":true}"#)
        return
    }
    var total = 0, maximum = 0, changed = 0
    for i in stride(from: 0, to: expected.bytes.count, by: 4) {
        var delta = 0
        for j in i..<(i + 4) {
            delta = max(delta, abs(Int(expected.bytes[j]) - Int(actual.bytes[j])))
        }
        total += delta
        maximum = max(maximum, delta)
        if delta > 4 { changed += 1 }
        actual.bytes[i] = UInt8(clamping: delta * 8)
        actual.bytes[i + 1] = UInt8(clamping: delta * 2)
        actual.bytes[i + 2] = 0
        actual.bytes[i + 3] = 255
    }
    if maximum > 0 { try actual.write(args[3]) }
    let count = expected.width * expected.height
    let report = ["maxDelta": Double(maximum), "meanDelta": Double(total) / Double(count),
                  "changedPercent": 100 * Double(changed) / Double(count)]
    FileHandle.standardOutput.write(try JSONEncoder().encode(report))
}

do { try compare(CommandLine.arguments) }
catch {
    FileHandle.standardError.write(Data("Image comparison failed. \(error)\n".utf8))
    exit(1)
}
