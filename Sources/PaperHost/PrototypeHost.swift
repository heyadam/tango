import CoreGraphics
import CryptoKit
import Foundation
import PaperEngine
import PaperModel
import PaperRender
import QuartzCore

/// A running prototype and everything around it that is not a view: the runtime, the
/// renderer, the pictures it shows and the requests it sends. A view (the player's on a
/// phone, the Mac's Viewer) adds `layer` to its own, tells it its bounds, forwards touches
/// and calls `step` from its display link; `ViewerSnapshot` draws one with no view at all.
/// A host that can do more than a phone (the Mac, with the person's keys, extensions and
/// hardware) says so through `handlesAI`, `forwardsRequest`, `assetSource` and
/// `usesWebAsset`, set before `start()`.
public final class PrototypeHost {
    public let runtime: Runtime
    public let renderer = LayerRenderer()
    public let pictures = PictureStore()
    public let photoPicker = LibraryPhotoPicker()
    /// Apple's models on this device: the only AI patches that run here.
    public let apple = AppleIntelligence()
    /// WebSocket patches' sockets.
    public let sockets = PrototypeSockets()
    /// Add this to the view's layer. It holds the renderer's root.
    public let layer = CALayer()
    /// The document's files: what `update(assets:)` set, or what `assetSource` reads.
    public var assets: [String: Data] { assetSource?() ?? ownAssets }
    private var ownAssets: [String: Data]
    /// Where the assets live when they are someone else's to change (the Mac's document
    /// store): read each time, in place of what `update(assets:)` set.
    public var assetSource: (() -> [String: Data])?
    public private(set) var registry: PatchRegistry

    /// Called when something happened that needs a frame (an answer arrived, a video's
    /// length became known): a display link that rests should run again.
    public var onWake: (() -> Void)?
    /// Told the phone's tilt as the player reports it to the Device Motion patch, and nil
    /// once it stops: the player's link sends it to the Mac this prototype came from.
    public var onMotion: (((pitch: Double, roll: Double, yaw: Double)?) -> Void)?
    /// Told every input event sent to the prototype: the player's link mirrors them to the
    /// Mac this prototype came from.
    public var onInput: ((InputEvent) -> Void)?
    /// Asked by the Mac this prototype came from: the player counts the phone's tilt from
    /// how it is held now.
    public var onRecenterMotion: (() -> Void)?
    /// What the prototype asked the device to do this frame (a haptic, a sound).
    public var onEffect: ((DeviceEffect) -> Void)?
    /// Takes AI patches' requests in place of the host, for one that runs more than Apple's
    /// on-device models (the Mac, with the person's keys). nil runs only those.
    public var handlesAI: ((AIRequest) -> Void)?
    /// Sends what the host cannot by itself: a request from an extension's script (its
    /// `origin`) or to a service that needs a key (its `service`). Returns the request to
    /// send in its place (signed with the key), or nil when it answers, now or later, with
    /// `answer(_:with:keepsPicture:)`. nil refuses them, as a phone does.
    public var forwardsRequest: ((NetworkRequest) -> NetworkRequest?)?
    /// Whether a font or icon that was fetched is one this prototype draws, so it needs a
    /// frame. nil draws one for every arrival.
    public var usesWebAsset: ((String) -> Bool)?

    public private(set) var restartToken: Int
    private var started = false
    private var arrivalObserver: NSObjectProtocol?
    private var environmentObserver: NSObjectProtocol?
    /// Network Request patches' requests still in flight, by request id: a restart or the
    /// host going away cancels them, and closes the sockets, so nothing answers a prototype
    /// that started over.
    private var inFlight: [UUID: URLSessionDataTask] = [:]
    /// A shared prototype's requests whose names are being looked up before they are sent.
    private var lookups: [UUID: Task<Void, Never>] = [:]

    isolated deinit {
        if let arrivalObserver { NotificationCenter.default.removeObserver(arrivalObserver) }
        if let environmentObserver { NotificationCenter.default.removeObserver(environmentObserver) }
        cancelRequests()
    }

    private func cancelRequests() {
        photoPicker.cancel()
        for task in inFlight.values { task.cancel() }
        inFlight.removeAll()
        for lookup in lookups.values { lookup.cancel() }
        lookups.removeAll()
        sockets.closeAll()
    }
    /// What the screen was last fitted into, and its size then.
    private var fitted: (bounds: CGRect, fills: Bool, backingScale: CGFloat, keepsDensity: Bool, screen: CGSize)?
    /// The scale and corner the screen is shown at, in the layer's coordinates (y-down).
    public private(set) var scale: CGFloat = 1
    public private(set) var origin = CGPoint.zero

    /// A hash of the kinds of patch and view this build knows. A Mac and a phone whose
    /// hashes differ were built from different versions, and the phone may show a
    /// prototype wrongly.
    public static let kinds: String = {
        let names = PatchRegistry.standard.library.map(\.kind).sorted() + LayerKind.allCases.map(\.rawValue)
            + ViewType.allCases.map { "view \($0.rawValue)" } + ["document \(Document.currentVersion)"]
            + SceneObject.Shape.allCases.map { "scene shape \($0.rawValue)" }
            + SceneObject.inputs.map { "scene object \($0.id)" } + SceneUse.inputs.map { "scene \($0.id)" }
        return SHA256.hash(data: Data(names.joined(separator: "\n").utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }()

    /// What AI patches are told when they ask a cloud model, which needs a key this
    /// device does not have.
    public static let noAI = "Only Apple's on-device models run on this device: choose \(AIRequest.onDevice)."
    /// What Transcribe is told: nothing records here yet.
    public static let noRecording = "Transcribe does not record on this device yet."

    /// The patches a package runs with where no extension is installed: its extensions'
    /// patches keep their ports and cables and run nothing.
    public static func registry(for package: DocumentPackage) -> PatchRegistry {
        PatchRegistry.standard.adding(ExtensionSet([], unavailable: package.carried))
    }

    /// Whether the prototype's requests and sockets may reach this device or another
    /// on its network. Off for a shared one (a `.tangoz`), whose
    /// requests a person did not write and which, being native, no same-origin rule stops
    /// from reaching a router or a NAS: it reaches only https and wss on port 443
    /// (`PrototypeNetwork.restrictedRefusal(for:)`), and plays no video from the web at all.
    public let reachesLocalNetwork: Bool

    /// `sendsRequests` off makes a host whose Network Request patches send nothing and
    /// stay loading, and whose WebSocket patches stay connecting, for pictures and tests.
    /// `reachesLocalNetwork` off refuses what would reach this device's network. `startScreen` starts it on a screen in the
    /// middle of a flow, as Preview from Here does. `startsAtOnce` off waits for `start()`
    /// before the first frame, which may already ask for something, so what the owner sets
    /// first (`handlesAI`, `forwardsRequest`) hears it.
    public init(
        package: DocumentPackage, registry: PatchRegistry? = nil, sendsRequests: Bool = true,
        reachesLocalNetwork: Bool = true, startScreen: LayerID? = nil, restartToken: Int = 0, startsAtOnce: Bool = true,
        loadsModelsInBackground: Bool = false
    ) {
        self.restartToken = restartToken
        self.reachesLocalNetwork = reachesLocalNetwork
        let registry = registry ?? Self.registry(for: package)
        self.registry = registry
        ownAssets = package.assets
        runtime = Runtime(document: package.document, registry: registry)
        renderer.loadsModelsInBackground = loadsModelsInBackground
        if let startScreen {
            runtime.startPage = startScreen
            runtime.restart()
        }
        layer.masksToBounds = true
        layer.addSublayer(renderer.rootLayer)
        // A press of a Tools button reaches the runtime, not the host: it wakes the host too.
        runtime.onWake = { [weak self] in self?.onWake?() }
        pictures.libraryPhoto = { [photoPicker] name in photoPicker.image(named: name) }
        runtime.sceneHeightField = { [weak self, pictures] name in
            pictures.heightField(name, assets: self?.assets ?? [:])
        }
        renderer.imageProvider = { [weak self, pictures] name in
            pictures.picture(named: name, assets: self?.assets ?? [:], registry: self?.registry)
        }
        renderer.videoURL = { [weak self] source in
            let url = VideoFiles.url(for: source, assets: self?.assets ?? [:])
            // A shared prototype plays only the videos it carries. One from the web is loaded
            // by AVFoundation, whose redirects and playlist segments (an HLS playlist names any
            // address it likes) no check here sees, so it could reach this device's network.
            if !reachesLocalNetwork, let url, !url.isFileURL { return nil }
            return url
        }
        SceneAssetClient(assets: { [weak self] in self?.assets ?? [:] }, fetches: sendsRequests).attach(to: renderer)
        // Fonts and Material glyphs come with the document; one a cable names that it does
        // not carry is fetched, as on the Mac.
        FontBook.register(assets: assets)
        WebAssetClient(assets: { [weak self] in self?.assets ?? [:] }, fetches: sendsRequests).attach(to: renderer)
        if sendsRequests {
            arrivalObserver = NotificationCenter.default.addObserver(forName: WebAssets.didArrive, object: nil, queue: .main) { [weak self] note in
                let name = note.object as? String ?? ""
                MainActor.assumeIsolated {
                    guard let self, self.usesWebAsset?(name) ?? true else { return }
                    self.runtime.setNeedsFrame()
                    self.onWake?()
                }
            }
        }
        // An HDRI read in the background is drawn once it is ready.
        environmentObserver = NotificationCenter.default.addObserver(forName: LayerRenderer.sceneEnvironmentDidLoad, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.runtime.setNeedsFrame()
                self.onWake?()
            }
        }
        renderer.onVideoDuration = { [weak self] source, seconds in
            guard let self, self.runtime.videoDuration(of: source) != seconds else { return }
            self.runtime.setVideoDuration(seconds, for: source)
            self.onWake?()
        }
        renderer.onVideoFailure = { [weak self] source in
            guard let self, self.runtime.videoDuration(of: source) == nil else { return }
            self.runtime.setVideoUnplayable(source)
            self.onWake?()
        }
        apple.picture = { [weak self, pictures] name in
            pictures.picture(named: name, assets: self?.assets ?? [:], registry: self?.registry)
        }
        apple.deliver = { [weak self] id, update in
            self?.runtime.update(ai: id, update)
            self?.onWake?()
        }
        runtime.aiHandler = { [weak self] request in
            guard sendsRequests, let self else { return }
            if let handlesAI = self.handlesAI { return handlesAI(request) }
            if request.phase == .cancel { return self.apple.cancel(request.id) }
            if request.task == .transcription {
                guard request.phase == .startRecording else { return }
                self.runtime.update(ai: request.id, .failed(Self.noRecording))
            } else if request.provider == .apple {
                return self.apple.handle(request)
            } else if request.phase == .send {
                self.runtime.update(ai: request.id, .failed(Self.noAI))
            }
            self.onWake?()
        }
        runtime.requestHandler = { [weak self] request in
            guard let self else { return }
            // A Poly Haven listing the document carries answers at once, whether or not this
            // host sends requests: the patch then chooses as it did when it was saved.
            let listing = request.origin == nil && request.service == PolyHaven.service
                ? PolyHaven.listingKind(of: request.url) : nil
            if let listing, let kept = self.assets[PolyHaven.listingAsset(listing)] {
                return self.answer(request.id, with: NetworkResponse(status: 200, body: kept, headers: ["content-type": "application/json"]))
            }
            guard sendsRequests else {
                // A Poly Haven thumbnail is answered as not loaded, so the patch's Loading
                // settles in a picture instead of staying on.
                if request.origin == nil, request.service == PolyHaven.service {
                    self.answer(request.id, with: NetworkResponse(status: 0, error: "Nothing is fetched here."))
                }
                return
            }
            var request = request
            var userAgent: String?
            var allows: @Sendable (URL?) -> Bool = { _ in true }
            if request.origin == nil, request.service == PolyHaven.service {
                // Poly Haven needs no key, so it is asked here, on the Mac and the phone
                // alike, and only Poly Haven is: the service names the app to it.
                guard let plain = Self.polyHaven(request) else {
                    return self.answer(request.id, with: NetworkResponse(status: 0, error: "Only Poly Haven is asked for Poly Haven's assets."))
                }
                request = plain
                userAgent = PrototypeNetwork.appUserAgent
                allows = { PolyHaven.isAllowed($0) }
            }
            if request.origin != nil || request.service != nil {
                if let forwardsRequest = self.forwardsRequest {
                    guard let instead = forwardsRequest(request) else { return }
                    request = instead
                } else if request.origin != nil {
                    // A script's request needs its extension, and none runs here.
                    return self.answer(request.id, with: NetworkResponse(status: 0, error: "The extension that asked is not installed."))
                } else {
                    // The Unsplash key stays on the Mac.
                    return self.answer(request.id, with: NetworkResponse(status: 0, error: "Unsplash photos are found only on the Mac, with its access key."))
                }
            }
            let id = request.id
            let asked = request
            let send = { [weak self] in
                guard let self else { return }
                let task = PrototypeNetwork.send(
                    asked, userAgent: userAgent, redirectsTo: allows, reachesLocalNetwork: reachesLocalNetwork
                ) { [weak self] answer in
                    // A listing that came back is kept on this device for the editor to copy in.
                    if let listing, answer.status == 200, answer.error == nil { PolyHavenFiles.shared.keepListing(answer.body, of: listing) }
                    // A rejected address is answered at once, before there is a task to keep.
                    // One cancelled by a restart is answered too, and the runtime ignores it.
                    self?.answer(id, with: answer)
                }
                if let task { self.inFlight[id] = task }
            }
            // A shared prototype's request to a name that passes the rules has the name
            // looked up first, as its sockets do (`PrototypeNetwork.lookupRefusal`): the
            // connection's own check withholds only the answer, after the request was read.
            if !reachesLocalNetwork, let url = URL(string: asked.url), PrototypeNetwork.restrictedRefusal(for: url) == nil,
               let host = url.host(percentEncoded: false) {
                let resolver = self.sockets.resolver
                self.lookups[id] = Task { [weak self] in
                    let found = await resolver(host)
                    guard let self, !Task.isCancelled, self.lookups.removeValue(forKey: id) != nil else { return }
                    if let refusal = PrototypeNetwork.lookupRefusal(found) {
                        self.answer(id, with: NetworkResponse(status: 0, error: refusal))
                    } else {
                        send()
                    }
                }
            } else {
                send()
            }
        }
        sockets.report = { [weak self] id, event in
            self?.runtime.update(webSocket: id, event)
            self?.onWake?()
        }
        // A host that sends nothing opens nothing either: its WebSocket patches stay connecting.
        runtime.webSocketHandler = { [weak self] request in
            guard sendsRequests, let self else { return }
            // A shared prototype's socket goes by a request's rules: wss on port 443, not to a
            // local address or name, and not to a name that resolves to a local address
            // (`PrototypeSockets.handle(_:refusesLocal:)`). (Its redirects are never followed.)
            if !reachesLocalNetwork, case let .connect(address, _) = request.action,
               let handshake = PrototypeSockets.handshake(for: address, headers: [:]),
               let refusal = PrototypeNetwork.restrictedRefusal(for: handshake.url) {
                // Told after the runtime's own call has returned, as the sockets' reports are.
                Task { [weak self] in
                    self?.runtime.update(webSocket: request.id, .failed(refusal))
                    self?.onWake?()
                }
                return
            }
            self.sockets.handle(request, refusesLocal: !reachesLocalNetwork)
        }
        if startsAtOnce { start() }
    }

    /// A request a Poly Haven patch made, as it is sent: to Poly Haven only, read only, and
    /// with the service it named spent. nil for anything else.
    nonisolated static func polyHaven(_ request: NetworkRequest) -> NetworkRequest? {
        guard request.origin == nil, request.service == PolyHaven.service, request.method == "GET",
              PolyHaven.isAllowed(URL(string: request.url))
        else { return nil }
        var plain = request
        plain.service = nil
        return plain
    }

    /// Runs the first frame and draws it, once. A host made with `startsAtOnce` on has.
    public func start() {
        guard !started else { return }
        started = true
        runtime.tick(dt: 0)
        renderer.render(runtime.resolved)
        runtime.sceneModels = renderer.sceneModels
    }

    /// Hands a network request its answer. An answer that is a picture is kept for the
    /// patch's Image output to name, unless `keepsPicture` is off (a script's, which has
    /// no Image output).
    public func answer(_ id: UUID, with response: NetworkResponse, keepsPicture: Bool = true) {
        inFlight[id] = nil
        runtime.complete(id, with: pictures.settle(response, for: id, keepsPicture: keepsPicture))
        onWake?()
    }

    /// How many Network Request patches' requests are on their way.
    public var requestsInFlight: Int { inFlight.count + lookups.count }

    /// Whether the host hears about fonts and icons that were fetched, which it does from
    /// when it is made (if it sends requests) until `stop()`.
    public var listensForWebAssets: Bool { arrivalObserver != nil }

    /// Whether `stop()` was called.
    public private(set) var isStopped = false

    /// Ends what the prototype has going that outlives a frame: requests in flight, sockets,
    /// on-device answers and speech, playing video, and listening for fetched fonts and
    /// icons. For a host whose view closed for good.
    public func stop() {
        isStopped = true
        if let arrivalObserver {
            NotificationCenter.default.removeObserver(arrivalObserver)
            self.arrivalObserver = nil
        }
        cancelRequests()
        apple.stopAll()
        playsVideo = false
    }

    // MARK: The document

    /// The document changed, as the Mac's Viewer is told: patches that are still there keep
    /// their state. A new `restartToken` starts the prototype over, on `startScreen`.
    public func update(
        document: Document, assets: [String: Data]? = nil, registry: PatchRegistry? = nil,
        restartToken: Int? = nil, startScreen: LayerID? = nil
    ) {
        if let assets {
            ownAssets = assets
            FontBook.register(assets: assets)
        }
        // The extensions it carries changed: their patches' ports did too.
        if let registry, registry.extensions != self.registry.extensions {
            self.registry = registry
            runtime.update(registry: registry)
        }
        runtime.update(document: document)
        if let restartToken, restartToken != self.restartToken {
            self.restartToken = restartToken
            runtime.startPage = startScreen
            cancelRequests()
            runtime.restart()
        }
        onWake?()
    }

    /// The patch definitions changed (an extension was installed, updated or switched off):
    /// patches whose own definition did not change keep their state.
    public func update(registry: PatchRegistry) {
        guard registry.extensions != self.registry.extensions else { return }
        self.registry = registry
        runtime.update(registry: registry)
        onWake?()
    }

    public func restart() {
        apple.stopAll()
        cancelRequests()
        runtime.restart()
        onWake?()
    }

    // MARK: Frames and touches

    public var needsAnotherFrame: Bool { runtime.needsAnotherFrame || renderer.needsRefinement }

    /// Runs one frame and draws it. Returns whether another is wanted. `waits` off is for
    /// a display link, whose frames are only shown: the main thread does not wait for the
    /// GPU to finish drawing scene and shader views (`LayerRenderer.waitsForGPU`).
    @discardableResult
    public func step(dt: Double, waits: Bool = true) -> Bool {
        // A live refinement redraws the same pose. Explicit replay steps still
        // advance by the requested number of ticks, even when the scene rests.
        let refining = !waits && !runtime.needsAnotherFrame && renderer.needsRefinement
        return step(frames: refining ? 0 : 1, of: dt, waits: waits)
    }

    private var profiler: SceneProfiler?
    public var sceneDebugMode: SceneDebugMode {
        get { renderer.sceneDebugMode }
        set {
            guard newValue != renderer.sceneDebugMode else { return }
            renderer.sceneDebugMode = newValue
            onWake?()
        }
    }

    /// Count actual callbacks, including ones whose scene draw was coalesced.
    public func displayCallback() { profiler?.displayCallback() }

    /// Count completions while attached, sample detailed counters and repaint
    /// the HUD at most four times per second. Do not drive idle frames.
    public func showSceneDiagnostics(_ update: ((SceneDiagnosticsReport) -> Void)?) {
        profiler = nil
        renderer.onGPUTiming = nil
        renderer.onFrameEncoded = nil
        renderer.gpuTimingInterval = update == nil ? 0.25 : 0
        renderer.stageTimingInterval = update == nil ? 0 : 0.25
        renderer.measureGPUStages = update != nil
        guard let update else { return }
        let monitor = SceneProfiler(update: update)
        profiler = monitor
        renderer.onFrameEncoded = { [weak renderer, weak monitor] id, ms in
            guard let renderer else { return }
            monitor?.encoded(id: id, ms: ms, mode: renderer.sceneDebugMode, reasons: renderer.sceneDebugUnavailableReasons)
        }
        renderer.onGPUTiming = { [weak monitor] timing in monitor?.receive(timing) }
        renderer.requestDiagnosticFrame()
        onWake?()
    }

    public func showGPUTiming(_ update: ((String) -> Void)?) {
        guard let update else { showSceneDiagnostics(nil); return }
        showSceneDiagnostics { update($0.compactText) }
    }

    /// Advances `frames` frames of `dt` seconds each without rendering, for headless
    /// snapshot runs that only draw at `.look` beats.
    public func tick(frames: Int = 1, of dt: Double) {
        let start = profiler == nil ? 0 : CACurrentMediaTime()
        for _ in 0..<max(frames, 0) { runtime.tick(dt: dt) }
        profiler?.tickMS = (CACurrentMediaTime() - start) * 1000
        for effect in runtime.takeEffects() { onEffect?(effect) }
    }

    /// Draws the current resolved frame to the renderer, refitting the screen if its size changed.
    public func renderCurrent(waits: Bool = true) {
        renderer.waitsForGPU = waits
        let background = renderer.loadsModelsInBackground
        renderer.loadsModelsInBackground = !waits
        renderer.movingPreview = !waits && runtime.needsAnotherFrame
        defer {
            renderer.waitsForGPU = true
            renderer.loadsModelsInBackground = background
            renderer.movingPreview = false
        }
        // An edit gave the device another size: the screen is fitted again, or it would
        // stay at the old scale, cut off or small, in a view whose bounds did not change.
        if let fitted, fitted.screen != screenSize {
            layout(in: fitted.bounds, fills: fitted.fills, backingScale: fitted.backingScale, keepsDensity: fitted.keepsDensity)
        } else {
            renderer.render(runtime.resolved)
            runtime.sceneModels = renderer.sceneModels
        }
        for request in runtime.snapshotRequests {
            let target = renderer.layer(for: request.layer, instance: request.row)
            let image = target.flatMap { picture(of: $0, scale: renderer.contentsScale) }
            let name = image.map { still in
                let key = "snapshot:" + UUID().uuidString
                pictures.keep(still, named: key)
                return key
            }
            runtime.completeSnapshot(request, image: name)
        }
    }

    /// Runs `frames` frames of `dt` seconds each and draws the last. None only draws: the
    /// Viewer's replay holds the prototype still for a frame shown while a finger travels.
    @discardableResult
    public func step(frames: Int, of dt: Double, waits: Bool = true) -> Bool {
        tick(frames: frames, of: dt)
        renderCurrent(waits: waits)
        return needsAnotherFrame
    }

    public func send(_ event: InputEvent) {
        runtime.send(event)
        onInput?(event)
        onWake?()
    }

    /// Whether videos play, with sound. Off, each frame shows the picture at the playhead.
    public var playsVideo: Bool {
        get { renderer.playsVideo }
        set { renderer.playsVideo = newValue }
    }

    /// Whether the prototype is on screen. Off, it falls silent: videos stop playing and
    /// on-device speech stops, as if it had ended, and speech that arrives is not played,
    /// so a closed prototype that is kept (the live one) is never heard over another.
    public var isOnScreen = true {
        didSet {
            guard isOnScreen != oldValue else { return }
            playsVideo = isOnScreen
            if isOnScreen { apple.hidden = false } else { apple.quiet() }
            onWake?()
        }
    }

    // MARK: Layout

    /// The size of the prototype's screen in points.
    public var screenSize: CGSize {
        let size = runtime.resolved.size
        return CGSize(width: size.width, height: size.height)
    }

    /// Fits the screen into `bounds`, the bounds of the layer this host's `layer` is in.
    /// `backingScale` is the display's pixels per point. `keepsDensity` leaves the pixel
    /// density as it was, for a window being dragged to a new size: changing it redraws
    /// every text and symbol layer, which would happen on each step of the drag.
    public func layout(in bounds: CGRect, fills: Bool, backingScale: CGFloat, keepsDensity: Bool = false) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.frame = bounds
        renderer.rootLayer.frame = layer.bounds
        CATransaction.commit()
        fitted = (bounds, fills, backingScale, keepsDensity, screenSize)
        guard let fit = Viewport.fit(screen: screenSize, in: layer.bounds, fills: fills) else { return }
        scale = fit.scale
        origin = fit.origin
        if !keepsDensity {
            let backing = backingScale.isFinite && backingScale > 0 ? backingScale : 1
            renderer.contentsScale = backing * max(scale, 0.5)
        }
        renderer.setViewport(scale: scale, offset: origin)
        renderer.render(runtime.resolved)
        runtime.sceneModels = renderer.sceneModels
    }

    /// Where a point of `layer` (y-down, as a `UIView` has it) is on the prototype's screen.
    public func screenPoint(_ point: CGPoint) -> Point2 {
        Point2(x: (point.x - origin.x) / max(scale, 0.0001), y: (point.y - origin.y) / max(scale, 0.0001))
    }

    // MARK: Pictures

    /// The prototype as it is drawn now, `scale` pixels per point of `layer`, the right way
    /// up. Made with `CALayer.render(in:)`, so it needs no window. It is sRGB, as the
    /// document's colors, pictures and shader and scene surfaces are.
    public func picture(scale: CGFloat = 1) -> CGImage? {
        picture(of: layer, scale: scale)
    }

    private func picture(of layer: CALayer, scale: CGFloat) -> CGImage? {
        let width = (layer.bounds.width * scale).rounded(.down), height = (layer.bounds.height * scale).rounded(.down)
        guard width >= 1, height >= 1, width <= 8192, height <= 8192,
              let context = CGContext(
                  data: nil, width: Int(width), height: Int(height), bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return nil }
        // Subtrees omit the Mac renderer's flipped root. On iOS the whole tree is y-down.
        #if canImport(AppKit)
        let flip = layer !== self.layer
        #else
        let flip = true
        #endif
        if flip {
            context.translateBy(x: 0, y: height)
            context.scaleBy(x: 1, y: -1)
        }
        context.scaleBy(x: scale, y: scale)
        // A frame a display link drew may still be on the GPU.
        renderer.finishGPUWork()
        layer.render(in: context)
        return context.makeImage()
    }
}
