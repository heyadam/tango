import Foundation
import Testing
import PaperEngine
import PaperModel
@testable import PaperPlayer

@Suite struct PlayerDeviceTests {
    final class Heard {
        var values: [String: Value] = [:]
        var haptics: [String] = []
        var sounds: [String] = []
    }

    private func device() -> (PlayerDevice, Heard) {
        let heard = Heard()
        let device = PlayerDevice(
            report: { heard.values[$0] = $1 },
            appearance: { ("Test iPhone", true, 3) },
            haptic: { heard.haptics.append($0) },
            sound: { name, _ in heard.sounds.append(name) }
        )
        return (device, heard)
    }

    @Test func onlyWhatThePhoneHasStartsAndTheClockStopsWithIt() {
        let (device, heard) = device()
        device.sync([.clock, .appearance, .camera, .microphone, .location])
        #expect(device.active == [.clock, .appearance])
        #expect(device.isClockRunning)
        #expect(heard.values["device.name"] == .text("Test iPhone"))
        #expect(heard.values["device.dark"] == .bool(true))
        #expect(heard.values["device.scale"] == .number(3))
        #expect(heard.values["clock.hours"] != nil)
        #expect(heard.values["camera.available"] == nil)
        // Off screen, or in the background: nothing runs.
        device.stop()
        #expect(device.active.isEmpty)
        #expect(!device.isClockRunning)
    }

    @Test func aPhoneWithACameraRunsItOnlyWhileWantedAndTakesPhotosThen() {
        var heard: [String] = []
        let device = PlayerDevice(
            report: { _, _ in }, appearance: { ("Test iPhone", false, 3) }, haptic: { _ in }, sound: { _, _ in },
            camera: .init(start: { heard.append("start") }, stop: { heard.append("stop") }, capture: { heard.append("capture") })
        )
        #expect(device.supported.contains(.camera))
        device.perform(.capturePhoto)
        #expect(heard.isEmpty)
        device.sync([.camera, .microphone])
        #expect(device.active == [.camera])
        device.sync([.camera, .clock])
        device.perform(.capturePhoto)
        #expect(heard == ["start", "capture"])
        device.stop()
        device.perform(.capturePhoto)
        #expect(heard == ["start", "capture", "stop"])
    }

    @Test func theClockReportsTheTimeAsTheMacDoes() throws {
        let (device, heard) = device()
        let noon = try #require(Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: 29, hour: 12, minute: 34, second: 56)))
        device.reportTime(noon)
        #expect(heard.values["clock.hours"] == .number(12))
        #expect(heard.values["clock.minutes"] == .number(34))
        #expect(heard.values["clock.seconds"] == .number(56))
    }

    @Test func effectsReachTheHapticsAndSounds() {
        let (device, heard) = device()
        device.perform(.haptic(style: "Alignment"))
        device.perform(.sound(name: "Tink", volume: 0.5))
        device.perform(.capturePhoto)
        #expect(heard.haptics == ["Alignment"])
        #expect(heard.sounds == ["Tink"])
    }

    @Test func aChangedAppearanceIsReportedOnlyWhenWanted() {
        let (device, heard) = device()
        device.appearanceChanged()
        #expect(heard.values.isEmpty)
        device.sync([.appearance])
        heard.values = [:]
        device.appearanceChanged()
        #expect(heard.values["device.dark"] == .bool(true))
    }
}
