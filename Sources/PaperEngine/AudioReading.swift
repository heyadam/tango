import PaperModel

/// A short interval of audio as patch values. Sample buffers stay in the host.
public struct AudioReading: Sendable, Hashable {
    public static let points = 32
    public let level, peak, low, mid, high, frequency: Double
    public let waveform: [Double]

    public init(level: Double = 0, peak: Double = 0, low: Double = 0, mid: Double = 0, high: Double = 0,
                frequency: Double = 0, waveform: [Double] = []) {
        self.level = level.clampedFinite(0...1)
        self.peak = peak.clampedFinite(0...1)
        self.low = low.clampedFinite(0...1)
        self.mid = mid.clampedFinite(0...1)
        self.high = high.clampedFinite(0...1)
        self.frequency = frequency.clampedFinite(0...20_000)
        self.waveform = waveform.prefix(Self.points).map { $0.clampedFinite(-1...1) }
    }

    static let ports = [
        PortSpec("level", "Level", .number), PortSpec("peak", "Peak", .number),
        PortSpec("low", "Low", .number), PortSpec("mid", "Mid", .number), PortSpec("high", "High", .number),
        PortSpec("frequency", "Frequency", .number), PortSpec("waveform", "Waveform", .array),
    ]

    private var values: [Value] {
        [.number(level), .number(peak), .number(low), .number(mid), .number(high), .number(frequency),
         .array(waveform.map(Value.number))]
    }

    /// Speak and Transcribe both end in these ports.
    func publish(in row: inout [Value]) {
        row.replaceSubrange(row.indices.suffix(Self.ports.count), with: values)
    }

    public func publishMicrophone(to runtime: Runtime) {
        for (port, value) in zip(Self.ports, values) { runtime.setDevice("microphone." + port.id, value) }
    }
}
