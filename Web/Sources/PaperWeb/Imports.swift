import PaperEngine
import PaperModel

#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

// What the page gives the module: functions in the import object's `tango` namespace
// (`Web/player/src/wasm.ts`). Bytes cross as an address and a length in this module's
// memory; the page reads them before it returns and keeps nothing.

#if os(WASI)
/// Measures `text` as the page draws it, writing width and height (two f64) at `out`.
/// `maxWidth` is NaN for none. Answers 1 when it measured, 0 to leave it to the engine.
@_extern(wasm, module: "tango", name: "measure_text")
private func hostMeasureText(
    _ text: UnsafeRawPointer?, _ textLength: Int32, _ fontSize: Double, _ weight: Double,
    _ family: UnsafeRawPointer?, _ familyLength: Int32, _ italic: Int32, _ maxWidth: Double,
    _ out: UnsafeMutableRawPointer?
) -> Int32

/// A Network Request patch's request, as JSON (`WebPlayer.requestJSON`). The page answers
/// later with `tango_complete`.
@_extern(wasm, module: "tango", name: "request")
private func hostRequest(_ json: UnsafeRawPointer?, _ length: Int32)

/// What a WebSocket patch wants done, as JSON (`WebPlayer.socketJSON`). The page reports
/// back with `tango_socket_event`.
@_extern(wasm, module: "tango", name: "socket")
private func hostSocket(_ json: UnsafeRawPointer?, _ length: Int32)

/// A line for the page's console.
@_extern(wasm, module: "tango", name: "log")
private func hostLog(_ text: UnsafeRawPointer?, _ length: Int32)
#else
// Built for the Mac only to be type-checked: nothing calls these there.
private func hostMeasureText(
    _ text: UnsafeRawPointer?, _ textLength: Int32, _ fontSize: Double, _ weight: Double,
    _ family: UnsafeRawPointer?, _ familyLength: Int32, _ italic: Int32, _ maxWidth: Double,
    _ out: UnsafeMutableRawPointer?
) -> Int32 { 0 }
private func hostRequest(_ json: UnsafeRawPointer?, _ length: Int32) {}
private func hostSocket(_ json: UnsafeRawPointer?, _ length: Int32) {}
private func hostLog(_ text: UnsafeRawPointer?, _ length: Int32) {}
#endif

/// The page's side, called with Swift values.
enum Host {
    static func request(_ json: [UInt8]) {
        json.withUnsafeBytes { hostRequest($0.baseAddress, Int32(clamping: $0.count)) }
    }

    static func socket(_ json: [UInt8]) {
        json.withUnsafeBytes { hostSocket($0.baseAddress, Int32(clamping: $0.count)) }
    }

    static func log(_ text: String) {
        var text = text
        text.withUTF8 { hostLog(UnsafeRawPointer($0.baseAddress), Int32(clamping: $0.count)) }
    }

    static func measure(_ text: String, fontSize: Double, weight: Double, family: String, italic: Bool, maxWidth: Double?) -> Size2? {
        var text = text, family = family
        var out: (Double, Double) = (0, 0)
        let measured = text.withUTF8 { textBytes in
            family.withUTF8 { familyBytes in
                withUnsafeMutableBytes(of: &out) { out in
                    hostMeasureText(
                        UnsafeRawPointer(textBytes.baseAddress), Int32(clamping: textBytes.count), fontSize, weight,
                        UnsafeRawPointer(familyBytes.baseAddress), Int32(clamping: familyBytes.count), italic ? 1 : 0,
                        maxWidth ?? .nan, out.baseAddress
                    )
                }
            }
        }
        guard measured != 0, out.0.isFinite, out.1.isFinite else { return nil }
        return Size2(width: max(out.0, 0), height: max(out.1, 0))
    }
}

/// Text measured by the page, with the same line breaker it draws with
/// (`Web/player/src/text.ts`), so text takes the room it is drawn in.
struct PageTextMeasurer: TextMeasuring {
    func size(of text: String, fontSize: Double, weight: Double, family: String, italic: Bool, maxWidth: Double?) -> Size2? {
        Host.measure(text, fontSize: fontSize, weight: weight, family: family, italic: italic, maxWidth: maxWidth)
    }
}
