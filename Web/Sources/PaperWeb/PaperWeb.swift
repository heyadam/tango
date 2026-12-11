import PaperEngine
import PaperModel
import PaperScriptQuickJS

#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

// What the page calls (`Web/player/src/wasm.ts`). Everything crosses as bytes in this
// module's memory: the page asks for room with `tango_alloc`, writes, and passes the
// address and the length. A call that answers with bytes returns their address and leaves
// their length for `tango_result_length`; the page reads them before its next call.
//
// Exports: alloc, free, catalog, extension, load, error, tick, result_length, effects, wants_frame,
// is_editing_text, uses_hover, capabilities, restart, touch, hover, key, text,
// delete_backward, submit, pinch_began, pinch_changed, pinch_ended, set_device_number,
// set_device_bool, set_device_text, device_event, complete, socket_event, video_duration,
// video_unplayable, fonts_changed. Imports (`tango` namespace): measure_text, request,
// socket, log (`Imports.swift`).

// MARK: Memory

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

/// The length of the bytes the last call that answers with an address answered.
@_expose(wasm, "tango_result_length")
@_cdecl("tango_result_length")
public func tangoResultLength() -> Int32 {
    Int32(clamping: Bridge.resultLength)
}

// MARK: Starting

/// Gives the engine one of its catalogs (`lucide`, `material-symbols`, `google-fonts`), as
/// JSON. Before `tango_load`: the engine reads each catalog once, when first used.
@_expose(wasm, "tango_catalog")
@_cdecl("tango_catalog")
public func tangoCatalog(_ name: UnsafeRawPointer?, _ nameLength: Int32, _ data: UnsafeRawPointer?, _ dataLength: Int32) {
    Catalogs.provide(Bridge.string(name, nameLength), data: Bridge.data(data, dataLength))
}

/// An extension the prototype uses, as its files: a JSON object of each file's path in the
/// extension (`extension.json`, `patches/count.js`…) to its bytes in base64. Before
/// `tango_load`. Answers 1, or 0 when it is not an extension (`tango_error` says why).
@_expose(wasm, "tango_extension")
@_cdecl("tango_extension")
public func tangoExtension(_ pointer: UnsafeRawPointer?, _ length: Int32) -> Int32 {
    do {
        let encoded = try JSONDecoder().decode([String: String].self, from: Bridge.data(pointer, length))
        var files: [String: Data] = [:]
        for (path, base64) in encoded {
            guard let data = Data(base64Encoded: base64) else { throw ExtensionProblem("\(path) is not base64.") }
            files[path] = data
        }
        let package = try PaperExtension(files: files)
        Bridge.extensions.removeAll { $0.id == package.id }
        Bridge.extensions.append(package)
        return 1
    } catch {
        Bridge.error = "The extension could not be read: \(error)"
        Host.log(Bridge.error)
        return 0
    }
}

/// Starts a prototype from its `document.json` and runs its first frame (no time passes).
/// Answers how many views that frame has, or -1 when the document could not be read: then
/// `tango_error` says why.
@_expose(wasm, "tango_load")
@_cdecl("tango_load")
public func tangoLoad(_ pointer: UnsafeRawPointer?, _ length: Int32) -> Int32 {
    let data = Bridge.data(pointer, length)
    let document: Document
    do {
        document = try Document.decode(from: data)
    } catch {
        Bridge.error = "The prototype could not be read: \(error)"
        Host.log(Bridge.error)
        return -1
    }
    TextMeasurer.use(PageTextMeasurer())
    // Scripts run in QuickJS, inside this module (`Web/Sources/PaperScriptQuickJS`). Before
    // the runtime is made: making it compiles the document, which runs its scripts.
    if !(ScriptEngines.current is QuickJSEngine) { QuickJSEngine.install() }
    let player = WebPlayer(document: document, registry: PatchRegistry.standard.adding(ExtensionSet(Bridge.extensions)))
    Bridge.player = player
    Bridge.error = ""
    player.runtime.tick(dt: 0)
    return Int32(clamping: Bridge.count(player.runtime.resolved))
}

/// Why the last load failed, as UTF-8 (length: `tango_result_length`).
@_expose(wasm, "tango_error")
@_cdecl("tango_error")
public func tangoError() -> UnsafeRawPointer? {
    Bridge.answer(Array(Bridge.error.utf8))
}

/// Starts the prototype over, as the Viewer's Restart does.
@_expose(wasm, "tango_restart")
@_cdecl("tango_restart")
public func tangoRestart() {
    Bridge.player?.runtime.restart()
}

// MARK: Frames

/// Moves the prototype on by `dt` seconds and answers the frame (`Web/FRAME_FORMAT.md`):
/// its address, valid until the next tick, and its length in `tango_result_length`. The
/// frame's flags say whether it wants another.
@_expose(wasm, "tango_tick")
@_cdecl("tango_tick")
public func tangoTick(_ dt: Double) -> UnsafeRawPointer? {
    guard let player = Bridge.player else {
        Bridge.resultLength = 0
        return nil
    }
    player.tick(dt: dt)
    Bridge.resultLength = player.frame.count
    return UnsafeRawPointer(player.frame.pointer)
}

/// What patches asked the device to do since the last call, as JSON (`WebPlayer.takeEffects`).
@_expose(wasm, "tango_effects")
@_cdecl("tango_effects")
public func tangoEffects() -> UnsafeRawPointer? {
    Bridge.answer(Bridge.player?.takeEffects() ?? Array("[]".utf8))
}

/// 1 when the prototype wants another frame: something moves, or an answer arrived.
@_expose(wasm, "tango_wants_frame")
@_cdecl("tango_wants_frame")
public func tangoWantsFrame() -> Int32 {
    Bridge.player?.runtime.needsAnotherFrame == true ? 1 : 0
}

@_expose(wasm, "tango_is_editing_text")
@_cdecl("tango_is_editing_text")
public func tangoIsEditingText() -> Int32 {
    Bridge.player?.runtime.isEditingText == true ? 1 : 0
}

/// 1 when a view reacts to a pointer over it: the page sends hovers only then.
@_expose(wasm, "tango_uses_hover")
@_cdecl("tango_uses_hover")
public func tangoUsesHover() -> Int32 {
    Bridge.player?.runtime.usesHover == true ? 1 : 0
}

/// The services the prototype asks for, as bits (`WebPlayer.capabilityBits`).
@_expose(wasm, "tango_capabilities")
@_cdecl("tango_capabilities")
public func tangoCapabilities() -> Int32 {
    Bridge.player?.capabilityBits ?? 0
}

// MARK: Input

/// A finger: phase 0 began, 1 moved, 2 ended, 3 cancelled. Points are in the screen's points.
@_expose(wasm, "tango_touch")
@_cdecl("tango_touch")
public func tangoTouch(_ phase: Int32, _ id: Int32, _ x: Double, _ y: Double) {
    let point = Point2(x: x, y: y), id = Int(id)
    switch phase {
    case 0: Bridge.send(.touchBegan(id: id, point))
    case 1: Bridge.send(.touchChanged(id: id, point))
    case 2: Bridge.send(.touchEnded(id: id, point))
    default: Bridge.send(.touchCancelled(id: id))
    }
}

/// The pointer over the screen without pressing; `present` 0 once it left.
@_expose(wasm, "tango_hover")
@_cdecl("tango_hover")
public func tangoHover(_ present: Int32, _ x: Double, _ y: Double) {
    Bridge.send(.hover(present != 0 ? Point2(x: x, y: y) : nil))
}

/// A key for Keyboard patches, by the name `keyName` gives it (`Web/player/src/keys.ts`).
@_expose(wasm, "tango_key")
@_cdecl("tango_key")
public func tangoKey(_ down: Int32, _ name: UnsafeRawPointer?, _ length: Int32) {
    let key = Bridge.string(name, length)
    Bridge.send(down != 0 ? .keyDown(key) : .keyUp(key))
}

/// Characters typed into the text field being edited.
@_expose(wasm, "tango_text")
@_cdecl("tango_text")
public func tangoText(_ text: UnsafeRawPointer?, _ length: Int32) {
    Bridge.send(.text(Bridge.string(text, length)))
}

@_expose(wasm, "tango_delete_backward")
@_cdecl("tango_delete_backward")
public func tangoDeleteBackward() {
    Bridge.send(.deleteBackward)
}

@_expose(wasm, "tango_submit")
@_cdecl("tango_submit")
public func tangoSubmit() {
    Bridge.send(.submit)
}

@_expose(wasm, "tango_pinch_began")
@_cdecl("tango_pinch_began")
public func tangoPinchBegan(_ x: Double, _ y: Double) {
    Bridge.send(.pinchBegan(Point2(x: x, y: y)))
}

/// Scale since the pinch began, and rotation in degrees, clockwise.
@_expose(wasm, "tango_pinch_changed")
@_cdecl("tango_pinch_changed")
public func tangoPinchChanged(_ scale: Double, _ rotation: Double) {
    Bridge.send(.pinchChanged(scale: scale, rotation: rotation))
}

@_expose(wasm, "tango_pinch_ended")
@_cdecl("tango_pinch_ended")
public func tangoPinchEnded() {
    Bridge.send(.pinchEnded)
}

// MARK: The device

@_expose(wasm, "tango_set_device_number")
@_cdecl("tango_set_device_number")
public func tangoSetDeviceNumber(_ key: UnsafeRawPointer?, _ keyLength: Int32, _ value: Double) {
    Bridge.player?.runtime.setDevice(Bridge.string(key, keyLength), .number(value.isFinite ? value : 0))
}

@_expose(wasm, "tango_set_device_bool")
@_cdecl("tango_set_device_bool")
public func tangoSetDeviceBool(_ key: UnsafeRawPointer?, _ keyLength: Int32, _ value: Int32) {
    Bridge.player?.runtime.setDevice(Bridge.string(key, keyLength), .bool(value != 0))
}

@_expose(wasm, "tango_set_device_text")
@_cdecl("tango_set_device_text")
public func tangoSetDeviceText(_ key: UnsafeRawPointer?, _ keyLength: Int32, _ text: UnsafeRawPointer?, _ textLength: Int32) {
    Bridge.player?.runtime.setDevice(Bridge.string(key, keyLength), .text(Bridge.string(text, textLength)))
}

/// Something that happened on the device, such as `camera.captured`.
@_expose(wasm, "tango_device_event")
@_cdecl("tango_device_event")
public func tangoDeviceEvent(_ key: UnsafeRawPointer?, _ keyLength: Int32) {
    Bridge.player?.runtime.deviceEvent(Bridge.string(key, keyLength))
}

// MARK: Answers

/// The answer to a request the page was handed (`request`): its id, status, headers as a
/// JSON object of strings (names lowercased), the body, and, when it got no answer at all
/// (`hasError` 1), why.
@_expose(wasm, "tango_complete")
@_cdecl("tango_complete")
public func tangoComplete(
    _ id: UnsafeRawPointer?, _ idLength: Int32, _ status: Int32,
    _ headers: UnsafeRawPointer?, _ headersLength: Int32,
    _ body: UnsafeRawPointer?, _ bodyLength: Int32,
    _ hasError: Int32, _ error: UnsafeRawPointer?, _ errorLength: Int32
) {
    guard let player = Bridge.player, let id = UUID(uuidString: Bridge.string(id, idLength)) else { return }
    let named = (try? JSONDecoder().decode([String: String].self, from: Bridge.data(headers, headersLength))) ?? [:]
    let response = NetworkResponse(
        status: Int(status), body: Bridge.data(body, bodyLength),
        error: hasError != 0 ? Bridge.string(error, errorLength) : nil, headers: named
    )
    player.runtime.complete(id, with: response)
}

/// What happened to a socket: 0 connected, 1 a message (`text`), 2 closed, 3 failed (`text` why).
@_expose(wasm, "tango_socket_event")
@_cdecl("tango_socket_event")
public func tangoSocketEvent(_ id: UnsafeRawPointer?, _ idLength: Int32, _ kind: Int32, _ text: UnsafeRawPointer?, _ textLength: Int32) {
    guard let player = Bridge.player, let id = UUID(uuidString: Bridge.string(id, idLength)) else { return }
    let event: WebSocketEvent = switch kind {
    case 0: .connected
    case 1: .message(Bridge.string(text, textLength))
    case 2: .closed
    default: .failed(Bridge.string(text, textLength))
    }
    player.runtime.update(webSocket: id, event)
}

/// How long the video a `video` value names is, once the page's element knows.
@_expose(wasm, "tango_video_duration")
@_cdecl("tango_video_duration")
public func tangoVideoDuration(_ name: UnsafeRawPointer?, _ length: Int32, _ seconds: Double) {
    Bridge.player?.runtime.setVideoDuration(seconds, for: Bridge.string(name, length))
}

@_expose(wasm, "tango_video_unplayable")
@_cdecl("tango_video_unplayable")
public func tangoVideoUnplayable(_ name: UnsafeRawPointer?, _ length: Int32) {
    Bridge.player?.runtime.setVideoUnplayable(Bridge.string(name, length))
}

/// A font the page loaded is ready: text is measured again and the next frame laid out anew.
@_expose(wasm, "tango_fonts_changed")
@_cdecl("tango_fonts_changed")
public func tangoFontsChanged() {
    FontBook.fontsChanged()
    Bridge.player?.runtime.setNeedsFrame()
}

@main
enum PaperWebMain {
    static func main() {}
}
