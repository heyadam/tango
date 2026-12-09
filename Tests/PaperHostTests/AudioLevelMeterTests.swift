import Testing
@testable import PaperHost

@Suite struct AudioLevelMeterTests {
    @Test func aPermissionReplyAndSamplesBelongToTheStartThatRequestedThem() async throws {
        var permissions: [@MainActor @Sendable (Bool) -> Void] = []
        var samples: [@Sendable (Double) -> Void] = []
        var levels: [Double?] = []
        var stops = 0
        let meter = AudioLevelMeter(permission: { permissions.append($0) }, capture: { report, _ in
            samples.append(report)
            return { stops += 1 }
        })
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
        for _ in 0..<100 where levels.last != 0.7 { await Task.yield() }
        #expect(levels == [nil, nil, 0, nil, 0, 0.7])
        meter.stop()
        #expect(stops == 2)
    }

    @Test func interruptionsAndRouteChangesDropToUnavailableAndRecoverWhenCaptureRestarts() async throws {
        var samples: [@Sendable (Double) -> Void] = []
        var events: [@MainActor @Sendable (AudioLevelMeter.CaptureEvent) -> Void] = []
        var levels: [Double?] = []
        var stops = 0
        var shouldFailNextCapture = false

        let meter = AudioLevelMeter(permission: { $0(true) }, capture: { report, onEvent in
            guard !shouldFailNextCapture else { return nil }
            samples.append(report)
            events.append(onEvent)
            return { stops += 1 }
        })

        meter.start { levels.append($0) }
        let firstSample = try #require(samples.first)
        let firstEvent = try #require(events.first)
        firstSample(0.6)
        for _ in 0..<100 where levels.last != 0.6 { await Task.yield() }
        #expect(levels == [nil, 0, 0.6])

        // Interruption drops availability without tearing down the observer until restart,
        // and a sample queued before interruption is ignored before recovery.
        firstSample(0.8)
        firstEvent(.interrupted)
        for _ in 0..<100 { await Task.yield() }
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
        for _ in 0..<100 where levels.last != 0.4 { await Task.yield() }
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

        meter.stop()
        #expect(stops == 3)
    }
}
