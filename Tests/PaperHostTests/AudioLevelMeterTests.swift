import Testing
@testable import PaperHost

@Suite struct AudioLevelMeterTests {
    @Test func aPermissionReplyAndSamplesBelongToTheStartThatRequestedThem() async throws {
        var permissions: [@MainActor @Sendable (Bool) -> Void] = []
        var samples: [@Sendable (Double) -> Void] = []
        var levels: [Double?] = []
        var stops = 0
        let meter = AudioLevelMeter(permission: { permissions.append($0) }, capture: {
            samples.append($0)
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
}
