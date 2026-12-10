#if os(iOS)
import AVFoundation
#endif
import Foundation
import Testing
import PaperEngine
@testable import PaperHost
import PaperModel
import simd
@testable import PaperPlayer

@Suite(.serialized) struct PlayerDeviceTests {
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

    @Test func microphoneAndLocationReportOnlyWhileWanted() throws {
        var heard: [String: Value] = [:]
        var readLevel: (@MainActor (Double?) -> Void)?
        var locate: (((latitude: Double, longitude: Double)?) -> Void)?
        var stopped: Set<DeviceCapability> = []
        let device = PlayerDevice(
            report: { heard[$0] = $1 }, appearance: { ("Test iPhone", false, 3) }, haptic: { _ in }, sound: { _, _ in },
            microphone: .init(start: { readLevel = $0 }, stop: { stopped.insert(.microphone) }),
            location: .init(start: { locate = $0 }, stop: { stopped.insert(.location) })
        )
        #expect(device.supported.isSuperset(of: [.microphone, .location]))
        device.sync([.microphone, .location])
        let level = try #require(readLevel)
        let location = try #require(locate)
        level(0.75)
        location((47.6, -122.3))
        #expect(heard["microphone.level"] == .number(0.75))
        #expect(heard["microphone.available"] == .bool(true))
        #expect(heard["location.latitude"] == .number(47.6))
        #expect(heard["location.longitude"] == .number(-122.3))
        #expect(heard["location.available"] == .bool(true))

        device.sync([.location])
        level(1)
        #expect(stopped == [.microphone])
        #expect(heard["microphone.level"] == .number(0))
        #expect(heard["microphone.available"] == .bool(false))
        #expect(heard["location.available"] == .bool(true))
        device.stop()
        location((40, -120))
        #expect(stopped == [.microphone, .location])
        #expect(heard["location.latitude"] == .number(47.6))
        #expect(heard["location.available"] == .bool(false))
    }

    /// A turn as the patch counts it: `Rz(yaw) · Rx(pitch) · Ry(roll)`, right-handed, degrees.
    private func turn(pitch: Double, roll: Double, yaw: Double) -> simd_double3x3 {
        let (a, b, c) = (pitch * .pi / 180, roll * .pi / 180, yaw * .pi / 180)
        let x = simd_double3x3(rows: [SIMD3(1, 0, 0), SIMD3(0, cos(a), -sin(a)), SIMD3(0, sin(a), cos(a))])
        let y = simd_double3x3(rows: [SIMD3(cos(b), 0, sin(b)), SIMD3(0, 1, 0), SIMD3(-sin(b), 0, cos(b))])
        let z = simd_double3x3(rows: [SIMD3(cos(c), -sin(c), 0), SIMD3(sin(c), cos(c), 0), SIMD3(0, 0, 1)])
        return z * x * y
    }

    @Test func thePhonesTiltIsCountedFromHowItWasHeldWhenItStarted() throws {
        var heard: [String: Value] = [:]
        var receive: (@MainActor (simd_double3x3, SIMD3<Double>) -> Void)?
        var stopped = false
        let device = PlayerDevice(
            report: { heard[$0] = $1 }, appearance: { ("Test iPhone", false, 3) }, haptic: { _ in }, sound: { _, _ in },
            motion: .init(start: { receive = $0 }, stop: { stopped = true })
        )
        #expect(device.supported.contains(.motion))
        device.sync([.motion])
        #expect(heard["motion.available"] == .bool(true))
        #expect(heard["motion.roll"] == .number(0))
        let send = try #require(receive)
        let down = SIMD3<Double>(0, 0, -1)
        func degrees(_ key: String) -> Double { heard[key]?.numberValue ?? .nan }

        // Held tipped back, as one holds a phone; then turned from there. Core Motion's
        // matrix takes the reference frame's axes to the phone's, and gravity says so.
        let rest = turn(pitch: 70, roll: 0, yaw: 0)
        for (pitch, roll, yaw) in [(0.0, 0.0, 0.0), (10.0, 20.0, 5.0), (-30.0, -45.0, 12.0)] {
            let now = rest * turn(pitch: pitch, roll: roll, yaw: yaw)
            if pitch == 0, roll == 0, yaw == 0 { send(rest.transpose, rest.transpose * down); continue }
            send(now.transpose, now.transpose * down)
            #expect(abs(degrees("motion.pitch") - pitch) < 1e-6)
            #expect(abs(degrees("motion.roll") - roll) < 1e-6)
            #expect(abs(degrees("motion.yaw") - yaw) < 1e-6)
        }

        // Read the other way round (the phone's axes to the reference frame's), gravity
        // tells it apart and the angles are the same.
        device.stop()
        #expect(stopped)
        device.sync([.motion])
        let flipped = turn(pitch: 70, roll: 0, yaw: 30)
        let now = flipped * turn(pitch: 15, roll: -25, yaw: 8)
        send(flipped, flipped.transpose * down)
        send(now, now.transpose * down)
        #expect(abs(degrees("motion.pitch") - 15) < 1e-6)
        #expect(abs(degrees("motion.roll") + 25) < 1e-6)
        #expect(abs(degrees("motion.yaw") - 8) < 1e-6)

        // Recentered while held turned: 0 at once, then counted from how it is held now.
        device.recenterMotion()
        #expect(degrees("motion.pitch") == 0 && degrees("motion.roll") == 0 && degrees("motion.yaw") == 0)
        send(now, now.transpose * down)
        #expect(degrees("motion.pitch") == 0)
        let further = now * turn(pitch: 5, roll: 0, yaw: 0)
        send(further, further.transpose * down)
        #expect(abs(degrees("motion.pitch") - 5) < 1e-6)
        #expect(abs(degrees("motion.roll")) < 1e-6)

        // Readings after it stopped are dropped.
        device.stop()
        send(rest.transpose, rest.transpose * down)
        #expect(abs(degrees("motion.pitch") - 5) < 1e-6)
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

    #if os(iOS)
    @Test func liveSharedSessionSwitchesBetweenPlaybackAndPlayAndRecordOnIOS() async throws {
        let hostSession = HostAudioSession.shared
        let avSession = AVAudioSession.sharedInstance()
        var playbackHeld = false
        var inputCount = 0
        defer {
            while inputCount > 0 {
                hostSession.release(.input)
                inputCount -= 1
            }
            if playbackHeld { hostSession.release(.playback) }
        }

        try hostSession.acquire(.playback)
        playbackHeld = true
        #expect(hostSession.isActive)
        #expect(avSession.category == .playback)
        #expect(avSession.mode == .spokenAudio)

        try hostSession.acquire(.input)
        inputCount += 1
        #expect(avSession.category == .playAndRecord)

        // System deactivation resets HostAudioSession.shared.isActive even without an active meter,
        // and the next acquire reactivates it while already in .input.
        NotificationCenter.default.post(name: AVAudioSession.didBecomeInactiveNotification, object: avSession)
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        #expect(!hostSession.isActive)

        try hostSession.acquire(.input)
        inputCount += 1
        #expect(hostSession.isActive)
        #expect(avSession.category == .playAndRecord)

        hostSession.release(.input)
        inputCount -= 1
        #expect(avSession.category == .playAndRecord)

        hostSession.release(.input)
        inputCount -= 1
        #expect(avSession.category == .playback)

        hostSession.release(.playback)
        playbackHeld = false
        #expect(!hostSession.isActive)
    }

    @Test func liveHostOnIOSStartsHiddenAndDefersFirstFrameUntilStarted() {
        let box = Layer(name: "Box", kind: .view, properties: [.opacity: .number(1)])
        var screen = Layer(name: "Screen", kind: .screen)
        screen.children = [box]
        let viewPatch = PatchNode(kind: PatchKind.view, layerID: box.id)
        let add = PatchNode(kind: "add", inputs: ["a": .number(0.25), "b": .number(0.5)])
        var graph = Graph(nodes: [viewPatch, add])
        graph.connect(from: PortRef(node: add.id, port: "result"), to: PortRef(node: viewPatch.id, port: LayerProperty.opacity.rawValue))
        let host = PrototypeHost(package: DocumentPackage(document: PaperModel.Document(screen: screen, graph: graph)))
        #expect(!host.isOnScreen)
        #expect(host.apple.hidden)
        #expect(host.runtime.outputValue(PortRef(node: add.id, port: "result")) == .number(0))
        #expect(host.runtime.resolvedLayer(box.id)?.opacity == 1)

        host.isOnScreen = true
        #expect(!host.apple.hidden)
        #expect(host.runtime.outputValue(PortRef(node: add.id, port: "result")) == .number(0))
        #expect(host.runtime.resolvedLayer(box.id)?.opacity == 1)

        host.start()
        #expect(host.runtime.outputValue(PortRef(node: add.id, port: "result")) == .number(0.75))
        #expect(host.runtime.resolvedLayer(box.id)?.opacity == 0.75)
        host.step(dt: 1 / 60)
        host.stop()
        #expect(host.isStopped)
    }

    @Test func queuedResumptionSurvivesCaptureRestartAndDeactivationOnIOS() async throws {
        let hostSession = HostAudioSession.shared
        let avSession = AVAudioSession.sharedInstance()
        try hostSession.acquire(.playback)
        defer { hostSession.release(.playback) }

        var events: [@MainActor @Sendable (AudioLevelMeter.CaptureEvent) -> Void] = []
        var stops = 0
        var levels: [Double?] = []
        let meter = AudioLevelMeter(
            permission: { $0(true) },
            capture: { _, onEvent in
                guard (try? hostSession.acquire(.input)) != nil else { return nil }
                events.append(onEvent)
                return {
                    hostSession.release(.input)
                    stops += 1
                }
            },
            observeSystemEvents: true
        )
        defer { meter.stop() }

        meter.start { levels.append($0) }
        let firstEvent = try #require(events.first)

        // Queue a route restart, a system deactivation, and a resumption in order while playback keeps the session active.
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                firstEvent(.restart)
            }
        }
        NotificationCenter.default.post(name: AVAudioSession.didBecomeInactiveNotification, object: avSession)
        NotificationCenter.default.post(
            name: AVAudioSession.resumptionRecommendationNotification,
            object: avSession,
            userInfo: [:]
        )
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }

        #expect(events.count == 3)
        #expect(stops == 2)
        #expect(levels == [nil, 0, nil, 0, nil, 0])
    }

    @Test func routeChangeRecoversAfterFailedRestartWithoutTriggeringOnCategoryChangeOrInterruptionOnIOS() async throws {
        let hostSession = HostAudioSession.shared
        let avSession = AVAudioSession.sharedInstance()
        try hostSession.acquire(.playback)
        defer { hostSession.release(.playback) }

        var events: [@MainActor @Sendable (AudioLevelMeter.CaptureEvent) -> Void] = []
        var shouldFailCapture = false
        var levels: [Double?] = []
        let meter = AudioLevelMeter(
            permission: { $0(true) },
            capture: { _, onEvent in
                guard !shouldFailCapture else { return nil }
                events.append(onEvent)
                return {}
            },
            observeSystemEvents: true
        )
        defer { meter.stop() }

        meter.start { levels.append($0) }
        let firstEvent = try #require(events.first)

        // Fail restart so the meter waits in unavailable state for a genuine route change.
        shouldFailCapture = true
        firstEvent(.restart)
        #expect(levels == [nil, 0, nil])

        // .categoryChange must not trigger a retry, while .routeConfigurationChange recovers once hardware is ready.
        shouldFailCapture = false
        NotificationCenter.default.post(
            name: AVAudioSession.routeChangeNotification,
            object: avSession,
            userInfo: [AVAudioSessionRouteChangeReasonKey: AVAudioSession.RouteChangeReason.categoryChange.rawValue]
        )
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        #expect(events.count == 1)

        NotificationCenter.default.post(
            name: AVAudioSession.routeChangeNotification,
            object: avSession,
            userInfo: [AVAudioSessionRouteChangeReasonKey: AVAudioSession.RouteChangeReason.routeConfigurationChange.rawValue]
        )
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        #expect(events.count == 2)

        // While interrupted, a route change must stay quiet until resumption clears isInterrupted.
        NotificationCenter.default.post(name: AVAudioSession.didBecomeInactiveNotification, object: avSession)
        NotificationCenter.default.post(
            name: AVAudioSession.routeChangeNotification,
            object: avSession,
            userInfo: [AVAudioSessionRouteChangeReasonKey: AVAudioSession.RouteChangeReason.newDeviceAvailable.rawValue]
        )
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        #expect(events.count == 2)

        NotificationCenter.default.post(
            name: AVAudioSession.resumptionRecommendationNotification,
            object: avSession,
            userInfo: [:]
        )
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        #expect(events.count == 3)
        #expect(levels == [nil, 0, nil, 0, nil, 0])
    }
    #endif
}
