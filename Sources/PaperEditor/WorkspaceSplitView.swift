import AppKit
import SwiftUI

/// One pane of a `WorkspaceSplitView`: SwiftUI content in a native split view item.
struct WorkspacePane {
    /// Names the pane in the widths kept between launches; stable for the pane's life.
    let id: String
    var minWidth: CGFloat
    var maxWidth: CGFloat? = nil
    /// The width it first opens at, before the person has given it one.
    var idealWidth: CGFloat
    /// How firmly it keeps its width when the window resizes: the pane with the lowest takes
    /// the change (the graph, the chat), the panes on the side keep what they were given.
    var holdingPriority: NSLayoutConstraint.Priority
    /// Whether it is open. A pane that can be closed collapses instead of leaving, so the
    /// panes beside it never jump.
    var isShown: Bool = true
    /// Called when the person drags the pane closed or open, so the state that shows it follows.
    var setShown: ((Bool) -> Void)? = nil
    var content: AnyView
}

/// The workspace's panes side by side in one `NSSplitViewController` (`docs/editor-and-assistant.md`):
/// native dividers, minimum and maximum widths, which pane takes a window resize, collapsing,
/// and widths kept between launches. SwiftUI's `HSplitView` has none of the last three, and the
/// window's `.inspector` column is a second split that knows nothing of this one, so the
/// workspace keeps every pane here instead. The set and order of panes never change for one
/// instance; panes open and close by collapsing.
struct WorkspaceSplitView: NSViewControllerRepresentable {
    /// Where the panes' widths are kept, one name per arrangement.
    let name: String
    let panes: [WorkspacePane]
    /// Whether panes slide closed (off with Reduce Motion).
    let animates: Bool
    /// Published into every pane, which SwiftUI does not carry into a hosting controller:
    /// the menus read them.
    let store: DocumentStore
    let chats: AssistantChats
    /// The scene's, handed into every pane as `sceneOpenSettings`: a hosting controller's own
    /// does not reach the scene's Settings, so the composer's "Add a Key in Settings…" did nothing.
    @Environment(\.openSettings) private var openSettings
    @Environment(\.isStillCapture) private var isStillCapture

    func makeNSViewController(context: Context) -> WorkspaceSplitController {
        WorkspaceSplitController(name: name)
    }

    func updateNSViewController(_ controller: WorkspaceSplitController, context: Context) {
        controller.update(panes.map { pane in
            var pane = pane
            pane.content = AnyView(
                pane.content
                    .focusedSceneValue(\.documentStore, store)
                    .focusedSceneValue(\.assistantChats, chats)
                    .environment(\.sceneOpenSettings, openSettings)
                    .environment(\.isStillCapture, isStillCapture)
            )
            return pane
        }, animated: animates)
    }
}

extension EnvironmentValues {
    /// The scene's Settings action, for content in a `WorkspaceSplitView` pane, whose own
    /// `openSettings` comes from its hosting controller rather than the scene.
    @Entry var sceneOpenSettings: OpenSettingsAction? = nil
}

final class WorkspaceSplitController: NSSplitViewController {
    private let name: String
    private var panes: [WorkspacePane] = []
    private var hosts: [NSHostingController<AnyView>] = []
    /// Widths the person gave each pane, kept between launches.
    private var widths: [String: CGFloat]
    /// While the controller itself opens or closes panes, a change of collapse is not the person's.
    private var applying = false
    private var hasLaidOut = false
    /// One width per pane after the first, which the panes keep: above the split view's own
    /// holding priorities (the split view's `setPosition` loses to those beside a pane with a
    /// higher one, so a drag moved the wrong edge), below a window resize, which the first
    /// pane, never kept, takes. A collapsed pane's is off.
    private var keeps: [NSLayoutConstraint?] = []
    private static let keepPriority = NSLayoutConstraint.Priority(490)

    private let defaults: UserDefaults
    private var defaultsKey: String { "WorkspaceSplit.\(name)" }

    init(name: String, defaults: UserDefaults = .standard) {
        self.name = name
        self.defaults = defaults
        widths = Self.storedWidths(in: defaults, key: "WorkspaceSplit.\(name)")
        super.init(nibName: nil, bundle: nil)
    }

    private static func storedWidths(in defaults: UserDefaults, key: String) -> [String: CGFloat] {
        // A width that is not finite and positive (a hand-edited file) is dropped: the pane's
        // ideal width applies instead.
        ((defaults.dictionary(forKey: key) as? [String: Double]) ?? [:])
            .filter { $0.value.isFinite && $0.value > 0 }
            .mapValues { CGFloat($0) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Runs a divider's drag itself, by the kept widths of the two panes beside it: the split
    /// view's own drag never started beside the graph, whose mouse handling took the press, and
    /// resizes the panes with the lowest holding priority rather than the two beside it. A press
    /// on one of this split's dividers, the drag that follows and its release are taken here and
    /// go nowhere else.
    private var mouseMonitor: Any?
    private struct Drag {
        let left: Int, right: Int
        let leftWidth: CGFloat, rightWidth: CGFloat
        /// The kept widths of panes the window had squeezed, as they were before the drag held
        /// them where they are: they come back when it ends, but for the two panes it resized.
        let squeezed: [Int: CGFloat]
        var startX: CGFloat = 0
        var moved = false
        /// The drag closed a pane: the rest of it is used up and changes nothing.
        var closed = false
    }
    private var drag: Drag?

    override func viewDidAppear() {
        super.viewDidAppear()
        guard mouseMonitor == nil else { return }
        mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self] event in
            guard let self else { return event }
            let usedUp = MainActor.assumeIsolated { self.mouse(event) }
            return usedUp ? nil : event
        }
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
        mouseMonitor = nil
        // A drag the workspace leaves mid-way ends here: its release will not be seen, and a
        // drag left open would take the next plain drag in this workspace.
        endDrag()
    }

    /// Whether the event was a divider's and is used up.
    func mouse(_ event: NSEvent) -> Bool {
        switch event.type {
        case .leftMouseDown:
            guard let window = view.window, event.window === window, window.attachedSheet == nil,
                  isOnSplit(event.locationInWindow, in: window),
                  let (left, right) = divider(at: event.locationInWindow) else { return false }
            // The rest of a double-click on a divider is used up too, or it reaches the pane
            // under the pointer (a double-click on the graph opens the Patch Library).
            guard event.clickCount == 1 else { return true }
            beginDrag(left, right)
            drag?.startX = splitView.convert(event.locationInWindow, from: nil).x
            return true
        case .leftMouseDragged:
            guard let drag else { return false }
            dragged(by: splitView.convert(event.locationInWindow, from: nil).x - drag.startX)
            return true
        case .leftMouseUp:
            guard drag != nil else { return false }
            endDrag()
            return true
        default:
            return false
        }
    }

    /// Whether the point is this split's own, not something drawn over it (a HUD, the toolbar).
    private func isOnSplit(_ location: NSPoint, in window: NSWindow) -> Bool {
        guard let frame = window.contentView?.superview else { return false }
        return frame.hitTest(location)?.isDescendant(of: splitView) == true
    }

    /// Starts a drag of the edge between two open panes. A pane the window is too narrow to give
    /// its kept width keeps the width it has, so the drag moves only the two panes beside it.
    func beginDrag(_ left: Int, _ right: Int) {
        let views = splitView.arrangedSubviews
        var squeezed: [Int: CGFloat] = [:]
        for index in splitViewItems.indices where index > 0 && !splitViewItems[index].isCollapsed {
            let width = views[index].frame.width
            if let keep = keeps[index], abs(keep.constant - width) > 0.5 {
                squeezed[index] = keep.constant
                keep.constant = width
            }
        }
        drag = Drag(left: left, right: right, leftWidth: views[left].frame.width,
                    rightWidth: views[right].frame.width, squeezed: squeezed)
    }

    /// Moves the dragged edge `dx` from where it started, as far as both panes' limits allow. A
    /// pane that can close and is dragged under half its minimum closes, as a native split's does.
    func dragged(by dx: CGFloat) {
        guard var drag, !drag.closed else { return }
        let l = panes[drag.left], r = panes[drag.right]
        for (index, pane, width) in [(drag.right, r, drag.rightWidth - dx), (drag.left, l, drag.leftWidth + dx)]
        where index > 0 && width < pane.minWidth / 2 {
            guard let setShown = pane.setShown else { continue }
            // The pane beside it goes back to the width it had when the drag began.
            if drag.left > 0 { keeps[drag.left]?.constant = drag.leftWidth }
            keeps[drag.right]?.constant = drag.rightWidth
            drag.closed = true
            self.drag = drag
            setShown(false)
            return
        }
        let lower = max(l.minWidth - drag.leftWidth, drag.rightWidth - (r.maxWidth ?? .greatestFiniteMagnitude))
        let upper = min((l.maxWidth ?? .greatestFiniteMagnitude) - drag.leftWidth, drag.rightWidth - r.minWidth)
        guard lower <= upper else { return }
        let dx = min(max(dx, lower), upper)
        // The first pane has no kept width: it takes what the other pane gives up.
        if drag.left > 0 { keeps[drag.left]?.constant = drag.leftWidth + dx }
        keeps[drag.right]?.constant = drag.rightWidth - dx
        drag.moved = drag.moved || dx != 0
        self.drag = drag
        splitView.layoutSubtreeIfNeeded()
    }

    /// Ends a drag and keeps the widths it gave the two panes, merged into what is kept, so
    /// another window's widths are not written over with this one's. Squeezed panes it held get
    /// their kept widths back, so a wider window gives them room again; the two it resized keep
    /// their new ones.
    func endDrag() {
        guard let drag else { return }
        self.drag = nil
        let resized = drag.moved && !drag.closed
        for (index, width) in drag.squeezed where !resized || (index != drag.left && index != drag.right) {
            keeps[index]?.constant = width
        }
        guard resized else { return }
        var stored = Self.storedWidths(in: defaults, key: defaultsKey)
        for index in [drag.left, drag.right] where index > 0 {
            let width = splitView.arrangedSubviews[index].frame.width.rounded()
            widths[panes[index].id] = width
            stored[panes[index].id] = width
        }
        defaults.set(stored.mapValues { Double($0) }, forKey: defaultsKey)
    }

    /// The open panes either side of the divider under the pointer: a collapsed pane between
    /// them has no divider of its own.
    func divider(at location: NSPoint) -> (Int, Int)? {
        let point = splitView.convert(location, from: nil)
        guard splitView.bounds.contains(point) else { return nil }
        let views = splitView.arrangedSubviews
        let open = splitViewItems.indices.filter { !splitViewItems[$0].isCollapsed && $0 < views.count }
        for (left, right) in zip(open, open.dropFirst()) {
            let edge = views[left].frame.maxX, next = views[right].frame.minX
            // A few points either side, no more: the panes' own edges (a scroller, the
            // prototype) are under the rest.
            if point.x >= edge - 3 && point.x <= max(next, edge) + 3 { return (left, right) }
        }
        return nil
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        splitView.isVertical = true
        splitView.dividerStyle = .thin
    }

    func update(_ newPanes: [WorkspacePane], animated: Bool) {
        if hosts.isEmpty {
            build(newPanes)
            return
        }
        // The items, hosts and kept widths are matched to the panes by position.
        precondition(newPanes.map(\.id) == panes.map(\.id), "A workspace split's panes never change")
        panes = newPanes
        for (index, pane) in newPanes.enumerated() {
            hosts[index].rootView = pane.content
            let item = splitViewItems[index]
            configure(item, for: pane)
            guard item.isCollapsed == pane.isShown else { continue }
            setCollapsed(!pane.isShown, at: index, animated: animated)
        }
    }

    private func build(_ newPanes: [WorkspacePane]) {
        panes = newPanes
        applying = true
        defer { applying = false }
        for (index, pane) in newPanes.enumerated() {
            let host = NSHostingController(rootView: pane.content)
            // The item's minimum and maximum widths and the kept width size the pane; the
            // content's own would fight the divider.
            host.sizingOptions = []
            let item = NSSplitViewItem(viewController: host)
            configure(item, for: pane)
            item.isCollapsed = !pane.isShown
            hosts.append(host)
            addSplitViewItem(item)
            if index == 0 {
                keeps.append(nil)
            } else {
                let keep = host.view.widthAnchor.constraint(equalToConstant: width(of: index))
                keep.priority = Self.keepPriority
                keep.isActive = pane.isShown
                keeps.append(keep)
            }
        }
    }

    private func configure(_ item: NSSplitViewItem, for pane: WorkspacePane) {
        item.minimumThickness = pane.minWidth
        item.maximumThickness = pane.maxWidth ?? NSSplitViewItem.unspecifiedDimension
        item.holdingPriority = pane.holdingPriority
        item.canCollapse = pane.setShown != nil
        item.canCollapseFromWindowResize = false
    }

    private func setCollapsed(_ collapsed: Bool, at index: Int, animated: Bool) {
        applying = true
        defer { applying = false }
        let item = splitViewItems[index]
        if collapsed {
            keeps[index]?.isActive = false
            if animated {
                item.animator().isCollapsed = true
            } else {
                item.isCollapsed = true
            }
        } else {
            // Opened at the width it was given, not what the split view's last layout left it.
            keeps[index]?.constant = width(of: index)
            keeps[index]?.isActive = true
            item.isCollapsed = false
            splitView.layoutSubtreeIfNeeded()
        }
    }

    /// When the split view collapses or opens a pane itself, the state that shows it follows.
    private func followCollapse() {
        for (index, item) in splitViewItems.enumerated() where index < panes.count {
            let pane = panes[index]
            guard pane.isShown == item.isCollapsed, let setShown = pane.setShown else { continue }
            panes[index].isShown = !item.isCollapsed
            keeps[index]?.isActive = !item.isCollapsed
            // After this layout pass: the state's change updates the panes again.
            let shown = !item.isCollapsed
            DispatchQueue.main.async { setShown(shown) }
        }
    }

    private func width(of index: Int) -> CGFloat {
        let pane = panes[index]
        let wanted = widths[pane.id] ?? pane.idealWidth
        return min(max(wanted, pane.minWidth), pane.maxWidth ?? .greatestFiniteMagnitude)
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        if !hasLaidOut, splitView.bounds.width > 0 { hasLaidOut = true }
    }

    override func splitViewDidResizeSubviews(_ notification: Notification) {
        super.splitViewDidResizeSubviews(notification)
        guard hasLaidOut, !applying else { return }
        followCollapse()
    }
}
