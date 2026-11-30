import AVFoundation
import CoreVideo
import Foundation
import PaperEngine
import PaperModel
import QuartzCore
import Synchronization

/// A time in seconds as a `CMTime`, kept to a range a 64-bit count of 1/600 s can hold:
/// a cabled time of 1e20 must not stop the app.
func videoTime(_ seconds: Double) -> CMTime {
    let kept = seconds.isFinite ? min(max(seconds, 0), 1e9) : 0
    return CMTime(value: CMTimeValue((kept * 600).rounded()), timescale: 600)
}

/// Runs AVFoundation's asynchronous loading and waits for it, at most `timeout` seconds.
/// The loading happens on AVFoundation's own queues, so waiting on the main thread is safe.
/// Cancels the background task if it exceeds `timeout`.
private func waitFor<T: Sendable>(timeout: Double = 3, _ work: @escaping @Sendable () async throws -> T) -> T? {
    let outcome = Mutex<T?>(nil)
    let done = DispatchSemaphore(value: 0)
    let task = Task.detached {
        let value = try? await work()
        outcome.withLock { $0 = value }
        done.signal()
    }
    guard done.wait(timeout: .now() + timeout) == .success else {
        task.cancel()
        return nil
    }
    return outcome.withLock { $0 }
}

/// Serializes access to a single `AVAssetImageGenerator` across async suspension points so
/// a timed-out frame request cannot race with the next request on the same generator.
private actor StillGenerator {
    private nonisolated final class Box: @unchecked Sendable {
        let generator: AVAssetImageGenerator
        init(_ generator: AVAssetImageGenerator) { self.generator = generator }
    }

    private let box: Box
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(asset: AVURLAsset) {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        generator.maximumSize = CGSize(width: 2048, height: 2048)
        box = Box(generator)
    }

    private func acquire() async throws {
        if !busy {
            busy = true
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
        if Task.isCancelled {
            release()
            throw CancellationError()
        }
    }

    private func release() {
        if !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.resume()
        } else {
            busy = false
        }
    }

    func image(at time: CMTime) async throws -> CGImage {
        try Task.checkCancellation()
        try await acquire()
        defer { release() }
        let box = self.box
        return try await withTaskCancellationHandler {
            try await box.generator.image(at: time).image
        } onCancel: {
            box.generator.cancelAllCGImageGeneration()
        }
    }
}

/// Pictures of local video files at exact times, made at once. This is how a video is drawn
/// wherever nothing plays it: pictures for the assistant, `papertool`, recordings made
/// without a window, the gallery and the Canvas. So a video shows the same frame for the
/// same playhead every time.
public final class VideoStills {
    public static let shared = VideoStills()

    private final class Entry {
        let generator: StillGenerator
        let duration: Double?

        init(generator: StillGenerator, duration: Double?) {
            self.generator = generator
            self.duration = duration
        }
    }

    private var entries: [URL: Entry] = [:]
    private var pictures: [String: CGImage] = [:]
    private var order: [String] = []
    private var bytes = 0
    /// How much memory the frames kept may take.
    static let mostBytes = 128 << 20
    private var missing: Set<String> = []

    private func entry(for url: URL) -> Entry? {
        guard url.isFileURL else { return nil }
        if let known = entries[url] { return known }
        let asset = AVURLAsset(url: url)
        let seconds = waitFor { try await asset.load(.duration).seconds }
        let generator = StillGenerator(asset: asset)
        let entry = Entry(generator: generator, duration: seconds.flatMap { $0.isFinite && $0 > 0 ? $0 : nil })
        if entries.count > 40 { entries.removeAll() }
        entries[url] = entry
        return entry
    }

    /// How long the video in a file is, or nil when it cannot be read.
    public func duration(of url: URL) -> Double? { entry(for: url)?.duration }

    /// A previously decoded frame for `url` at `time` if already in memory, without blocking.
    func cachedPicture(of url: URL, at time: Double) -> CGImage? {
        guard url.isFileURL, time.isFinite, let entry = entries[url] else { return nil }
        let last = max((entry.duration ?? .infinity) - 1.0 / 600, 0)
        let at = videoTime(min(time, last))
        return pictures["\(url.path)|\(at.value)"]
    }

    /// The frame showing at `time` seconds. A time past the end shows the last frame.
    public func picture(of url: URL, at time: Double) -> CGImage? {
        guard let entry = entry(for: url), time.isFinite else { return nil }
        // The last frame starts before the end, so the end itself has no picture.
        let last = max((entry.duration ?? .infinity) - 1.0 / 600, 0)
        let at = videoTime(min(time, last))
        let key = "\(url.path)|\(at.value)"
        if let known = pictures[key] { return known }
        // A frame that could not be made is not tried again on every render.
        if missing.contains(key) { return nil }
        let generator = entry.generator
        guard let image = waitFor(timeout: 2, { try await generator.image(at: at) }) else {
            if missing.count > 200 { missing.removeAll() }
            missing.insert(key)
            return nil
        }
        pictures[key] = image
        order.append(key)
        bytes += image.bytesPerRow * image.height
        // Held by memory, not count: ninety frames of a 4K movie are gigabytes.
        while order.count > 90 || (bytes > Self.mostBytes && order.count > 1) {
            if let gone = pictures.removeValue(forKey: order.removeFirst()) { bytes -= gone.bytesPerRow * gone.height }
        }
        return image
    }
}

/// Plays a video for the Viewer, with its sound, following the playhead the runtime keeps:
/// it plays at the prototype's rate while the playhead moves, and seeks when they drift
/// apart or the playhead jumps. Its frames are put on `picture` as IOSurfaces, which a
/// recording made from the Viewer can capture.
final class VideoPlayer {
    /// The fastest it plays, either way: the runtime's, so its playhead keeps with the picture.
    static let maxRate = Runtime.maxVideoRate
    let url: URL
    /// The layer the frames are shown on, and a glyph shown until there is one.
    weak var picture: CALayer?
    weak var glyph: CALayer?
    /// Called once the video's length is known.
    var onDuration: ((Double) -> Void)?
    /// Called if the video cannot be played.
    var onFailure: (() -> Void)?

    private let item: AVPlayerItem
    private let player: AVPlayer
    private let output: AVPlayerItemVideoOutput
    private var observation: NSKeyValueObservation?
    private var stopped = false
    private var target = 0.0
    private var playing = false
    private(set) var rate = 1.0
    private var seeking = false
    private var wanted: Double?
    private var lastSeek: Double?
    /// Asks for a frame for a moment after a seek, when nothing else draws.
    private var poll: Timer?
    /// The last frames shown, kept so their surfaces are not reused while on screen.
    private var held: [CVPixelBuffer] = []

    init(url: URL) {
        self.url = url
        item = AVPlayerItem(url: url)
        output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Int](),
        ])
        item.add(output)
        player = AVPlayer(playerItem: item)
        // The runtime decides what happens at the end.
        player.actionAtItemEnd = .none
        player.automaticallyWaitsToMinimizeStalling = false
        let changed: @Sendable (AVPlayerItem, NSKeyValueObservedChange<AVPlayerItem.Status>) -> Void = { [weak self] _, _ in
            Task { @MainActor in self?.statusChanged() }
        }
        observation = item.observe(\.status, options: [.initial], changeHandler: changed)
    }

    isolated deinit {
        stop()
    }

    var isReady: Bool { item.status == .readyToPlay }
    var isStopped: Bool { stopped }
    var activePollTimer: Timer? { poll }

    private func statusChanged() {
        guard !stopped else { return }
        if item.status == .failed { onFailure?() }
        guard item.status == .readyToPlay else { return }
        let seconds = item.duration.seconds
        if seconds.isFinite, seconds > 0 { onDuration?(seconds) }
        apply()
        showSoon()
    }

    /// Follows the runtime's playhead for this frame.
    func follow(time: Double, playing: Bool, rate: Double, muted: Bool, volume: Double) {
        guard !stopped else { return }
        target = time.isFinite ? max(time, 0) : 0
        self.playing = playing
        // AVPlayer's rate is a Float, and past a few times faster it only skips frames.
        // The runtime's rule, so the picture and the playhead never go different ways.
        self.rate = Runtime.videoRate(rate)
        player.isMuted = muted
        player.volume = Float(min(max(volume.isFinite ? volume : 1, 0), 1))
        guard isReady else { return }
        apply()
        pullFrame()
    }

    private func apply() {
        let now = player.currentTime().seconds
        let canPlay = rate > 0 || (rate < 0 && item.canPlayReverse)
        if playing, canPlay {
            // Close enough is left alone: a seek while playing is a visible hitch.
            if !now.isFinite || abs(now - target) > 0.25 { seek(to: target) }
            if player.rate != Float(rate) { player.rate = Float(rate) }
        } else {
            if player.rate != 0 { player.pause() }
            if !now.isFinite || abs(now - target) > 0.5 / 60 { seek(to: target) }
        }
    }

    private func seek(to time: Double) {
        guard !stopped else { return }
        if seeking {
            wanted = time
            return
        }
        if let lastSeek, abs(lastSeek - time) < 0.5 / 600, !playing { return }
        seeking = true
        lastSeek = time
        let at = videoTime(time)
        player.seek(to: at, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.stopped else { return }
                self.seeking = false
                if let next = self.wanted {
                    self.wanted = nil
                    self.seek(to: next)
                } else {
                    self.showSoon()
                }
            }
        }
    }

    /// Looks for a frame each sixtieth of a second for half a second: after a seek or once
    /// loaded the picture changes while the prototype itself may be asking for no frames.
    func showSoon() {
        guard !stopped else { return }
        poll?.invalidate()
        tries = 0
        poll = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
            let keepGoing = MainActor.assumeIsolated { () -> Bool in
                guard let self, !self.stopped else { return false }
                self.tryShowing()
                return self.poll != nil
            }
            if !keepGoing { timer.invalidate() }
        }
    }

    private var tries = 0

    private func tryShowing() {
        guard !stopped else {
            poll?.invalidate()
            poll = nil
            return
        }
        tries += 1
        if pullFrame() || tries >= 30 {
            poll?.invalidate()
            poll = nil
        }
    }

    /// Shows the newest frame there is. Returns whether there was one.
    @discardableResult
    private func pullFrame() -> Bool {
        let time = output.itemTime(forHostTime: CACurrentMediaTime())
        guard output.hasNewPixelBuffer(forItemTime: time),
              let buffer = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil),
              let surface = CVPixelBufferGetIOSurface(buffer)?.takeUnretainedValue()
        else { return false }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        picture?.contents = surface
        glyph?.isHidden = true
        CATransaction.commit()
        held.insert(buffer, at: 0)
        if held.count > 3 { held.removeLast() }
        return true
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        poll?.invalidate()
        poll = nil
        observation?.invalidate()
        observation = nil
        wanted = nil
        seeking = false
        held.removeAll()
        onDuration = nil
        onFailure = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
    }
}
