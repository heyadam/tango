import PaperEngine
import PaperModel

#if canImport(FoundationEssentials)
import FoundationEssentials
#else
import Foundation
#endif

/// One prototype running in a page: the runtime, the encoder that turns each frame into
/// bytes, and what `PrototypeHost` does around a runtime on a phone, written for a page.
/// The page performs requests, sockets, effects and the device; AI patches are answered
/// here, as a phone without Apple Intelligence answers them.
final class WebPlayer {
    let runtime: Runtime
    private let encoder = FrameEncoder()
    /// The last frame, kept in memory of its own so its address stays put until the next.
    let frame = OutBuffer()
    /// What patches asked the device to do, since the page last took them.
    private var effects: [DeviceEffect] = []

    /// What AI patches are told: nothing answers them in a browser.
    static let noAI = "AI patches do not run in a browser. Open this prototype in Tango or on an iPhone to use them."
    /// What Transcribe is told.
    static let noRecording = "Transcribe does not record in a browser."

    /// `registry`: the standard patches, with the extensions the page handed over
    /// (`tango_extension`), whose patches and drawn views run their scripts in QuickJS.
    init(document: Document, registry: PatchRegistry = .standard) {
        runtime = Runtime(document: document, registry: registry)
        runtime.requestHandler = { [unowned self] request in self.handle(request) }
        runtime.webSocketHandler = { request in Host.socket(Self.socketJSON(request)) }
        runtime.aiHandler = { [unowned self] request in self.handle(request) }
    }

    // MARK: Frames

    /// Moves on by `dt` and encodes the frame. Its bytes are in `frame`.
    func tick(dt: Double) {
        runtime.tick(dt: dt.isFinite ? max(dt, 0) : 0)
        effects += runtime.takeEffects()
        frame.set(encoder.encode(runtime.resolved, wantsFrame: runtime.needsAnotherFrame))
    }

    /// The effects asked for since the last call, as JSON:
    /// `[{"type":"haptic","style":…},{"type":"sound","name":…,"volume":…},{"type":"capturePhoto"}]`.
    func takeEffects() -> [UInt8] {
        defer { effects.removeAll() }
        var json = JSONOut()
        json.raw("[")
        for (index, effect) in effects.enumerated() {
            if index > 0 { json.raw(",") }
            switch effect {
            case let .haptic(style):
                json.raw("{\"type\":\"haptic\",\"style\":")
                json.string(style)
                json.raw("}")
            case let .sound(name, volume):
                json.raw("{\"type\":\"sound\",\"name\":")
                json.string(name)
                json.raw(",\"volume\":")
                json.number(volume)
                json.raw("}")
            case .capturePhoto:
                json.raw("{\"type\":\"capturePhoto\"}")
            }
        }
        json.raw("]")
        return json.bytes
    }

    /// The services the prototype asks for, one bit each in `DeviceCapability.allCases`'
    /// order: camera 1, microphone 2, location 4, clock 8, appearance 16, motion 32.
    var capabilityBits: Int32 {
        var bits: Int32 = 0
        for (index, capability) in DeviceCapability.allCases.enumerated() where runtime.capabilities.contains(capability) {
            bits |= 1 << Int32(index)
        }
        return bits
    }

    // MARK: Network

    /// A Network Request patch's request, as the phone's host treats it: a script's needs
    /// its extension and a service's needs the Mac's key, so both fail at once with the
    /// phone's words; Poly Haven is asked directly, only Poly Haven, and a listing the
    /// document carries answers first (the page has the assets: `listing` names it).
    private func handle(_ request: NetworkRequest) {
        var hosts: [String]? = nil
        var listing: String? = nil
        if request.origin == nil, request.service == PolyHaven.service {
            if let kind = PolyHaven.listingKind(of: request.url) { listing = PolyHaven.listingAsset(kind) }
            guard request.method == "GET", PolyHaven.isAllowed(URL(string: request.url)) else {
                return fail(request.id, "Only Poly Haven is asked for Poly Haven's assets.")
            }
            hosts = PolyHaven.hosts.sorted()
        } else if request.origin != nil {
            return fail(request.id, "The extension that asked is not installed.")
        } else if request.service != nil {
            return fail(request.id, "Unsplash photos are found only on the Mac, with its access key.")
        }
        Host.request(Self.requestJSON(request, hosts: hosts, listing: listing))
    }

    private func fail(_ id: UUID, _ words: String) {
        runtime.complete(id, with: NetworkResponse(status: 0, error: words))
    }

    /// `{"id","url","method","headers":{…},"body","timeout","hosts"?:[…],"listing"?}`.
    /// `body` is the request's text; `hosts`, when present, are the only hosts the request
    /// and its redirects may reach.
    static func requestJSON(_ request: NetworkRequest, hosts: [String]?, listing: String?) -> [UInt8] {
        var json = JSONOut()
        json.raw("{\"id\":")
        json.string(request.id.uuidString)
        json.raw(",\"url\":")
        json.string(request.url)
        json.raw(",\"method\":")
        json.string(request.method)
        json.raw(",\"headers\":")
        json.object(request.headers)
        json.raw(",\"body\":")
        json.string(request.body)
        json.raw(",\"timeout\":")
        json.number(request.timeout)
        if let hosts {
            json.raw(",\"hosts\":[")
            for (index, host) in hosts.enumerated() {
                if index > 0 { json.raw(",") }
                json.string(host)
            }
            json.raw("]")
        }
        if let listing {
            json.raw(",\"listing\":")
            json.string(listing)
        }
        json.raw("}")
        return json.bytes
    }

    /// `{"id","action":"connect","url","headers"}`, `{"id","action":"send","text"}` or
    /// `{"id","action":"close"}`.
    static func socketJSON(_ request: WebSocketRequest) -> [UInt8] {
        var json = JSONOut()
        json.raw("{\"id\":")
        json.string(request.id.uuidString)
        switch request.action {
        case let .connect(url, headers):
            json.raw(",\"action\":\"connect\",\"url\":")
            json.string(url)
            json.raw(",\"headers\":")
            json.object(headers)
        case let .send(text):
            json.raw(",\"action\":\"send\",\"text\":")
            json.string(text)
        case .close:
            json.raw(",\"action\":\"close\"")
        }
        json.raw("}")
        return json.bytes
    }

    // MARK: AI

    /// As a phone with no model to answer: a send fails, a recording fails as it starts,
    /// and nothing else needs an answer.
    private func handle(_ request: AIRequest) {
        switch request.phase {
        case .send where request.task != .transcription:
            runtime.update(ai: request.id, .failed(Self.noAI))
        case .startRecording where request.task == .transcription:
            runtime.update(ai: request.id, .failed(Self.noRecording))
        default:
            break
        }
    }
}

/// Bytes handed to the page: an address that stays put until the next `set`, and a length.
final class OutBuffer {
    private(set) var pointer: UnsafeMutableRawPointer
    private var capacity: Int
    private(set) var count = 0

    init() {
        capacity = 64 * 1024
        pointer = UnsafeMutableRawPointer.allocate(byteCount: capacity, alignment: 8)
    }

    deinit { pointer.deallocate() }

    func set(_ bytes: [UInt8]) {
        if bytes.count > capacity {
            pointer.deallocate()
            capacity = max(bytes.count, capacity * 2)
            pointer = UnsafeMutableRawPointer.allocate(byteCount: capacity, alignment: 8)
        }
        bytes.withUnsafeBytes { source in
            if let base = source.baseAddress { pointer.copyMemory(from: base, byteCount: source.count) }
        }
        count = bytes.count
    }

    func set(_ text: String) { set(Array(text.utf8)) }
}

/// JSON written by hand: the few shapes the page is sent.
struct JSONOut {
    var bytes: [UInt8] = []

    mutating func raw(_ text: StaticString) {
        text.withUTF8Buffer { bytes.append(contentsOf: $0) }
    }

    mutating func number(_ value: Double) {
        guard value.isFinite else { return bytes.append(UInt8(ascii: "0")) }
        bytes.append(contentsOf: value.description.utf8)
    }

    mutating func object(_ fields: [String: String]) {
        bytes.append(UInt8(ascii: "{"))
        for (index, key) in fields.keys.sorted().enumerated() {
            if index > 0 { bytes.append(UInt8(ascii: ",")) }
            string(key)
            bytes.append(UInt8(ascii: ":"))
            string(fields[key] ?? "")
        }
        bytes.append(UInt8(ascii: "}"))
    }

    mutating func string(_ text: String) {
        bytes.append(UInt8(ascii: "\""))
        for byte in text.utf8 {
            switch byte {
            case UInt8(ascii: "\""): bytes.append(contentsOf: [UInt8(ascii: "\\"), UInt8(ascii: "\"")])
            case UInt8(ascii: "\\"): bytes.append(contentsOf: [UInt8(ascii: "\\"), UInt8(ascii: "\\")])
            case UInt8(ascii: "\n"): bytes.append(contentsOf: [UInt8(ascii: "\\"), UInt8(ascii: "n")])
            case UInt8(ascii: "\r"): bytes.append(contentsOf: [UInt8(ascii: "\\"), UInt8(ascii: "r")])
            case UInt8(ascii: "\t"): bytes.append(contentsOf: [UInt8(ascii: "\\"), UInt8(ascii: "t")])
            case 0..<0x20:
                let digits: [UInt8] = Array("0123456789abcdef".utf8)
                bytes.append(contentsOf: Array("\\u00".utf8))
                bytes.append(digits[Int(byte >> 4)])
                bytes.append(digits[Int(byte & 0xF)])
            default: bytes.append(byte)
            }
        }
        bytes.append(UInt8(ascii: "\""))
    }
}
