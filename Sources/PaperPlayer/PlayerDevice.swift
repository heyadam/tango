import Foundation
import PaperEngine
import PaperHost
import PaperModel
import simd
#if canImport(UIKit)
import AudioToolbox
import CoreMotion
import UIKit
#endif

/// What of the phone a prototype gets: haptics, sound, the clock, the appearance, the
/// camera, motion, microphone and location. The clock and the reporting are tested on the
/// Mac. The phone's services are handed in as closures, which tests replace.
public final class PlayerDevice {
    /// The camera, as what starts it, stops it and takes a photo with it.
    struct Camera {
        var start: () -> Void
        var stop: () -> Void
        var capture: () -> Void
    }

    /// The phone's motion sensors: what starts them, handing each reading on (the attitude
    /// as Core Motion's rotation matrix, row by row, and gravity in the phone's axes), and
    /// what stops them.
    struct Motion {
        var start: (@escaping @MainActor (simd_double3x3, SIMD3<Double>) -> Void) -> Void
        var stop: () -> Void
    }

    struct Microphone {
        var start: (@escaping @MainActor (Double?) -> Void) -> Void
        var stop: () -> Void
    }

    struct Location {
        var start: (@escaping ((latitude: Double, longitude: Double)?) -> Void) -> Void
        var stop: () -> Void
    }

    private let assetSounds = AssetSounds()

    /// What the player supplies without a camera.
    static let always: Set<DeviceCapability> = [.clock, .appearance]
    /// What the player can supply with the services it was given.
    public var supported: Set<DeviceCapability> {
        var supported = Self.always
        if camera != nil { supported.insert(.camera) }
        if motion != nil { supported.insert(.motion) }
        if microphone != nil { supported.insert(.microphone) }
        if location != nil { supported.insert(.location) }
        return supported
    }

    /// Hands a value to the runtime: `Runtime.setDevice`.
    var report: (String, Value) -> Void
    /// Called after values arrived, so a resting display link runs again.
    public var onChange: (() -> Void)?
    /// Told each tilt reported to the Device Motion patch, and nil when motion stops.
    public var onMotion: (((pitch: Double, roll: Double, yaw: Double)?) -> Void)?
    /// The phone's name, whether it is dark, and its pixels per point.
    var appearance: () -> (name: String, dark: Bool, scale: Double)
    var haptic: (String) -> Void
    var sound: (String, Double) -> Void
    var camera: Camera?
    var motion: Motion?
    private let microphone: Microphone?
    private let location: Location?
    /// The attitude when motion started: the tilt is counted from how the phone was held then.
    private var motionReference: simd_double3x3?
    /// Whether Core Motion's matrix takes the reference frame's axes to the phone's (rather
    /// than the phone's to the reference frame's). Gravity tells the two apart; until it
    /// can, the first is assumed.
    private var attitudeMapsWorldToDevice = true

    public private(set) var active: Set<DeviceCapability> = []
    private var clock: Timer?
    public var isClockRunning: Bool { clock != nil }

    init(
        report: @escaping (String, Value) -> Void,
        appearance: @escaping () -> (name: String, dark: Bool, scale: Double),
        haptic: @escaping (String) -> Void,
        sound: @escaping (String, Double) -> Void,
        camera: Camera? = nil,
        motion: Motion? = nil,
        microphone: Microphone? = nil,
        location: Location? = nil
    ) {
        self.report = report
        self.appearance = appearance
        self.haptic = haptic
        self.sound = sound
        self.camera = camera
        self.motion = motion
        self.microphone = microphone
        self.location = location
    }

    isolated deinit {
        clock?.invalidate()
    }

    /// Starts what the prototype needs and the player has, and stops what it no longer
    /// needs. Empty while the prototype is not on screen.
    public func sync(_ wanted: Set<DeviceCapability>) {
        let wanted = wanted.intersection(supported)
        guard wanted != active else { return }
        let started = wanted.subtracting(active)
        let stopped = active.subtracting(wanted)
        active = wanted
        if stopped.contains(.clock) {
            clock?.invalidate()
            clock = nil
        }
        if stopped.contains(.camera) { camera?.stop() }
        if stopped.contains(.motion) {
            motion?.stop()
            onMotion?(nil)
        }
        if stopped.contains(.microphone) {
            microphone?.stop()
            reportMicrophone(nil)
        }
        if stopped.contains(.location) {
            location?.stop()
            reportLocation(nil)
        }
        if started.contains(.clock) { startClock() }
        if started.contains(.appearance) { reportAppearance() }
        if started.contains(.camera) { camera?.start() }
        if started.contains(.motion) { startMotion() }
        if started.contains(.microphone) {
            microphone?.start { [weak self] level in
                guard let self, self.active.contains(.microphone) else { return }
                self.reportMicrophone(level)
            }
        }
        if started.contains(.location) {
            location?.start { [weak self] coordinates in
                guard let self, self.active.contains(.location) else { return }
                self.reportLocation(coordinates)
            }
        }
    }

    public func stop() {
        assetSounds.stop()
        sync([])
    }

    public func perform(_ effect: DeviceEffect, assets: [String: Data] = [:]) {
        switch effect {
        case let .haptic(style): haptic(style)
        case let .sound(name, volume):
            if !assetSounds.play(name, volume: volume, assets: assets) { sound(name, volume) }
        // Only while the camera runs: off screen it does not.
        case .capturePhoto: if active.contains(.camera) { camera?.capture() }
        }
    }

    /// The appearance changed (dark mode turned on): reported again if it is wanted.
    public func appearanceChanged() {
        if active.contains(.appearance) { reportAppearance() }
    }

    private func set(_ key: String, _ value: Value) {
        report(key, value)
    }

    private func reportAppearance() {
        let now = appearance()
        set("device.name", .text(now.name))
        set("device.dark", .bool(now.dark))
        set("device.scale", .number(now.scale))
        onChange?()
    }

    private func reportMicrophone(_ level: Double?) {
        set("microphone.level", .number(level ?? 0))
        set("microphone.available", .bool(level != nil))
        onChange?()
    }

    private func reportLocation(_ coordinates: (latitude: Double, longitude: Double)?) {
        if let coordinates {
            set("location.latitude", .number(coordinates.latitude))
            set("location.longitude", .number(coordinates.longitude))
        }
        set("location.available", .bool(coordinates != nil))
        onChange?()
    }

    // MARK: Motion

    private func startMotion() {
        motionReference = nil
        reportMotion(pitch: 0, roll: 0, yaw: 0)
        motion?.start { [weak self] attitude, gravity in
            self?.receiveMotion(attitude: attitude, gravity: gravity)
        }
    }

    /// Counts the tilt from how the phone is held now: the next reading is the rest, and
    /// until it comes the patch reads 0.
    public func recenterMotion() {
        guard active.contains(.motion) else { return }
        motionReference = nil
        reportMotion(pitch: 0, roll: 0, yaw: 0)
    }

    /// One reading from the sensors, reported as the Device Motion patch's angles: the
    /// first is the rest the tilt is counted from.
    func receiveMotion(attitude: simd_double3x3, gravity: SIMD3<Double>) {
        guard active.contains(.motion) else { return }
        if let worldToDevice = Self.attitudeMapsWorldToDevice(attitude, gravity: gravity) {
            attitudeMapsWorldToDevice = worldToDevice
        }
        guard let reference = motionReference else {
            motionReference = attitude
            return
        }
        // Both as the phone's axes in the reference frame, whichever way Core Motion has it.
        let deviceToWorld = { (matrix: simd_double3x3) in self.attitudeMapsWorldToDevice ? matrix.transpose : matrix }
        let angles = Self.motionAngles(from: deviceToWorld(reference), to: deviceToWorld(attitude))
        reportMotion(pitch: angles.pitch, roll: angles.roll, yaw: angles.yaw)
    }

    private func reportMotion(pitch: Double, roll: Double, yaw: Double) {
        func angle(_ degrees: Double) -> Value { .number(degrees.isFinite ? degrees + 0 : 0) }
        set("motion.pitch", angle(pitch))
        set("motion.roll", angle(roll))
        set("motion.yaw", angle(yaw))
        set("motion.available", .bool(true))
        onChange?()
        if pitch.isFinite, roll.isFinite, yaw.isFinite { onMotion?((pitch + 0, roll + 0, yaw + 0)) }
    }

    /// Whether `attitude` takes the reference frame's axes to the phone's: then it turns
    /// the reference frame's down (its z is up) into `gravity`, as the phone feels it. Nil
    /// when the two readings are too alike to tell, as with the phone lying flat.
    static func attitudeMapsWorldToDevice(_ attitude: simd_double3x3, gravity: SIMD3<Double>) -> Bool? {
        let down = SIMD3<Double>(0, 0, -1)
        let forward = simd_length(attitude * down - gravity)
        let backward = simd_length(attitude.transpose * down - gravity)
        guard forward.isFinite, backward.isFinite, abs(forward - backward) > 0.3 else { return nil }
        return forward < backward
    }

    /// How the phone turned from `rest` to `now` (each its axes in the reference frame, as
    /// columns), in its own axes as it was at rest: x to the right, y up, z out of the
    /// screen. Pitch turns about x (the top coming toward you is positive), roll about y
    /// (the right edge going away) and yaw about z (counter-clockwise), applied as
    /// `Rz(yaw) · Rx(pitch) · Ry(roll)`, the order the Mac's 3D iPhone turns in. Degrees.
    static func motionAngles(from rest: simd_double3x3, to now: simd_double3x3) -> (pitch: Double, roll: Double, yaw: Double) {
        let turn = rest.transpose * now
        // simd is column-major: `turn[column][row]`.
        let pitch = asin(min(max(turn[1][2], -1), 1))
        let roll = atan2(-turn[0][2], turn[2][2])
        let yaw = atan2(-turn[1][0], turn[1][1])
        return (pitch * 180 / .pi, roll * 180 / .pi, yaw * 180 / .pi)
    }

    private func startClock() {
        reportTime()
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.reportTime() }
        }
        RunLoop.main.add(timer, forMode: .common)
        clock = timer
    }

    /// The time now, as the Mac's Viewer reports it.
    func reportTime(_ now: Date = Date()) {
        let parts = Calendar.current.dateComponents([.hour, .minute, .second], from: now)
        set("clock.hours", .number(Double(parts.hour ?? 0)))
        set("clock.minutes", .number(Double(parts.minute ?? 0)))
        set("clock.seconds", .number(Double(parts.second ?? 0)))
        set("clock.time", .text(now.formatted(date: .omitted, time: .shortened)))
        set("clock.date", .text(now.formatted(date: .abbreviated, time: .omitted)))
        onChange?()
    }
}

#if canImport(UIKit)
extension PlayerDevice {
    /// The phone's own: its feedback generators, its system sounds, its appearance as
    /// `traits` says.
    convenience init(runtime: Runtime, camera: PlayerCamera?, traits: @escaping () -> UITraitCollection) {
        let feedback = Feedback()
        let meter = AudioLevelMeter()
        let locator = DeviceLocator()
        self.init(
            report: { [weak runtime] key, value in runtime?.setDevice(key, value) },
            appearance: {
                let traits = traits()
                return (UIDevice.current.name, traits.userInterfaceStyle == .dark, Double(traits.displayScale))
            },
            haptic: { feedback.play($0) },
            sound: { name, _ in Self.playSound(name) },
            camera: camera.map { camera in
                Camera(start: { camera.start() }, stop: { camera.stop() }, capture: { camera.capture() })
            },
            motion: Self.phoneMotion(),
            microphone: Microphone(start: meter.start, stop: meter.stop),
            location: Location(start: locator.start, stop: locator.stop)
        )
    }

    /// Core Motion's device motion, sixty times a second, where the phone has it (the
    /// simulator does not). It needs no permission.
    static func phoneMotion() -> Motion? {
        let manager = CMMotionManager()
        guard manager.isDeviceMotionAvailable else { return nil }
        manager.deviceMotionUpdateInterval = 1 / 60
        return Motion(
            start: { receive in
                // The compass keeps the turn about the vertical from drifting, where there is one.
                let frame: CMAttitudeReferenceFrame =
                    CMMotionManager.availableAttitudeReferenceFrames().contains(.xArbitraryCorrectedZVertical)
                    ? .xArbitraryCorrectedZVertical : .xArbitraryZVertical
                manager.startDeviceMotionUpdates(using: frame, to: .main) { data, _ in
                    guard let data else { return }
                    let m = data.attitude.rotationMatrix
                    let attitude = simd_double3x3(rows: [
                        SIMD3(m.m11, m.m12, m.m13), SIMD3(m.m21, m.m22, m.m23), SIMD3(m.m31, m.m32, m.m33),
                    ])
                    let gravity = SIMD3(data.gravity.x, data.gravity.y, data.gravity.z)
                    MainActor.assumeIsolated { receive(attitude, gravity) }
                }
            },
            stop: { manager.stopDeviceMotionUpdates() }
        )
    }

    /// The Mac's sound names, as the iPhone's nearest system sounds. A system sound plays
    /// at the ringer's volume, and not at all with the phone silenced: Volume is not
    /// heard here. One with no near match (Hero, Funk, Bottle, Submarine) is a tock.
    static let sounds: [String: SystemSoundID] = [
        "Tink": 1103, "Pop": 1104, "Purr": 1105, "Glass": 1009, "Ping": 1057, "Shutter": 1108,
    ]

    static func playSound(_ name: String) {
        AudioServicesPlaySystemSound(sounds[name] ?? 1104)
    }

    /// The generators, kept so each is prepared once rather than made for every tap.
    final class Feedback {
        private lazy var tap = UIImpactFeedbackGenerator(style: .medium)
        private lazy var level = UIImpactFeedbackGenerator(style: .rigid)
        private lazy var selection = UISelectionFeedbackGenerator()

        func play(_ style: String) {
            switch style {
            case "Alignment": selection.selectionChanged()
            case "Level Change": level.impactOccurred()
            default: tap.impactOccurred()
            }
        }
    }
}
#endif
