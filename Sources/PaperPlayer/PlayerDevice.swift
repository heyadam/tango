import Foundation
import PaperEngine
import PaperModel
#if canImport(UIKit)
import AudioToolbox
import UIKit
#endif

/// What of the phone a prototype gets: haptics, sound, the clock, and the appearance.
/// The Mac's Viewer has its own (`DeviceServices`, which also has the camera, the
/// microphone and location); the player does not yet run those, and their patches say
/// they are unavailable. The clock and the reporting are here and tested on the Mac;
/// what is iOS's own (feedback generators, system sounds, the trait collection) is behind
/// `canImport(UIKit)` and handed in as closures, which tests replace.
public final class PlayerDevice {
    /// What the player can supply.
    public static let supported: Set<DeviceCapability> = [.clock, .appearance]

    /// Hands a value to the runtime: `Runtime.setDevice`.
    var report: (String, Value) -> Void
    /// Called after values arrived, so a resting display link runs again.
    public var onChange: (() -> Void)?
    /// The phone's name, whether it is dark, and its pixels per point.
    var appearance: () -> (name: String, dark: Bool, scale: Double)
    var haptic: (String) -> Void
    var sound: (String, Double) -> Void

    public private(set) var active: Set<DeviceCapability> = []
    private var clock: Timer?
    public var isClockRunning: Bool { clock != nil }

    init(
        report: @escaping (String, Value) -> Void,
        appearance: @escaping () -> (name: String, dark: Bool, scale: Double),
        haptic: @escaping (String) -> Void,
        sound: @escaping (String, Double) -> Void
    ) {
        self.report = report
        self.appearance = appearance
        self.haptic = haptic
        self.sound = sound
    }

    isolated deinit {
        clock?.invalidate()
    }

    /// Starts what the prototype needs and the player has, and stops what it no longer
    /// needs. Empty while the prototype is not on screen.
    public func sync(_ wanted: Set<DeviceCapability>) {
        let wanted = wanted.intersection(Self.supported)
        guard wanted != active else { return }
        let started = wanted.subtracting(active)
        if active.contains(.clock), !wanted.contains(.clock) {
            clock?.invalidate()
            clock = nil
        }
        active = wanted
        if started.contains(.clock) { startClock() }
        if started.contains(.appearance) { reportAppearance() }
    }

    public func stop() { sync([]) }

    public func perform(_ effect: DeviceEffect) {
        switch effect {
        case let .haptic(style): haptic(style)
        case let .sound(name, volume): sound(name, volume)
        // The camera does not run here, so there is nothing to take a photo with.
        case .capturePhoto: break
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
    public convenience init(runtime: Runtime, traits: @escaping () -> UITraitCollection) {
        let feedback = Feedback()
        self.init(
            report: { [weak runtime] key, value in runtime?.setDevice(key, value) },
            appearance: {
                let traits = traits()
                return (UIDevice.current.name, traits.userInterfaceStyle == .dark, Double(traits.displayScale))
            },
            haptic: { feedback.play($0) },
            sound: { name, _ in Self.playSound(name) }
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
