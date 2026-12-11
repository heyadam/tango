import AVFoundation
import CryptoKit
import Foundation
import ImageIO
import PaperModel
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
///   is only quick with a key frame every half second and no reordered frames. The output
///   is 8-bit BT.709: an HDR source (HLG, PQ) is tone mapped to standard range and a source
///   with transparency loses it, each with a note. The movie's creation and modification
///   times and the encoder's note about itself are taken out, so nothing in the file changes
///   with the day or the run but the frames, which are the encoder's (it does not promise the
///   same bits twice; `ConversionCache` is what gives the same page again in a session).
/// - **Sounds** in MP3, AAC/M4A, WAV, FLAC or Ogg are kept; CAF and AIFF become AAC in M4A.
/// - **Fonts** and anything else are kept, with their type.
///
/// Conversions are kept by the bytes they were made from (`ConversionCache`, up to
/// `cacheBudget` bytes, the least recently used let go first), so a share sheet that makes
/// its page again after an edit does not transcode again.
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

    /// An asset as it goes into a page, and what converting it lost, for the bundle's notes.
    struct Converted: Equatable, Sendable {
        var type: String
        var data: Data
        var notes: [String] = []
    }

    static let hdrNote = "HDR video is shown in standard range."
    static let alphaNote = "Video transparency is not kept: transparent parts of a video show black."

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

    /// The most bytes of converted media kept between shares.
    static let cacheBudget = 256_000_000
    static let made = ConversionCache(budget: cacheBudget)

    /// `data` as a browser takes it, as `ShareMedia` describes.
    @concurrent
    static func converted(name: String, data: Data, cache: ConversionCache = made) async throws -> Converted {
        let kind = kind(name: name, data: data)
        switch kind {
        case let .picture(type?), let .sound(type?), let .font(type), let .other(type):
            return Converted(type: type, data: data)
        case .picture(nil), .video, .sound(nil):
            break
        }
        let key = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() + "\(kind)"
        if let done = cache.value(for: key) { return done }
        let result: Converted
        switch kind {
        case .video:
            let made = try await transcode(data, name: name, video: true)
            result = Converted(type: "video/mp4", data: made.data, notes: made.notes)
        case .sound: result = Converted(type: "audio/mp4", data: try await transcode(data, name: name, video: false).data)
        default: result = try picture(data, name: name)
        }
        cache.insert(result, for: key)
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

    /// What `transcode` made, and what the source had that it could not keep.
    struct Transcoded: Sendable {
        var data: Data
        var notes: [String]
    }

    /// BT.709, which every browser shows as standard-range video.
    private static var standardColor: [String: Any] { [
        AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
        AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
        AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
    ] }

    /// A movie made again as H.264 and AAC in an MP4 (`video`), or a sound as AAC in an M4A,
    /// through AVAssetReader and AVAssetWriter, which, unlike an export session, let the key
    /// frames be chosen. Cancelling the task stops the reader and the writer.
    @concurrent
    static func transcode(_ data: Data, name: String, video wantsVideo: Bool) async throws -> Transcoded {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tango-share-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let ext = (name as NSString).pathExtension.isEmpty ? (sniff(data) ?? (wantsVideo ? "mov" : "caf")) : (name as NSString).pathExtension
        let input = folder.appendingPathComponent("source.\(ext)")
        let output = folder.appendingPathComponent(wantsVideo ? "web.mp4" : "web.m4a")
        try data.write(to: input)
        try Task.checkCancellation()

        let asset = AVURLAsset(url: input)
        let videoTracks = wantsVideo ? try await asset.loadTracks(withMediaType: .video) : []
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard !videoTracks.isEmpty || !audioTracks.isEmpty else { throw ConversionError.unreadable(name) }

        let reader = try AVAssetReader(asset: asset)
        let writer = try AVAssetWriter(outputURL: output, fileType: wantsVideo ? .mp4 : .m4a)
        writer.shouldOptimizeForNetworkUse = true

        var notes: [String] = []
        var videoOutput: AVAssetReaderTrackOutput?
        var videoInput: AVAssetWriterInput?
        if let track = videoTracks.first {
            let (natural, transform, rate, characteristics) = try await track.load(.naturalSize, .preferredTransform, .nominalFrameRate, .mediaCharacteristics)
            if characteristics.contains(.containsHDRVideo) { notes.append(hdrNote) }
            if characteristics.contains(.containsAlphaChannel) { notes.append(alphaNote) }
            let longest = max(abs(natural.width), abs(natural.height))
            let shrink = longest > longestVideoSide ? longestVideoSide / longest : 1
            // Even sides: H.264's chroma is subsampled two by two.
            let width = max(2, (Double(abs(natural.width) * shrink) / 2).whole * 2)
            let height = max(2, (Double(abs(natural.height) * shrink) / 2).whole * 2)
            let fps = rate.isFinite && rate > 0 ? Double(rate) : 30
            // Frames read as 8-bit BT.709: AVFoundation converts a source tagged otherwise,
            // tone mapping HLG and PQ to standard range.
            videoOutput = AVAssetReaderTrackOutput(track: track, outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                AVVideoColorPropertiesKey: standardColor,
            ])
            // About 0.1 bits a pixel a frame: clear for a phone's screen, small enough to embed.
            let bitRate = min(max(Double(width * height) * fps * 0.1, 1_000_000), 10_000_000)
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: width,
                AVVideoHeightKey: height,
                AVVideoScalingModeKey: AVVideoScalingModeResizeAspect,
                AVVideoColorPropertiesKey: standardColor,
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: bitRate.whole,
                    AVVideoMaxKeyFrameIntervalKey: max(1, (fps * keyFrameInterval).whole),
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
        nonisolated(unsafe) let stoppable = reader
        let stop: @Sendable () -> Void = { stoppable.cancelReading() }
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
            async let videoDone: Void = pump(videoProvider, into: videoReceiver, stop: stop)
            async let audioDone: Void = pump(audioProvider, into: audioReceiver, stop: stop)
            _ = try await (videoDone, audioDone)
            try Task.checkCancellation()
        } catch {
            stop()
            writer.cancelWriting()
            if error is CancellationError || Task.isCancelled { throw CancellationError() }
            throw ConversionError.failed(name, error.localizedDescription)
        }
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw ConversionError.failed(name, writer.error?.localizedDescription ?? "writing did not finish")
        }
        var made = try Data(contentsOf: output)
        zeroTimes(in: &made)
        if wantsVideo { blankEncoderInfo(in: &made) }
        return Transcoded(data: made, notes: notes)
    }

    typealias Provider = AVAssetReaderOutput.Provider<CMReadySampleBuffer<CMSampleBuffer.DynamicContent>>

    /// Every sample of one track, from the reader to the writer. Cancelling the task calls
    /// `stop` (the reader stops, so a wait for the next sample ends) and ends the loop.
    private static func pump(
        _ provider: sending Provider?,
        into receiver: sending AVAssetWriterInput.SampleBufferReceiver?,
        stop: @escaping @Sendable () -> Void
    ) async throws {
        guard let provider, let receiver else { return }
        try await withTaskCancellationHandler {
            while let sample = try await provider.next() {
                try Task.checkCancellation()
                try await receiver.append(sample)
            }
            try Task.checkCancellation()
            receiver.finish()
        } onCancel: {
            stop()
        }
    }

    // MARK: Nothing that changes with every run

    /// The UUID of the user data VideoToolbox's H.264 encoder writes into its frames' SEI.
    private static let encoderInfoUUID = Data([0x47, 0x56, 0x4A, 0xDC, 0x5C, 0x4C, 0x43, 0x3F, 0x94, 0xEF, 0xC5, 0x11, 0x3C, 0xD1, 0x43, 0xA8])

    /// VideoToolbox's encoder writes a note about itself into the first frame (an SEI message
    /// of unregistered user data, `encoderInfoUUID`), with a field that differs from one run
    /// to the next. Decoders skip such messages. Each is filled with 0xFF, its declared size
    /// made the bytes it now holds, so the NAL unit keeps its length and every offset in the
    /// file stays true. Only a message that reads exactly as expected is touched.
    static func blankEncoderInfo(in data: inout Data) {
        let base = data.startIndex
        var searchFrom = base
        while let found = data.range(of: encoderInfoUUID, in: searchFrom..<data.endIndex) {
            searchFrom = found.upperBound
            // [NAL length, 4 bytes] [06: SEI] [05: user data unregistered] [size] [UUID] …data… [80]
            let nal = found.lowerBound - 3
            guard nal - 4 >= base, data[nal] == 0x06, data[nal + 1] == 0x05 else { continue }
            let length = data[(nal - 4)..<nal].reduce(0) { $0 << 8 | Int($1) }
            let end = nal + length
            guard length > 20, end <= data.endIndex, data[end - 1] == 0x80 else { continue }
            let region = found.upperBound..<(end - 1)
            // The data as written has emulation-prevention bytes (00 00 03); without them it
            // must be exactly the declared size less the UUID, or this is not one message.
            var zeros = 0, escapes = 0
            for byte in data[region] {
                if zeros >= 2, byte == 0x03 { escapes += 1; zeros = 0; continue }
                zeros = byte == 0 ? zeros + 1 : 0
            }
            let declared = Int(data[nal + 2])
            guard declared < 0xFF, declared - 16 == region.count - escapes, 16 + region.count < 0xFF else { continue }
            data[nal + 2] = UInt8(16 + region.count)
            data.replaceSubrange(region, with: Data(repeating: 0xFF, count: region.count))
        }
    }

    /// Sets the creation and modification times AVAssetWriter writes (now) in an MP4's movie,
    /// track and media headers (`mvhd`, `tkhd`, `mdhd`) to zero, so converting the same clip
    /// twice gives the same file. Only those fields change; a box that does not read as one
    /// stops the walk where it is.
    static func zeroTimes(in data: inout Data) {
        let containers: Set<String> = ["moov", "trak", "mdia"]
        let headers: Set<String> = ["mvhd", "tkhd", "mdhd"]
        let base = data.startIndex
        func readUInt32(_ at: Int) -> Int {
            data[base + at..<base + at + 4].reduce(0) { $0 << 8 | Int($1) }
        }
        func walk(_ start: Int, _ end: Int) {
            var offset = start
            while offset + 8 <= end {
                var size = readUInt32(offset)
                let type = String(decoding: data[base + offset + 4..<base + offset + 8], as: UTF8.self)
                var header = 8
                if size == 1 {
                    guard offset + 16 <= end else { return }
                    let large = data[base + offset + 8..<base + offset + 16].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
                    guard large <= UInt64(end - offset) else { return }
                    size = Int(large)
                    header = 16
                } else if size == 0 {
                    size = end - offset
                }
                guard size >= header, offset + size <= end else { return }
                if containers.contains(type) {
                    walk(offset + header, offset + size)
                } else if headers.contains(type), size >= header + 4 {
                    // Version and flags, then the two times: 32 bits each in version 0, 64 in 1.
                    let version = data[base + offset + header]
                    let length = version == 1 ? 16 : 8
                    let from = offset + header + 4
                    if from + length <= offset + size {
                        data.replaceSubrange(base + from..<base + from + length, with: Data(count: length))
                    }
                }
                offset += size
            }
        }
        walk(0, data.count)
    }
}

/// Conversions by the bytes they came from, at most `budget` bytes of them: past it the least
/// recently used are let go, and one larger than the whole budget is not kept.
nonisolated final class ConversionCache: Sendable {
    private struct State {
        var entries: [String: ShareMedia.Converted] = [:]
        /// Least recently used first.
        var order: [String] = []
        var bytes = 0
        var hits = 0
    }

    let budget: Int
    private let state = Mutex(State())

    init(budget: Int) { self.budget = budget }

    func value(for key: String) -> ShareMedia.Converted? {
        state.withLock { state in
            guard let found = state.entries[key] else { return nil }
            state.order.removeAll { $0 == key }
            state.order.append(key)
            state.hits += 1
            return found
        }
    }

    func insert(_ value: ShareMedia.Converted, for key: String) {
        guard value.data.count <= budget else { return }
        state.withLock { state in
            if let old = state.entries.removeValue(forKey: key) {
                state.bytes -= old.data.count
                state.order.removeAll { $0 == key }
            }
            state.entries[key] = value
            state.order.append(key)
            state.bytes += value.data.count
            while state.bytes > budget, !state.order.isEmpty {
                let oldest = state.order.removeFirst()
                state.bytes -= state.entries.removeValue(forKey: oldest)?.data.count ?? 0
            }
        }
    }

    /// For tests: what is kept, and how many times a kept one was used again.
    var byteCount: Int { state.withLock { $0.bytes } }
    var count: Int { state.withLock { $0.entries.count } }
    var hits: Int { state.withLock { $0.hits } }
}
