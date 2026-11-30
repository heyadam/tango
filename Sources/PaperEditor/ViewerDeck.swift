import Foundation
import Observation
import PaperEngine
import PaperModel

/// One more prototype in the Viewer's window, beside the document's own: a store to run,
/// what to call it, and what can be done with it. Nothing here says what it is for; an
/// agent's variation is the first thing shown this way.
public struct ViewerSlot: Identifiable {
    /// What the button in a slot's caption does, such as applying a variation.
    public struct Action {
        public var title: String
        public var help: String
        public var isEnabled: () -> Bool
        public var run: () -> Void

        public init(title: String, help: String = "", isEnabled: @escaping () -> Bool = { true }, run: @escaping () -> Void) {
            self.title = title
            self.help = help
            self.isEnabled = isEnabled
            self.run = run
        }
    }

    public let id: String
    public var title: String
    /// The document it runs. The slot's Viewer follows its edits.
    public let store: DocumentStore
    /// Who put it there, so they can take theirs away together.
    public var owner: String?
    /// A line under way, such as what an agent is doing, or nil.
    public var status: () -> String?
    public var isWorking: () -> Bool
    public var action: Action?

    public init(
        id: String, title: String, store: DocumentStore, owner: String? = nil,
        status: @escaping () -> String? = { nil }, isWorking: @escaping () -> Bool = { false }, action: Action? = nil
    ) {
        self.id = id
        self.title = title
        self.store = store
        self.owner = owner
        self.status = status
        self.isWorking = isWorking
        self.action = action
    }
}

/// What a document's Viewer window shows beside the document's own prototype: a row of
/// slots that anything may add to, so the window grows and shrinks with them. The window
/// (`ViewerPanelController`) follows this; it holds no views itself.
@Observable
public final class ViewerDeck {
    /// The slots shown, in order, after the document's own prototype.
    public private(set) var slots: [ViewerSlot] = []
    /// Slots the person closed, which whoever added them can show again.
    @ObservationIgnored private var closed: [ViewerSlot] = []
    /// Carries the person's touches from one of the deck's Viewers to the others.
    @ObservationIgnored public let mirror = TouchMirror()

    public init() {}

    /// Adds a slot at the end, or puts it in place of the one with its id.
    public func add(_ slot: ViewerSlot) {
        closed.removeAll { $0.id == slot.id }
        if let index = slots.firstIndex(where: { $0.id == slot.id }) {
            slots[index] = slot
        } else {
            slots.append(slot)
        }
    }

    /// The person closed a slot: it can be shown again until its owner takes it away.
    public func close(id: String) {
        guard let index = slots.firstIndex(where: { $0.id == id }) else { return }
        closed.append(slots.remove(at: index))
    }

    /// Shows a closed slot again, where it was among its owner's. Returns whether the slot
    /// is showing now.
    @discardableResult
    public func show(id: String) -> Bool {
        if slots.contains(where: { $0.id == id }) { return true }
        guard let index = closed.firstIndex(where: { $0.id == id }) else { return false }
        slots.append(closed.remove(at: index))
        return true
    }

    public func isShowing(id: String) -> Bool { slots.contains { $0.id == id } }

    /// Whether a slot is there to show, open or closed.
    public func has(id: String) -> Bool { isShowing(id: id) || closed.contains { $0.id == id } }

    /// Takes away every slot an owner added, shown or closed.
    public func removeAll(owner: String) {
        slots.removeAll { $0.owner == owner }
        closed.removeAll { $0.owner == owner }
    }

    /// Takes away every slot that has an owner: what a new set of them replaces.
    public func removeOwned() {
        slots.removeAll { $0.owner != nil }
        closed.removeAll { $0.owner != nil }
    }
}

/// Mirrors the person's touches across the Viewers of one deck: what they do to one
/// prototype is done to the others, where it is drawn as ghost fingers, so several takes
/// can be tried side by side with one hand.
///
/// Each Viewer runs on its own display link, so the prototypes are in step by what they
/// are told, not frame for frame.
public final class TouchMirror {
    private struct Member { weak var viewer: ViewerView? }
    private var members: [Member] = []
    /// The Viewer whose touches the others are showing.
    private weak var source: ViewerView?

    /// The setting for whether touches are mirrored. On unless switched off.
    public static let key = "mirrorsTouches"
    public static var isOn: Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? true
    }

    public init() {}

    var viewers: [ViewerView] { members.compactMap(\.viewer) }

    func join(_ viewer: ViewerView) {
        members.removeAll { $0.viewer == nil || $0.viewer === viewer }
        members.append(Member(viewer: viewer))
        viewer.mirror = self
    }

    /// A Viewer left the deck: what it was holding down in the others is let go. That is
    /// when it broadcast last, or still holds something itself: a key held in it stays its
    /// own while the pointer moves over another. A Viewer that leaves holding nothing
    /// (a slot replaced while the person drags on another) takes nothing with it.
    func leave(_ viewer: ViewerView) {
        guard members.contains(where: { $0.viewer === viewer }) else { return }
        members.removeAll { $0.viewer == nil || $0.viewer === viewer }
        if viewer.mirror === self { viewer.mirror = nil }
        if source === viewer || viewer.holdsInput { letGo() }
    }

    /// Passes on what the person just did to `viewer`. With the setting off nothing is
    /// passed on, and anything the others still hold from before is let go.
    func broadcast(_ event: InputEvent, from viewer: ViewerView) {
        guard Self.isOn else {
            if source != nil { letGo() }
            return
        }
        let screen = viewer.host.screenSize
        source = viewer
        for peer in viewers where peer !== viewer {
            peer.receiveMirrored(event, onScreenOf: screen)
        }
    }

    /// Lifts every mirrored finger, pointer and pinch.
    func letGo() {
        source = nil
        for viewer in viewers { viewer.dropMirrored() }
    }
}
