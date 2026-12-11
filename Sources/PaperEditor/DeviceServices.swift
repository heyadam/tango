import AVFoundation
import AppKit
import CoreLocation
import PaperEngine
import PaperHost
import PaperModel
import PaperRender

/// Gives a running prototype this Mac's hardware: camera, microphone, location, haptics
/// and sound. Each service starts only when the prototype has a patch or layer that needs
/// it, which is also when the system asks the person for permission.
final class DeviceServices: NSObject {
    private weak var runtime: Runtime?
    /// Called after a value arrives, so the Viewer draws a frame.
    var onChange: (() -> Void)?
    private var active: Set<DeviceCapability> = []
    var activeCapabilities: Set<DeviceCapability> { active }
    var isClockRunning: Bool { clock != nil }

    init(runtime: Runtime) {
        self.runtime = runtime
        super.init()
    }

    isolated deinit {
        onChange = nil
        runtime = nil
        stop()
    }

    /// Starts what the prototype needs and stops what it no longer does.
    func sync(_ wanted: Set<DeviceCapability>) {
        guard wanted != active else { return }
        for capability in DeviceCapability.allCases {
            let needed = wanted.contains(capability)
            guard needed != active.contains(capability) else { continue }
            switch capability {
            case .camera: needed ? startCamera() : stopCamera()
            case .microphone: needed ? startMicrophone() : stopMicrophone()
            case .location: needed ? startLocation() : stopLocation()
            case .clock: needed ? startClock() : stopClock()
            case .appearance: needed ? startAppearance() : stopAppearance()
            case .motion: needed ? startMotion() : stopMotion()
            }
        }
        active = wanted
    }

    func stop() {
        assetSounds.stop()
        sync([])
    }

    func perform(_ effect: DeviceEffect, assets: [String: Data] = [:]) {
        switch effect {
        case let .haptic(style):
            let pattern: NSHapticFeedbackManager.FeedbackPattern =
                style == "Alignment" ? .alignment : style == "Level Change" ? .levelChange : .generic
            NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
        case let .sound(name, volume):
            if !assetSounds.play(name, volume: volume, assets: assets) { play(name, volume: volume) }
        case .capturePhoto:
            capturePhoto()
        }
    }

    private func set(_ key: String, _ value: Value) {
        runtime?.setDevice(key, value)
        onChange?()
    }

    // MARK: Sound

    private let assetSounds = AssetSounds()
    private var sounds: [String: NSSound] = [:]

    private func play(_ name: String, volume: Double) {
        let sound: NSSound?
        if let cached = sounds[name] {
            sound = cached
        } else if name == "Shutter" {
            let path = "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/Shutter.aif"
            sound = NSSound(contentsOfFile: path, byReference: true) ?? NSSound(named: "Tink")
        } else {
            sound = NSSound(named: name)
        }
        guard let sound else { return }
        sounds[name] = sound
        sound.stop()
        sound.volume = Float(volume)
        sound.play()
    }

    // MARK: Appearance and clock

    private var clock: Timer?

    private var appearanceObservation: NSKeyValueObservation?

    /// Reports the appearance now and again whenever it changes (Light, Dark, Auto at dusk).
    private func startAppearance() {
        reportAppearance()
        appearanceObservation = NSApp.observe(\.effectiveAppearance) { [weak self] _, _ in
            Task { @MainActor in
                guard let self, self.active.contains(.appearance) else { return }
                self.reportAppearance()
            }
        }
    }

    private func stopAppearance() {
        appearanceObservation?.invalidate()
        appearanceObservation = nil
    }

    private func reportAppearance() {
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        set("device.name", .text(Host.current().localizedName ?? "Mac"))
        set("device.dark", .bool(dark))
        set("device.scale", .number(Double(NSScreen.main?.backingScaleFactor ?? 2)))
    }

    // MARK: Motion

    /// How the Viewer's 3D iPhone is turned, in its own terms (`DeviceOrientation3D`, in
    /// degrees): the Mac has no gyroscope, so the turned phone stands in for the held one.
    var orbit: (pitch: Double, yaw: Double, roll: Double) = (0, 0, 0) {
        didSet { if active.contains(.motion) { reportMotion() } }
    }
    /// Whether turning the 3D iPhone tilts the prototype; read when reporting, by default
    /// the setting (`ViewerFrameSettings.orbitTiltsPrototype`).
    var orbitTiltsPrototype: () -> Bool = { ViewerFrameSettings.orbitTiltsPrototype }
    /// On while a paired phone's own tilt turns the 3D iPhone: that is the phone's motion,
    /// which the prototype feels whatever the setting says.
    var orbitFollowsPhone = false {
        didSet { if orbitFollowsPhone != oldValue, active.contains(.motion) { reportMotion() } }
    }
    private var motionSettingObserver: NSObjectProtocol?
    private var lastMotionEnabled: Bool?

    private func startMotion() {
        reportMotion()
        motionSettingObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.active.contains(.motion) else { return }
                let enabled = self.orbitFollowsPhone || self.orbitTiltsPrototype()
                guard enabled != self.lastMotionEnabled else { return }
                self.reportMotion()
            }
        }
    }

    private func stopMotion() {
        if let motionSettingObserver { NotificationCenter.default.removeObserver(motionSettingObserver) }
        motionSettingObserver = nil
        lastMotionEnabled = nil
    }

    /// The orbit as the Device Motion patch reports it: iOS's axes for a phone held
    /// upright facing you (x to the right, y up, z out of the screen), so pitch is the
    /// orbit's pitch (its positive brings the top toward you, as the phone's does), roll
    /// its yaw and yaw its roll. With the setting off, nothing reports the tilt.
    static func motion(pitch: Double, yaw: Double, roll: Double, enabled: Bool) -> [(String, Value)] {
        func angle(_ degrees: Double) -> Value { .number(enabled && degrees.isFinite ? degrees + 0 : 0) }
        return [
            ("motion.pitch", angle(pitch)),
            ("motion.roll", angle(yaw)),
            ("motion.yaw", angle(roll)),
            ("motion.available", .bool(enabled)),
        ]
    }

    /// The other way: the 3D iPhone's angle (`DeviceOrientation3D`'s pitch, yaw and roll)
    /// for a phone that reports these.
    static func orbit(pitch: Double, roll: Double, yaw: Double) -> DeviceOrientation3D {
        DeviceOrientation3D(pitch: pitch, yaw: roll, roll: yaw)
    }

    private func reportMotion() {
        let enabled = orbitFollowsPhone || orbitTiltsPrototype()
        lastMotionEnabled = enabled
        for (key, value) in Self.motion(pitch: orbit.pitch, yaw: orbit.yaw, roll: orbit.roll, enabled: enabled) {
            runtime?.setDevice(key, value)
        }
        onChange?()
    }

    private func startClock() {
        reportTime()
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.reportTime() }
        }
        RunLoop.main.add(timer, forMode: .common)
        clock = timer
    }

    private func stopClock() {
        clock?.invalidate()
        clock = nil
    }

    private func reportTime() {
        let now = Date()
        let parts = Calendar.current.dateComponents([.hour, .minute, .second], from: now)
        set("clock.hours", .number(Double(parts.hour ?? 0)))
        set("clock.minutes", .number(Double(parts.minute ?? 0)))
        set("clock.seconds", .number(Double(parts.second ?? 0)))
        set("clock.time", .text(now.formatted(date: .omitted, time: .shortened)))
        set("clock.date", .text(now.formatted(date: .abbreviated, time: .omitted)))
    }

    // MARK: Microphone

    private var audio: AVAudioEngine?

    private func startMicrophone() {
        set("microphone.available", .bool(false))
        AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
            Task { @MainActor in
                guard let self, granted, self.active.contains(.microphone), self.audio == nil else { return }
                let engine = AVAudioEngine()
                let input = engine.inputNode
                let format = input.outputFormat(forBus: 0)
                guard format.channelCount > 0, format.sampleRate > 0 else { return }
                Self.installLevelTap(on: input, format: format) { [weak self] level in
                    Task { @MainActor in
                        // A level measured just before the microphone stopped is not told.
                        guard let self, self.active.contains(.microphone), self.audio === engine else { return }
                        self.set("microphone.level", .number(level))
                    }
                }
                do {
                    try engine.start()
                    self.audio = engine
                    self.set("microphone.available", .bool(true))
                } catch {
                    input.removeTap(onBus: 0)
                }
            }
        }
    }

    /// Installs the audio tap from a nonisolated context so the AVFAudio callback closure
    /// does not inherit `@MainActor` isolation under `defaultIsolation(MainActor.self)`.
    private nonisolated static func installLevelTap(
        on input: AVAudioInputNode,
        format: AVAudioFormat,
        report: @escaping @Sendable (Double) -> Void
    ) {
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
            var sum: Float = 0
            for index in 0..<Int(buffer.frameLength) { sum += samples[index] * samples[index] }
            let rms = (sum / Float(buffer.frameLength)).squareRoot()
            // Map roughly -50 dB…0 dB onto 0…1.
            let decibels = 20 * log10(max(rms, 0.000_01))
            let level = Double(min(max((decibels + 50) / 50, 0), 1))
            report(level)
        }
    }

    private func stopMicrophone() {
        audio?.inputNode.removeTap(onBus: 0)
        audio?.stop()
        audio = nil
        set("microphone.level", .number(0))
        set("microphone.available", .bool(false))
    }

    // MARK: Location

    private var locator: CLLocationManager?

    private func startLocation() {
        set("location.available", .bool(false))
        let manager = CLLocationManager()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        manager.requestWhenInUseAuthorization()
        manager.startUpdatingLocation()
        locator = manager
    }

    private func stopLocation() {
        locator?.stopUpdatingLocation()
        locator?.delegate = nil
        locator = nil
    }

    // MARK: Camera

    /// Serializes `AVCaptureSession.startRunning()` and `stopRunning()` so rapid
    /// start/stop transitions cannot race across concurrent global queues.
    private nonisolated static let cameraQueue = DispatchQueue(label: "com.tango.device.camera", qos: .userInitiated)
    static let maxPhotos = 5

    private var session: AVCaptureSession?
    private var photoOutput: AVCapturePhotoOutput?
    private var photos: [String: CGImage] = [:]
    private var photoOrder: [String] = []
    private var photoCount = 0
    /// The live picture, for Camera views. nil until the camera is running.
    private(set) var previewLayer: AVCaptureVideoPreviewLayer?

    /// A photo taken by the Camera patch, by the name its Photo output carries.
    func photo(named name: String) -> CGImage? { photos[name] }

    private func startCamera() {
        set("camera.available", .bool(false))
        AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
            Task { @MainActor in
                guard let self, granted, self.active.contains(.camera), self.session == nil,
                      let camera = AVCaptureDevice.default(for: .video),
                      let input = try? AVCaptureDeviceInput(device: camera)
                else { return }
                let session = AVCaptureSession()
                session.sessionPreset = .photo
                let output = AVCapturePhotoOutput()
                guard session.canAddInput(input), session.canAddOutput(output) else { return }
                session.addInput(input)
                session.addOutput(output)
                let preview = AVCaptureVideoPreviewLayer(session: session)
                preview.videoGravity = .resizeAspectFill
                self.session = session
                self.photoOutput = output
                self.previewLayer = preview
                // Starting the session blocks, so it happens on the dedicated serial camera queue.
                nonisolated(unsafe) let captureSession = session
                Self.cameraQueue.async { captureSession.startRunning() }
                self.set("camera.available", .bool(true))
            }
        }
    }

    private func stopCamera() {
        if let session {
            nonisolated(unsafe) let captureSession = session
            Self.cameraQueue.async { captureSession.stopRunning() }
        }
        previewLayer?.removeFromSuperlayer()
        previewLayer = nil
        photoOutput = nil
        session = nil
        set("camera.available", .bool(false))
    }

    private func capturePhoto() {
        guard let photoOutput, session?.isRunning == true else { return }
        photoOutput.capturePhoto(with: AVCapturePhotoSettings(), delegate: self)
    }

    @discardableResult
    func storePhoto(_ image: CGImage) -> String {
        photoCount += 1
        let name = "capture:\(photoCount)"
        photos[name] = image
        photoOrder.append(name)
        // Evict oldest photos first (FIFO) instead of dropping the entire cache.
        while photoOrder.count > Self.maxPhotos {
            let oldest = photoOrder.removeFirst()
            photos.removeValue(forKey: oldest)
        }
        return name
    }

    fileprivate func received(photo data: Data) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return }
        let name = storePhoto(image)
        runtime?.setDevice("camera.photo", .text(name))
        runtime?.deviceEvent("camera.captured")
        onChange?()
    }
}

extension DeviceServices: CLLocationManagerDelegate {
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let coordinate = locations.last?.coordinate else { return }
        let latitude = coordinate.latitude
        let longitude = coordinate.longitude
        Task { @MainActor [weak self] in
            self?.set("location.latitude", .number(latitude))
            self?.set("location.longitude", .number(longitude))
            self?.set("location.available", .bool(true))
        }
    }

    /// Allowed (or refused) after the prompt: updates start then, or the prototype is told
    /// there is no location.
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        let id = ObjectIdentifier(manager)
        Task { @MainActor [weak self] in
            guard let self, let locator = self.locator, ObjectIdentifier(locator) == id else { return }
            switch status {
            case .authorizedAlways, .authorized: locator.startUpdatingLocation()
            case .denied, .restricted: self.set("location.available", .bool(false))
            default: break
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor [weak self] in self?.set("location.available", .bool(false)) }
    }
}

extension DeviceServices: AVCapturePhotoCaptureDelegate {
    nonisolated func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        guard let data = photo.fileDataRepresentation() else { return }
        Task { @MainActor [weak self] in self?.received(photo: data) }
    }
}
