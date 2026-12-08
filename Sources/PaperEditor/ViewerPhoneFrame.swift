import AppKit
import Observation
import PaperModel
import PaperRender
import QuartzCore

/// UserDefaults-backed preferences for the 3D iPhone 18 Pro Viewer frame.
public enum ViewerFrameSettings {
    /// Whether iPhone 18 Pro prototypes render inside the 3D titanium frame. On by default.
    public static let showsDeviceFrameKey = "showsDeviceFrame"
    /// Whether the 3D iPhone 18 Pro frame overlays the Dynamic Island hardware cutout. On by default.
    public static let showsDynamicIslandKey = "showsDynamicIsland"
    /// Whether turning the 3D iPhone tilts the prototype: its Device Motion patches report
    /// the angle. On by default.
    public static let orbitTiltsPrototypeKey = "orbitTiltsPrototype"

    public static var orbitTiltsPrototype: Bool {
        UserDefaults.standard.object(forKey: orbitTiltsPrototypeKey) as? Bool ?? true
    }

    public static var showsDeviceFrame: Bool {
        UserDefaults.standard.object(forKey: showsDeviceFrameKey) as? Bool ?? true
    }

    public static var showsDynamicIsland: Bool {
        UserDefaults.standard.object(forKey: showsDynamicIslandKey) as? Bool ?? true
    }
}

/// Which 3D hardware chassis surrounds a Viewer cell, if any.
enum ViewerFrameKind: Equatable {
    case none
    case iPhone18Pro

    static func resolved(
        for document: PaperModel.Document,
        scope: ComponentID? = nil,
        showsDeviceFrame: Bool = ViewerFrameSettings.showsDeviceFrame
    ) -> ViewerFrameKind {
        guard showsDeviceFrame, !document.resizable, scope == nil else { return .none }
        let size = document.screen.value(.size).sizeValue
        return DeviceTemplate.matching(size) == .iPhone18Pro ? .iPhone18Pro : .none
    }
}

/// Shared observable 3D tilt state for the Viewer's docked and floating controls.
@MainActor
@Observable
final class ViewerTiltState {
    /// Whether the active Viewer currently shows at least one framed 3D iPhone 18 Pro.
    var hasFramedPhone = false
    /// Whether interactive 3D orbit/tilt mode is toggled on.
    var isTiltMode = false
    /// Whether a paired iPhone's tilt is turning the Viewer's phone: then its tilt can be
    /// recentered from the Viewer's controls.
    var followsPhone = false
}

/// Non-interactive host view for a `PhoneFrameSurface` layer (`backLayer` or `frontLayer`).
final class PhoneFrameLayerView: NSView {
    private let hostedLayer: CALayer

    init(hosting layer: CALayer) {
        self.hostedLayer = layer
        super.init(frame: .zero)
        wantsLayer = true
        self.layer?.masksToBounds = false
        self.layer?.addSublayer(layer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hostedLayer.frame = bounds
        CATransaction.commit()
    }
}

/// What holds a framed cell's Viewer. The cell turns the screen through this view's
/// `sublayerTransform`, which AppKit never sets, so the Viewer's own backing layer keeps its
/// identity transform. Clicks reach the Viewer through the cell's `hitTest`, which unprojects
/// them; a click the Viewer passes up goes on to the cell.
final class ScreenMountView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // The Viewer passes a Control-drag and a right-drag up to turn the phone: on to the cell.
    override func mouseDown(with event: NSEvent) { superview?.mouseDown(with: event) }
    override func rightMouseDown(with event: NSEvent) { superview?.rightMouseDown(with: event) }
}

/// Damped spring animator for 3D phone orientation (`pitch`, `yaw`, `roll`).
/// Uses a `CADisplayLink` only while moving and invalidates itself once settled (0% idle CPU).
@MainActor
final class PhoneTiltSpring {
    static let heroAngle = DeviceOrientation3D(pitch: 8, yaw: -16, roll: 0)

    private weak var hostView: NSView?
    private var link: CADisplayLink?
    private var lastTimestamp: CFTimeInterval?

    private(set) var current: DeviceOrientation3D = .identity
    private var target: DeviceOrientation3D = .identity
    private var velocity = (pitch: 0.0, yaw: 0.0, roll: 0.0)

    var onUpdate: ((DeviceOrientation3D) -> Void)?
    var reduceMotionProvider: () -> Bool = {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    var isAnimating: Bool { link != nil }

    init(hostView: NSView) {
        self.hostView = hostView
    }

    isolated deinit {
        stop()
    }

    /// Immediately sets orientation without animation and cancels any running spring.
    func setImmediate(_ orientation: DeviceOrientation3D) {
        stop()
        current = orientation
        target = orientation
        velocity = (0, 0, 0)
        onUpdate?(orientation)
    }

    /// Smoothly springs from the current orientation toward `target` (snapping immediately under Reduce Motion
    /// or when the view is not attached to a window).
    func animate(to destination: DeviceOrientation3D, initialVelocity: (pitch: Double, yaw: Double) = (0, 0)) {
        // The short way round: each angle starts within half a turn of where it goes, so
        // every caller, and mirrored variations, turn the same little way.
        current.pitch = DeviceOrientation3D.nearest(current.pitch, to: destination.pitch)
        current.yaw = DeviceOrientation3D.nearest(current.yaw, to: destination.yaw)
        current.roll = DeviceOrientation3D.nearest(current.roll, to: destination.roll)
        target = destination
        velocity = (initialVelocity.pitch, initialVelocity.yaw, 0)
        guard !reduceMotionProvider(), let hostView, let window = hostView.window, window.isVisible else {
            setImmediate(destination)
            return
        }
        if isSettled {
            setImmediate(destination)
            return
        }
        if link == nil {
            let proxy = LinkProxy(self)
            let created = hostView.displayLink(target: proxy, selector: #selector(LinkProxy.step(_:)))
            created.add(to: .main, forMode: .common)
            link = created
            lastTimestamp = nil
        }
    }

    func stop() {
        link?.invalidate()
        link = nil
        lastTimestamp = nil
    }

    private var isSettled: Bool {
        let dp = abs(current.pitch - target.pitch)
        let dy = abs(current.yaw - target.yaw)
        let dr = abs(current.roll - target.roll)
        let vp = abs(velocity.pitch)
        let vy = abs(velocity.yaw)
        let vr = abs(velocity.roll)
        return dp < 0.04 && dy < 0.04 && dr < 0.04 && vp < 0.15 && vy < 0.15 && vr < 0.15
    }

    private final class LinkProxy: NSObject {
        weak var spring: PhoneTiltSpring?
        init(_ spring: PhoneTiltSpring) { self.spring = spring }
        @objc func step(_ link: CADisplayLink) {
            guard let spring else {
                link.invalidate()
                return
            }
            spring.tick(link)
        }
    }

    private func tick(_ link: CADisplayLink) {
        let dt: Double
        if let last = lastTimestamp {
            dt = min(max(link.targetTimestamp - last, 1.0 / 240.0), 1.0 / 25.0)
        } else {
            dt = min(max(link.duration, 1.0 / 240.0), 1.0 / 60.0)
        }
        lastTimestamp = link.targetTimestamp

        // Responsive, slightly underdamped spring (zeta ~ 0.82, omega ~ 14 rad/s).
        let stiffness = 210.0
        let damping = 23.5

        func advance(_ val: inout Double, _ vel: inout Double, _ dst: Double) {
            let force = (dst - val) * stiffness - vel * damping
            vel += force * dt
            val += vel * dt
        }

        advance(&current.pitch, &velocity.pitch, target.pitch)
        advance(&current.yaw, &velocity.yaw, target.yaw)
        advance(&current.roll, &velocity.roll, target.roll)

        if isSettled {
            current = target
            velocity = (0, 0, 0)
            stop()
        }
        onUpdate?(current)
    }
}
