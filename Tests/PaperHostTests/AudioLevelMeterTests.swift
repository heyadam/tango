import Testing
@testable import PaperHost

@Suite struct AudioLevelMeterTests {
    @MainActor
    private final class DeliveryQueue {
        var pending: [@MainActor () -> Void] = []
        func enqueue(_ work: @escaping @MainActor () -> Void) { pending.append(work) }
        func flushAll() { while !pending.isEmpty { pending.removeFirst()() } }
        func flushNext() { pending.removeFirst()() }
    }

    @Test func aPermissionReplyAndSamplesBelongToTheStartThatRequestedThem() throws {
        var permissions: [@MainActor @Sendable (Bool) -> Void] = []
        var samples: [@Sendable (Double) -> Void] = []
        let deliveries = DeliveryQueue()
        var levels: [Double?] = []
        var stops = 0
        let meter = AudioLevelMeter(
            permission: { permissions.append($0) },
            capture: { report, _ in
                samples.append(report)
                return { stops += 1 }
            },
            deliver: { work in MainActor.assumeIsolated { deliveries.enqueue(work) } }
        )
        meter.start { levels.append($0) }
        meter.stop()
        meter.start { levels.append($0) }
        permissions[0](true)
        #expect(samples.isEmpty)
        permissions[1](true)
        let old = try #require(samples.first)
        meter.stop()
        meter.start { levels.append($0) }
        permissions[2](true)
        let current = try #require(samples.last)

        old(0.5)
        current(0.7)
        #expect(deliveries.pending.count == 2)
        deliveries.flushAll()
        #expect(levels == [nil, nil, 0, nil, 0, 0.7])
        meter.stop()
        #expect(stops == 2)
    }

    @Test func interruptionsAndRouteChangesDropToUnavailableAndRecoverWhenCaptureRestarts() throws {
        var samples: [@Sendable (Double) -> Void] = []
        var events: [@MainActor @Sendable (AudioLevelMeter.CaptureEvent) -> Void] = []
        let deliveries = DeliveryQueue()
        var levels: [Double?] = []
        var stops = 0
        var shouldFailNextCapture = false

        let meter = AudioLevelMeter(
            permission: { $0(true) },
            capture: { report, onEvent in
                guard !shouldFailNextCapture else { return nil }
                samples.append(report)
                events.append(onEvent)
                return { stops += 1 }
            },
            deliver: { work in MainActor.assumeIsolated { deliveries.enqueue(work) } }
        )

        meter.start { levels.append($0) }
        let firstSample = try #require(samples.first)
        let firstEvent = try #require(events.first)
        firstSample(0.6)
        #expect(deliveries.pending.count == 1)
        deliveries.flushNext()
        #expect(levels == [nil, 0, 0.6])

        // Queue a sample before interruption, then deliver it explicitly while interrupted (before .restart).
        firstSample(0.8)
        #expect(deliveries.pending.count == 1)
        firstEvent(.interrupted)
        #expect(levels == [nil, 0, 0.6, nil])
        deliveries.flushNext()
        #expect(levels == [nil, 0, 0.6, nil])
        #expect(stops == 0)

        // Interruption end restarts capture cleanly and ignores samples from the replaced engine.
        firstEvent(.restart)
        #expect(stops == 1)
        #expect(samples.count == 2)
        let secondSample = try #require(samples.last)
        let secondEvent = try #require(events.last)
        firstSample(0.9)
        secondSample(0.4)
        #expect(deliveries.pending.count == 2)
        deliveries.flushAll()
        #expect(levels == [nil, 0, 0.6, nil, 0, 0.4])

        // Route or format change drops to nil and recovers on restart.
        secondEvent(.restart)
        #expect(stops == 2)
        #expect(samples.count == 3)
        let thirdEvent = try #require(events.last)
        #expect(levels == [nil, 0, 0.6, nil, 0, 0.4, nil, 0])

        // A failed restart leaves the meter unavailable while keeping recovery observers alive until stop().
        shouldFailNextCapture = true
        thirdEvent(.restart)
        #expect(stops == 2)
        #expect(samples.count == 3)
        #expect(levels == [nil, 0, 0.6, nil, 0, 0.4, nil, 0, nil])

        // A later recovery event restarts capture cleanly using the retained observer.
        shouldFailNextCapture = false
        thirdEvent(.restart)
        #expect(stops == 3)
        #expect(samples.count == 4)
        #expect(levels == [nil, 0, 0.6, nil, 0, 0.4, nil, 0, nil, 0])

        meter.stop()
        #expect(stops == 4)
    }

    @Test func stoppingInsideRestartReportNeverReopensCapture() throws {
        var event: (@MainActor @Sendable (AudioLevelMeter.CaptureEvent) -> Void)?
        var captureCalls = 0
        var stops = 0
        var meter: AudioLevelMeter!
        meter = AudioLevelMeter(
            permission: { $0(true) },
            capture: { _, onEvent in
                captureCalls += 1
                event = onEvent
                return { stops += 1 }
            }
        )

        var sawZero = false
        meter.start { level in
            if level == 0 {
                sawZero = true
            } else if sawZero, level == nil {
                meter.stop()
            }
        }
        let activeEvent = try #require(event)
        activeEvent(.restart)
        #expect(captureCalls == 1)
        #expect(stops == 1)
    }

    @Test func tapBufferSizeTargetsSupportedDurationWindow() {
        for sampleRate in [8_000.0, 16_000, 44_100, 48_000, 96_000, 192_000] {
            let frames = AudioLevelMeter.tapBufferSize(for: sampleRate)
            let duration = Double(frames) / sampleRate
            #expect(duration >= 0.1 && duration <= 0.4)
        }
        #expect(AudioLevelMeter.tapBufferSize(for: 0) == 4_800)
        #expect(AudioLevelMeter.tapBufferSize(for: .nan) == 4_800)
    }
}
