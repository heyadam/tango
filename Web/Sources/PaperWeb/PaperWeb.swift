import PaperEngine
import PaperModel

#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

// What the page calls. Everything crosses as bytes in this module's memory: the page asks
// for room with `tango_alloc`, writes, and passes the address and the length.

/// The prototype this page plays. One page, one prototype, one thread.
nonisolated(unsafe) private var runtime: Runtime?

/// Room for `length` bytes the page will write, to hand to one of the calls below.
@_expose(wasm, "tango_alloc")
@_cdecl("tango_alloc")
public func tangoAlloc(_ length: Int32) -> UnsafeMutableRawPointer? {
    UnsafeMutableRawPointer.allocate(byteCount: max(Int(length), 1), alignment: 8)
}

@_expose(wasm, "tango_free")
@_cdecl("tango_free")
public func tangoFree(_ pointer: UnsafeMutableRawPointer?) {
    pointer?.deallocate()
}

/// Starts a prototype from its `document.json`. Answers how many views its first frame
/// has, or -1 when the document could not be read.
@_expose(wasm, "tango_load")
@_cdecl("tango_load")
public func tangoLoad(_ pointer: UnsafeRawPointer?, _ length: Int32) -> Int32 {
    guard let pointer, length > 0 else { return -1 }
    let data = Data(bytes: pointer, count: Int(length))
    guard let document = try? Document.decode(from: data) else { return -1 }
    let started = Runtime(document: document)
    _ = started.tick(dt: 0)
    runtime = started
    return Int32(clamping: count(started.resolved))
}

/// Moves the prototype on by `dt` seconds. Answers 1 when it wants another frame.
@_expose(wasm, "tango_tick")
@_cdecl("tango_tick")
public func tangoTick(_ dt: Double) -> Int32 {
    guard let runtime else { return 0 }
    return runtime.tick(dt: dt) ? 1 : 0
}

private func count(_ layer: ResolvedLayer) -> Int {
    layer.children.reduce(1) { $0 + count($1) }
}

@main
enum PaperWebMain {
    static func main() {}
}
