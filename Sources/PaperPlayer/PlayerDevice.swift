import Foundation
import PaperEngine
import PaperHost
import PaperModel
#if canImport(UIKit)
import AudioToolbox
import UIKit
#endif

/// What of the phone a prototype gets: haptics, sound, the clock, the appearance and the
/// camera. The Mac's Viewer has its own (`DeviceServices`, which also has the microphone
/// and location); the player does not yet run those, and their patches say they are
/// unavailable. The clock and the reporting are here and tested on the Mac; what is iOS's
/// own (feedback generators, system sounds, the trait collection, the camera) is behind
/// `canImport(UIKit)` and handed in as closures, which tests replace.
public final class PlayerDevice {
    /// The camera, as what starts it, stops it and takes a photo with it.
    struct Camera {
        var start: () -> Void
        var stop: () -> Void
        var capture: () -> Void
    }

    private let assetSounds = AssetSounds()

    /// What the player supplies without a camera.
    static let always: Set<DeviceCapability> = [.clock, .appearance]
    /// What the player can supply: the camera too, where there is one.
    public var supported: Set<DeviceCapability> { camera == nil ? Self.always : Self.always.union([.camera]) }

    /// Hands a value to the runtime: `Runtime.setDevice`.
    var report: (String, Value) -> Void
    /// Called after values arrived, so a resting display link runs again.
    public var onChange: (() -> Void)?
    /// The phone's name, whether it is dark, and its pixels per point.
    var appearance: () -> (name: String, dark: Bool, scale: Double)
    var haptic: (String) -> Void
    var sound: (String, Double) -> Void
    var camera: Camera?

    public private(set) var active: Set<DeviceCapability> = []
    private var clock: Timer?
    public var isClockRunning: Bool { clock != nil }

    init(
        report: @escaping (String, Value) -> Void,
        appearance: @escaping () -> (name: String, dark: Bool, scale: Double),
        haptic: @escaping (String) -> Void,
        sound: @escaping (String, Double) -> Void,
        camera: Camera? = nil
    ) {
        self.report = report
        self.appearance = appearance
        self.haptic = haptic
        self.sound = sound
        self.camera = camera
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
        if active.contains(.clock), !wanted.contains(.clock) {
            clock?.invalidate()
            clock = nil
        }
        if active.contains(.camera), !wanted.contains(.camera) { camera?.stop() }
        active = wanted
        if started.contains(.clock) { startClock() }
        if started.contains(.appearance) { reportAppearance() }
        if started.contains(.camera) { camera?.start() }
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
            }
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
