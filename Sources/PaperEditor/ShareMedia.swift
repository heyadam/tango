import AVFoundation
import CryptoKit
import Foundation
import ImageIO
import Synchronization
import UniformTypeIdentifiers

/// A document's asset made fit for a browser, for a shared page (`ShareBundle`, Web/BUNDLE.md).
///
/// The name an asset has in the document never changes: the engine names it, so the page
/// must find it under the same name whatever is inside. What is inside may:
///
/// - **Pictures** in PNG, JPEG, GIF, WebP, AVIF or SVG are kept as they are. Others (HEIC,
///   TIFF, BMP…) become PNG when they have transparency and JPEG when they do not.
/// - **Videos** are always made again as H.264 and AAC in an `.mp4`: a QuickTime movie or
///   HEVC does not play in every browser, and the engine scrubs a video by seeking, which
///   is only quick with a key frame every half second and no reordered frames.
/// - **Sounds** in MP3, AAC/M4A, WAV, FLAC or Ogg are kept; CAF and AIFF become AAC in M4A.
/// - **Fonts** and anything else are kept, with their type.
///
/// Conversions are kept for the rest of the session by the bytes they were made from, so a
/// share sheet that makes its page again as the title is typed does not transcode again.
nonisolated enum ShareMedia {
    /// What an asset is to a browser.
    enum Kind: Equatable, Sendable {
        /// A picture a browser shows as it is (`type` its MIME type), or one to convert.
        case picture(type: String?)
        case video
        case sound(type: String?)
        case font(type: String)
        case other(type: String)
    }

    /// An asset as it goes into a page.
    struct Converted: Equatable, Sendable {
        var type: String
        var data: Data
    }

    enum ConversionError: Error, LocalizedError {
        case unreadable(String)
        case failed(String, String)

        var errorDescription: String? {
            switch self {
            case let .unreadable(name): "“\(name)” could not be read to make it playable in a browser."
            case let .failed(name, reason): "“\(name)” could not be converted for a browser: \(reason)"
            }
        }
    }

    // MARK: What it is

    /// What `name` holds: by its extension, or when that says nothing, by its first bytes.
    static func kind(name: String, data: Data) -> Kind {
        let ext = (name as NSString).pathExtension.lowercased()
        return kind(extension: ext.isEmpty || kindByExtension[ext] == nil ? sniff(data) ?? ext : ext)
    }

    private static func kind(extension ext: String) -> Kind {
        kindByExtension[ext] ?? .other(type: "application/octet-stream")
    }

    private static let kindByExtension: [String: Kind] = [
        "png": .picture(type: "image/png"), "jpg": .picture(type: "image/jpeg"), "jpeg": .picture(type: "image/jpeg"),
        "gif": .picture(type: "image/gif"), "webp": .picture(type: "image/webp"), "avif": .picture(type: "image/avif"),
        "svg": .picture(type: "image/svg+xml"),
        "heic": .picture(type: nil), "heif": .picture(type: nil), "tif": .picture(type: nil), "tiff": .picture(type: nil),
        "bmp": .picture(type: nil), "jp2": .picture(type: nil), "psd": .picture(type: nil), "ico": .picture(type: nil),
        "mov": .video, "mp4": .video, "m4v": .video, "qt": .video,
        "mp3": .sound(type: "audio/mpeg"), "m4a": .sound(type: "audio/mp4"), "aac": .sound(type: "audio/aac"),
        "wav": .sound(type: "audio/wav"), "flac": .sound(type: "audio/flac"), "ogg": .sound(type: "audio/ogg"),
        "oga": .sound(type: "audio/ogg"),
        "caf": .sound(type: nil), "aif": .sound(type: nil), "aiff": .sound(type: nil), "aifc": .sound(type: nil),
        "ttf": .font(type: "font/ttf"), "otf": .font(type: "font/otf"), "woff": .font(type: "font/woff"), "woff2": .font(type: "font/woff2"),
        "json": .other(type: "application/json"), "txt": .other(type: "text/plain"), "csv": .other(type: "text/csv"),
    ]

    /// The extension the bytes look like, from their signature, or nil.
    static func sniff(_ data: Data) -> String? {
        let bytes = [UInt8](data.prefix(16))
        func starts(_ prefix: [UInt8], at offset: Int = 0) -> Bool {
            bytes.count >= offset + prefix.count && Array(bytes[offset..<(offset + prefix.count)]) == prefix
        }
        func ascii(_ text: String, at offset: Int = 0) -> Bool { starts(Array(text.utf8), at: offset) }
        if starts([0x89, 0x50, 0x4E, 0x47]) { return "png" }
        if starts([0xFF, 0xD8, 0xFF]) { return "jpg" }
        if ascii("GIF8") { return "gif" }
        if ascii("RIFF"), ascii("WEBP", at: 8) { return "webp" }
        if ascii("RIFF"), ascii("WAVE", at: 8) { return "wav" }
        if ascii("FORM"), ascii("AIF", at: 8) { return "aiff" }
        if ascii("caff") { return "caf" }
        if ascii("fLaC") { return "flac" }
        if ascii("OggS") { return "ogg" }
        if ascii("ID3") || starts([0xFF, 0xFB]) || starts([0xFF, 0xF3]) || starts([0xFF, 0xF2]) { return "mp3" }
        if ascii("wOFF") { return "woff" }
        if ascii("wOF2") { return "woff2" }
        if ascii("OTTO") { return "otf" }
        if starts([0x00, 0x01, 0x00, 0x00]) || ascii("true") { return "ttf" }
        if ascii("II*") || starts([0x4D, 0x4D, 0x00, 0x2A]) { return "tiff" }
        if ascii("BM") { return "bmp" }
        if ascii("ftyp", at: 4) {
            let brand = String(decoding: bytes[8..<min(12, bytes.count)], as: UTF8.self)
            switch brand {
            case "qt  ": return "mov"
            case "heic", "heix", "mif1", "msf1", "hevc": return "heic"
            case "avif", "avis": return "avif"
            case "M4A ", "M4B ": return "m4a"
            default: return "mp4"
            }
        }
        if let text = String(data: data.prefix(512), encoding: .utf8), text.contains("<svg") { return "svg" }
        return nil
    }

    // MARK: Converting

    private static let made = Mutex<[String: Converted]>([:])

    /// `data` as a browser takes it, as `ShareMedia` describes.
    @concurrent
    static func converted(name: String, data: Data) async throws -> Converted {
        let kind = kind(name: name, data: data)
        switch kind {
        case let .picture(type?), let .sound(type?), let .font(type), let .other(type):
            return Converted(type: type, data: data)
        case .picture(nil), .video, .sound(nil):
            break
        }
        let key = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() + "\(kind)"
        if let done = made.withLock({ $0[key] }) { return done }
        let result: Converted
        switch kind {
        case .video: result = Converted(type: "video/mp4", data: try await transcode(data, name: name, video: true))
        case .sound: result = Converted(type: "audio/mp4", data: try await transcode(data, name: name, video: false))
        default: result = try picture(data, name: name)
        }
        made.withLock { $0[key] = result }
        return result
    }

    /// A picture in a format browsers do not all show, as PNG when it has transparency and
    /// JPEG when it has none. Only its first frame.
    static func picture(_ data: Data, name: String) throws -> Converted {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldAllowFloat: false] as CFDictionary)
        else { throw ConversionError.unreadable(name) }
        let opaque = [.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
        let type = opaque ? UTType.jpeg : UTType.png
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil) else {
            throw ConversionError.failed(name, "no encoder")
        }
        let properties: [CFString: Any] = opaque ? [kCGImageDestinationLossyCompressionQuality: 0.9] : [:]
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw ConversionError.failed(name, "encoding failed") }
        return Converted(type: opaque ? "image/jpeg" : "image/png", data: output as Data)
    }

    /// The longest side a video keeps: a prototype's clip is shown on a phone-sized screen.
    static let longestVideoSide = 1920.0
    /// Seconds between key frames: what a seek has to decode from at most.
    static let keyFrameInterval = 0.5

    /// A movie made again as H.264 and AAC in an MP4 (`video`), or a sound as AAC in an M4A,
    /// through AVAssetReader and AVAssetWriter, which, unlike an export session, let the key
    /// frames be chosen.
    @concurrent
    static func transcode(_ data: Data, name: String, video wantsVideo: Bool) async throws -> Data {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tango-share-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let ext = (name as NSString).pathExtension.isEmpty ? (sniff(data) ?? (wantsVideo ? "mov" : "caf")) : (name as NSString).pathExtension
        let input = folder.appendingPathComponent("source.\(ext)")
        let output = folder.appendingPathComponent(wantsVideo ? "web.mp4" : "web.m4a")
        try data.write(to: input)

        let asset = AVURLAsset(url: input)
        let videoTracks = wantsVideo ? try await asset.loadTracks(withMediaType: .video) : []
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard !videoTracks.isEmpty || !audioTracks.isEmpty else { throw ConversionError.unreadable(name) }

        let reader = try AVAssetReader(asset: asset)
        let writer = try AVAssetWriter(outputURL: output, fileType: wantsVideo ? .mp4 : .m4a)
        writer.shouldOptimizeForNetworkUse = true

        var videoOutput: AVAssetReaderTrackOutput?
        var videoInput: AVAssetWriterInput?
        if let track = videoTracks.first {
            let (natural, transform, rate) = try await track.load(.naturalSize, .preferredTransform, .nominalFrameRate)
            let longest = max(abs(natural.width), abs(natural.height))
            let shrink = longest > longestVideoSide ? longestVideoSide / longest : 1
            // Even sides: H.264's chroma is subsampled two by two.
            let width = max(2, Int((abs(natural.width) * shrink / 2).rounded()) * 2)
            let height = max(2, Int((abs(natural.height) * shrink / 2).rounded()) * 2)
            let fps = rate.isFinite && rate > 0 ? Double(rate) : 30
            videoOutput = AVAssetReaderTrackOutput(track: track, outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            ])
            // About 0.1 bits a pixel a frame: clear for a phone's screen, small enough to embed.
            let bitRate = min(max(Double(width * height) * fps * 0.1, 1_000_000), 10_000_000)
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: width,
                AVVideoHeightKey: height,
                AVVideoScalingModeKey: AVVideoScalingModeResizeAspect,
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: Int(bitRate),
                    AVVideoMaxKeyFrameIntervalKey: max(1, Int((fps * keyFrameInterval).rounded())),
                    AVVideoMaxKeyFrameIntervalDurationKey: keyFrameInterval,
                    AVVideoAllowFrameReorderingKey: false,
                    AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                ] as [String: Any],
            ])
            input.transform = transform
            videoInput = input
        }
        var audioOutput: AVAssetReaderTrackOutput?
        var audioInput: AVAssetWriterInput?
        if let track = audioTracks.first {
            audioOutput = AVAssetReaderTrackOutput(track: track, outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false,
                AVSampleRateKey: 44_100,
                AVNumberOfChannelsKey: 2,
            ])
            audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 44_100,
                AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: 128_000,
            ])
        }
        for (output, input) in [(videoOutput, videoInput), (audioOutput, audioInput)] {
            guard let output, let input else { continue }
            guard reader.canAdd(output), writer.canAdd(input) else {
                throw ConversionError.failed(name, "its tracks cannot be read or written")
            }
        }
        var videoProvider: Provider?
        var videoReceiver: AVAssetWriterInput.SampleBufferReceiver?
        if let videoOutput, let videoInput {
            videoProvider = reader.outputProvider(for: videoOutput)
            videoReceiver = writer.inputReceiver(for: videoInput)
        }
        var audioProvider: Provider?
        var audioReceiver: AVAssetWriterInput.SampleBufferReceiver?
        if let audioOutput, let audioInput {
            audioProvider = reader.outputProvider(for: audioOutput)
            audioReceiver = writer.inputReceiver(for: audioInput)
        }
        do {
            try reader.start()
            try writer.start()
        } catch {
            throw ConversionError.failed(name, error.localizedDescription)
        }
        writer.startSession(atSourceTime: .zero)
        // Each track is read and written by a task of its own, so the writer can interleave
        // them: fed one whole track first, it would wait for the other.
        do {
            async let videoDone: Void = pump(videoProvider, into: videoReceiver)
            async let audioDone: Void = pump(audioProvider, into: audioReceiver)
            _ = try await (videoDone, audioDone)
        } catch {
            writer.cancelWriting()
            throw ConversionError.failed(name, error.localizedDescription)
        }
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw ConversionError.failed(name, writer.error?.localizedDescription ?? "writing did not finish")
        }
        return try Data(contentsOf: output)
    }

    typealias Provider = AVAssetReaderOutput.Provider<CMReadySampleBuffer<CMSampleBuffer.DynamicContent>>

    /// Every sample of one track, from the reader to the writer.
    private static func pump(
        _ provider: sending Provider?,
        into receiver: sending AVAssetWriterInput.SampleBufferReceiver?
    ) async throws {
        guard let provider, let receiver else { return }
        while let sample = try await provider.next() {
            try await receiver.append(sample)
        }
        receiver.finish()
    }
}
