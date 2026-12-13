import PaperEngine
import PaperModel

#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

/// The module's state. A page runs one prototype on one thread, and every export is called
/// from that thread and never re-entered except through an import the export itself calls,
/// so this is the one place that holds mutable globals, and the only `nonisolated(unsafe)`.
enum Bridge {
    /// The prototype this page plays.
    nonisolated(unsafe) static var player: WebPlayer?
    /// The extensions the page handed over (`tango_extension`), for the next load.
    nonisolated(unsafe) static var extensions: [PaperExtension] = []
    /// Why the last load failed.
    nonisolated(unsafe) static var error = ""
    /// The length of what the last call that answers with an address answered.
    nonisolated(unsafe) static var resultLength = 0
    /// Bytes answered by calls other than `tango_tick` (whose frame the player keeps).
    nonisolated(unsafe) static let scratch = OutBuffer()

    /// Keeps `bytes` until the next answer and returns their address.
    static func answer(_ bytes: [UInt8]) -> UnsafeRawPointer? {
        scratch.set(bytes)
        resultLength = scratch.count
        return UnsafeRawPointer(scratch.pointer)
    }

    static func send(_ event: InputEvent) {
        player?.runtime.send(event)
    }

    static func data(_ pointer: UnsafeRawPointer?, _ length: Int32) -> Data {
        guard let pointer, length > 0 else { return Data() }
        return Data(bytes: pointer, count: Int(length))
    }

    /// UTF-8 the page wrote; anything that is not UTF-8 is repaired, not refused.
    static func string(_ pointer: UnsafeRawPointer?, _ length: Int32) -> String {
        guard let pointer, length > 0 else { return "" }
        return String(decoding: UnsafeRawBufferPointer(start: pointer, count: Int(length)), as: UTF8.self)
    }

    static func count(_ layer: ResolvedLayer) -> Int {
        layer.children.reduce(1) { $0 + count($1) }
    }
}
