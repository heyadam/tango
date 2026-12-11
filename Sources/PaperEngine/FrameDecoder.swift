#if os(WASI)
import FoundationEssentials
import WASILibc
#else
import Foundation
#endif

/// Reads what `FrameEncoder` writes (`Web/FRAME_FORMAT.md`), as the web renderer does: for
/// tests and tools on this side. Like the renderer it keeps the string table from frame to
/// frame, so it must see every frame of one prototype in order, and starts the table again
/// when a frame says so.
public final class FrameDecoder {
    public enum Failure: Error, Equatable {
        case notAFrame
        case unknownVersion(UInt16)
        case truncated
        case unknownString(UInt32)
        case unknownValueType(UInt8)
    }

    public struct Frame: Equatable, Sendable {
        public var wantsFrame: Bool
        /// The table started again with this frame: its strings take indices from 1.
        public var resetsStrings: Bool = false
        public var width: Float
        public var height: Float
        /// The strings this frame added to the table, in order.
        public var newStrings: [String]
        /// Every layer, in pre-order, as the frame lists them.
        public var layers: [Layer]
    }

    public struct Layer: Equatable, Sendable {
        public var key: String
        public var name: String
        public var kind: UInt8
        public var flags: UInt8
        public var parts: UInt16
        public var childCount: UInt32
        public var x: Float, y: Float, width: Float, height: Float
        public var scale: Float, rotation: Float, opacity: Float, cornerRadius: Float
        public var fill: [Float], stroke: [Float]
        public var strokeWidth: Float
        public var shadow: [Float]
        public var shadowRadius: Float
        public var shadowOffset: [Float]
        public var backgroundBlur: Float
        public var text: Text?
        public var image: String?
        public var symbol: Symbol?
        public var video: Video?
        public var shader: Shader?
        public var scene: String?
        public var drawing: Drawing?
        public var custom: String?
    }

    public struct Text: Equatable, Sendable {
        public var text: String
        public var placeholder: String
        public var fontFamily: String
        public var fontSize: Float
        public var fontWeight: Float
        public var color: [Float]
        public var alignment: UInt8
        public var flags: UInt8
        /// A text field's inner padding; 0 for a text view.
        public var padding: Float = 0
    }

    public struct Symbol: Equatable, Sendable {
        public var name: String
        public var fontWeight: Float
    }

    public struct Video: Equatable, Sendable {
        public var name: String
        public var flags: UInt8
        public var volume: Float
        public var rate: Float
        public var time: Double
    }

    public struct Shader: Equatable, Sendable {
        public var source: String
        public var time: Double
        public var values: [(name: String, value: Value)]

        public static func == (a: Shader, b: Shader) -> Bool {
            a.source == b.source && a.time == b.time && a.values.map(\.name) == b.values.map(\.name)
                && a.values.map(\.value) == b.values.map(\.value)
        }
    }

    public struct Drawing: Equatable, Sendable {
        public var stamp: UInt32
        public var json: String
    }

    public enum Value: Equatable, Sendable {
        case number(Float)
        case bool(Bool)
        case text(String)
        case color([Float])
        case point([Float])
        case size([Float])
        case other(String)
    }

    private var strings: [String] = [""]

    public init() {}

    /// The whole table so far, index 0 the empty string.
    public var table: [String] { strings }

    public func decode(_ bytes: [UInt8]) throws -> Frame {
        var reader = Reader(bytes: bytes)
        guard try reader.u32() == FrameEncoder.magic else { throw Failure.notAFrame }
        let version = try reader.u16()
        guard version == FrameEncoder.version else { throw Failure.unknownVersion(version) }
        let flags = try reader.u16()
        let width = try reader.f32(), height = try reader.f32()
        let newCount = try reader.u32()
        var added: [String] = []
        for _ in 0..<newCount { added.append(try reader.string()) }
        let resets = flags & FrameEncoder.resetFlag != 0
        if resets { strings = [""] }
        strings += added
        let layerCount = try reader.u32()
        var layers: [Layer] = []
        layers.reserveCapacity(Int(min(layerCount, 100_000)))
        for _ in 0..<layerCount { layers.append(try layer(&reader)) }
        guard reader.offset == bytes.count else { throw Failure.truncated }
        return Frame(
            wantsFrame: flags & FrameEncoder.wantsFrameFlag != 0, resetsStrings: resets,
            width: width, height: height, newStrings: added, layers: layers
        )
    }

    private func interned(_ reader: inout Reader) throws -> String {
        let index = try reader.u32()
        // `Int(exactly:)`: where `Int` has 32 bits (WebAssembly) an index can exceed it.
        guard let position = Int(exactly: index), position < strings.count else { throw Failure.unknownString(index) }
        return strings[position]
    }

    private func layer(_ r: inout Reader) throws -> Layer {
        let key = try interned(&r), name = try interned(&r)
        let kind = try r.u8(), flags = try r.u8(), parts = try r.u16(), childCount = try r.u32()
        var layer = Layer(
            key: key, name: name, kind: kind, flags: flags, parts: parts, childCount: childCount,
            x: try r.f32(), y: try r.f32(), width: try r.f32(), height: try r.f32(),
            scale: try r.f32(), rotation: try r.f32(), opacity: try r.f32(), cornerRadius: try r.f32(),
            fill: try r.floats(4), stroke: try r.floats(4), strokeWidth: try r.f32(),
            shadow: try r.floats(4), shadowRadius: try r.f32(), shadowOffset: try r.floats(2),
            backgroundBlur: try r.f32()
        )
        if parts & 1 << 0 != 0 {
            layer.text = Text(
                text: try r.string(), placeholder: try r.string(), fontFamily: try interned(&r),
                fontSize: try r.f32(), fontWeight: try r.f32(), color: try r.floats(4),
                alignment: try r.u8(), flags: try r.u8(), padding: try r.f32()
            )
        }
        if parts & 1 << 1 != 0 { layer.image = try interned(&r) }
        if parts & 1 << 2 != 0 { layer.symbol = Symbol(name: try interned(&r), fontWeight: try r.f32()) }
        if parts & 1 << 3 != 0 {
            layer.video = Video(name: try interned(&r), flags: try r.u8(), volume: try r.f32(), rate: try r.f32(), time: try r.f64())
        }
        if parts & 1 << 4 != 0 {
            let source = try interned(&r), time = try r.f64()
            let count = try r.u16()
            var values: [(name: String, value: Value)] = []
            for _ in 0..<count {
                let name = try interned(&r)
                values.append((name, try value(&r)))
            }
            layer.shader = Shader(source: source, time: time, values: values)
        }
        if parts & 1 << 5 != 0 { layer.scene = try r.string() }
        if parts & 1 << 6 != 0 { layer.drawing = Drawing(stamp: try r.u32(), json: try r.string()) }
        if parts & 1 << 7 != 0 { layer.custom = try interned(&r) }
        return layer
    }

    private func value(_ r: inout Reader) throws -> Value {
        let type = try r.u8()
        switch type {
        case 0: return .number(try r.f32())
        case 1: return .bool(try r.u8() != 0)
        case 2: return .text(try r.string())
        case 3: return .color(try r.floats(4))
        case 4: return .point(try r.floats(2))
        case 5: return .size(try r.floats(2))
        case 6: return .other(try r.string())
        default: throw Failure.unknownValueType(type)
        }
    }

    private struct Reader {
        let bytes: [UInt8]
        var offset = 0

        mutating func take(_ count: Int) throws -> ArraySlice<UInt8> {
            guard count >= 0, count <= bytes.count - offset else { throw Failure.truncated }
            defer { offset += count }
            return bytes[offset..<offset + count]
        }

        mutating func u8() throws -> UInt8 { try take(1).first! }

        mutating func u16() throws -> UInt16 {
            let b = try take(2)
            return UInt16(b[b.startIndex]) | UInt16(b[b.startIndex + 1]) << 8
        }

        mutating func u32() throws -> UInt32 {
            let b = try take(4)
            var value: UInt32 = 0
            for (shift, byte) in b.enumerated() { value |= UInt32(byte) << (8 * shift) }
            return value
        }

        mutating func f32() throws -> Float { Float(bitPattern: try u32()) }

        mutating func f64() throws -> Double {
            let low = UInt64(try u32()), high = UInt64(try u32())
            return Double(bitPattern: low | high << 32)
        }

        mutating func floats(_ count: Int) throws -> [Float] {
            try (0..<count).map { _ in try f32() }
        }

        mutating func string() throws -> String {
            guard let length = Int(exactly: try u32()) else { throw Failure.truncated }
            return String(decoding: try take(length), as: UTF8.self)
        }
    }
}
