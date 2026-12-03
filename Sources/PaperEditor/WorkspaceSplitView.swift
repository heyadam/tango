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
            )
            return pane
        }, animated: animates)
    }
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

    private var defaultsKey: String { "WorkspaceSplit.\(name)" }

    init(name: String) {
        self.name = name
        widths = (UserDefaults.standard.dictionary(forKey: "WorkspaceSplit.\(name)") as? [String: Double])?
            .mapValues { CGFloat($0) } ?? [:]
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Runs a divider's drag itself, by the kept widths of the two panes beside it: the split
    /// view's own drag never started beside the graph, whose mouse handling took the press, and
    /// resizes the panes with the lowest holding priority rather than the two beside it. A press
    /// on one of this split's dividers, the drag that follows and its release are taken here and
    /// go nowhere else.
    private var mouseMonitor: Any?
    private var drag: (left: Int, right: Int, leftWidth: CGFloat, rightWidth: CGFloat, startX: CGFloat)?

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
    }

    /// Whether the event was a divider's and is used up.
    private func mouse(_ event: NSEvent) -> Bool {
        switch event.type {
        case .leftMouseDown:
            guard event.window === view.window, event.clickCount == 1,
                  let (left, right) = divider(at: event.locationInWindow) else { return false }
            let views = splitView.arrangedSubviews
            drag = (left, right, views[left].frame.width, views[right].frame.width,
                    splitView.convert(event.locationInWindow, from: nil).x)
            return true
        case .leftMouseDragged:
            guard let drag else { return false }
            let dx = splitView.convert(event.locationInWindow, from: nil).x - drag.startX
            resize(drag.left, drag.right, leftWidth: drag.leftWidth, rightWidth: drag.rightWidth, by: dx)
            return true
        case .leftMouseUp:
            guard let drag else { return false }
            self.drag = nil
            for index in [drag.left, drag.right] where index > 0 {
                widths[panes[index].id] = splitView.arrangedSubviews[index].frame.width.rounded()
            }
            UserDefaults.standard.set(widths.mapValues { Double($0) }, forKey: defaultsKey)
            return true
        default:
            return false
        }
    }

    /// Moves the edge between two open panes by `dx`, as far as both panes' limits allow.
    private func resize(_ left: Int, _ right: Int, leftWidth: CGFloat, rightWidth: CGFloat, by dx: CGFloat) {
        let l = panes[left], r = panes[right]
        let lower = max(l.minWidth - leftWidth, rightWidth - (r.maxWidth ?? .greatestFiniteMagnitude))
        let upper = min((l.maxWidth ?? .greatestFiniteMagnitude) - leftWidth, rightWidth - r.minWidth)
        guard lower <= upper else { return }
        let dx = min(max(dx, lower), upper)
        // The first pane has no kept width: it takes what the other pane gives up.
        if left > 0 { keeps[left]?.constant = leftWidth + dx }
        keeps[right]?.constant = rightWidth - dx
        splitView.layoutSubtreeIfNeeded()
    }

    /// The open panes either side of the divider under the pointer: a collapsed pane between
    /// them has no divider of its own.
    private func divider(at location: NSPoint) -> (Int, Int)? {
        let point = splitView.convert(location, from: nil)
        guard splitView.bounds.contains(point) else { return nil }
        let views = splitView.arrangedSubviews
        let open = splitViewItems.indices.filter { !splitViewItems[$0].isCollapsed && $0 < views.count }
        for (left, right) in zip(open, open.dropFirst()) {
            let edge = views[left].frame.maxX, next = views[right].frame.minX
            if point.x >= edge - 5 && point.x <= max(next, edge) + 5 { return (left, right) }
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
