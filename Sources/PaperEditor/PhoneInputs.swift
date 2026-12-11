import CoreGraphics
import PaperEngine
import PaperLink
import PaperModel

/// What paired phones are holding down in the Mac's prototypes: their fingers and keys,
/// by phone and prototype, so each can be let go of when that phone leaves or the Mac
/// stops sending that prototype, and only that.
///
/// A phone's fingers are given ids of their own (`finger(_:phone:)`): the Mac's mouse is
/// finger 0 and 1, and touches mirrored from another Viewer keep their own ids, so
/// neither ends a phone's touch nor the phone one of theirs.
struct PhoneInputs {
    struct Holder: Hashable {
        var phone: Int
        var prototype: String
    }

    struct Held: Equatable {
        var fingers: Set<Int> = []
        var keys: Set<String> = []
        var isEmpty: Bool { fingers.isEmpty && keys.isEmpty }
    }

    private(set) var held: [Holder: Held] = [:]

    /// Ids from here up are a phone's fingers, `fingerBase` to a phone.
    static let fingerBase = 1000
    /// The largest screen a phone may say it has, in points, and the farthest a point
    /// may be from it: anything past these is not a phone.
    static let largestScreen = 100_000.0
    static let farthestPoint = 1_000_000.0
    /// Caps on keys a paired phone can hold at once, and key/text UTF-8 byte lengths.
    static let maxHeldKeys = 64
    static let maxKeyBytes = 64
    static let maxTextBytes = 4096

    /// The id a phone's finger has on the Mac.
    static func finger(_ id: Int, phone: Int) -> Int {
        fingerBase * (phone + 1) + id
    }

    /// Whether `id` is a finger of a phone, rather than of the mouse or another Viewer.
    static func isPhoneFinger(_ id: Int) -> Bool { id >= fingerBase }

    /// The phone's screen, if it is one a phone could have.
    static func screen(_ input: LinkMessage.Input) -> CGSize? {
        let sides = [input.width, input.height]
        guard sides.allSatisfy({ $0.isFinite && $0 >= 1 && $0 <= largestScreen }) else { return nil }
        return CGSize(width: input.width, height: input.height)
    }

    /// The engine's event for what a phone sent, before its finger is given its Mac id;
    /// nil for one missing what it needs or out of any phone's range.
    static func event(_ input: LinkMessage.Input) -> InputEvent? {
        let point = input.x.flatMap { x in input.y.map { Point2(x: x, y: $0) } }
            .flatMap { abs($0.x) <= farthestPoint && abs($0.y) <= farthestPoint ? $0 : nil }
        let finger = input.id.flatMap { (0..<fingerBase).contains($0) ? $0 : nil }
        switch input.kind {
        case .touchBegan: guard let finger, let point else { return nil }; return .touchBegan(id: finger, point)
        case .touchChanged: guard let finger, let point else { return nil }; return .touchChanged(id: finger, point)
        case .touchEnded: guard let finger, let point else { return nil }; return .touchEnded(id: finger, point)
        case .touchCancelled: return finger.map { .touchCancelled(id: $0) }
        case .keyDown: return input.text.flatMap { $0.utf8.count <= maxKeyBytes ? .keyDown($0) : nil }
        case .keyUp: return input.text.flatMap { $0.utf8.count <= maxKeyBytes ? .keyUp($0) : nil }
        case .text: return input.text.flatMap { $0.utf8.count <= maxTextBytes ? .text($0) : nil }
        case .deleteBackward: return .deleteBackward
        case .submit: return .submit
        }
    }

    /// What `phone` sent, as the Mac plays it, and noted as held or let go. Nil for
    /// what cannot be played: malformed, or the end of something it does not hold.
    mutating func receive(_ input: LinkMessage.Input, from phone: Int) -> InputEvent? {
        guard let event = Self.event(input) else { return nil }
        let holder = Holder(phone: phone, prototype: input.prototype)
        var now = held[holder] ?? Held()
        defer { held[holder] = now.isEmpty ? nil : now }
        func mac(_ id: Int) -> Int { Self.finger(id, phone: phone) }
        switch event {
        case let .touchBegan(id, point):
            now.fingers.insert(id)
            return .touchBegan(id: mac(id), point)
        case let .touchChanged(id, point):
            guard now.fingers.contains(id) else { return nil }
            return .touchChanged(id: mac(id), point)
        case let .touchEnded(id, point):
            guard now.fingers.remove(id) != nil else { return nil }
            return .touchEnded(id: mac(id), point)
        case let .touchCancelled(id):
            guard now.fingers.remove(id) != nil else { return nil }
            return .touchCancelled(id: mac(id))
        case let .keyDown(key):
            // Held already (a key repeating) or past the held-key cap: it is not pressed again.
            guard now.keys.count < Self.maxHeldKeys, now.keys.insert(key).inserted else { return nil }
            return event
        case let .keyUp(key):
            guard now.keys.remove(key) != nil else { return nil }
            return event
        default:
            return event
        }
    }

    /// Lets go of what `phone` holds, or what anyone holds in `prototype`, or both: the
    /// events that do it, by prototype.
    mutating func release(phone: Int? = nil, prototype: String? = nil) -> [(prototype: String, event: InputEvent)] {
        var out: [(prototype: String, event: InputEvent)] = []
        let holders = held.keys
            .filter { (phone == nil || $0.phone == phone) && (prototype == nil || $0.prototype == prototype) }
            .sorted { ($0.phone, $0.prototype) < ($1.phone, $1.prototype) }
        for holder in holders {
            guard let what = held.removeValue(forKey: holder) else { continue }
            for id in what.fingers.sorted() {
                out.append((holder.prototype, .touchCancelled(id: Self.finger(id, phone: holder.phone))))
            }
            for key in what.keys.sorted() { out.append((holder.prototype, .keyUp(key))) }
        }
        return out
    }
}
