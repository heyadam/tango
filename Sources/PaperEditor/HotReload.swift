import AppKit
import Observation
import SwiftUI

#if DEBUG
/// Opt-in live hot-reload bridge for `InjectionNext.app` (or `InjectionIII.app`) in Debug
/// builds of `Tango.app`. Never loads unless `TANGO_HOT_RELOAD=1` is set in the environment,
/// so normal Debug runs, `swift test`, and `papertool` never `dlopen` external bundles.
@Observable
public final class HotReload {
    public static let shared = HotReload()
    public static let environmentKey = "TANGO_HOT_RELOAD"
    public static let notificationName = Notification.Name("INJECTION_BUNDLE_NOTIFICATION")

    public static let defaultBundlePaths = [
        "/Applications/InjectionNext.app/Contents/Resources/macOSInjection.bundle",
        "/Applications/InjectionIII.app/Contents/Resources/macOSInjection.bundle",
    ]

    /// Incremented every time an injected Swift file finishes loading. SwiftUI views that
    /// call `.enableInjection()` or read `@ObserveInjection` re-evaluate their `body` in place.
    public private(set) var revision: Int = 0
    /// Path of the injection bundle loaded during this launch, if any.
    public private(set) var loadedBundlePath: String?

    @ObservationIgnored private var observer: NSObjectProtocol?

    private init() {
        observer = NotificationCenter.default.addObserver(
            forName: Self.notificationName,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleInjection()
            }
        }
    }

    /// Loads `macOSInjection.bundle` if `TANGO_HOT_RELOAD=1` is set and a supported host app
    /// exists on disk. Safe to call unconditionally from `TangoApp.init()` under `#if DEBUG`.
    @discardableResult
    public static func loadIfAvailable(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        bundlePaths: [String] = defaultBundlePaths
    ) -> Bool {
        guard environment[environmentKey] == "1" else { return false }
        let shared = HotReload.shared
        if shared.loadedBundlePath != nil { return true }
        let homeCandidates = bundlePaths.compactMap { path in
            path.hasPrefix("/Applications/") ? NSHomeDirectory() + path : nil
        }
        for path in bundlePaths + homeCandidates {
            guard FileManager.default.fileExists(atPath: path),
                  let bundle = Bundle(path: path),
                  bundle.load()
            else { continue }
            shared.loadedBundlePath = path
            return true
        }
        return false
    }

    private func handleInjection() {
        revision += 1
        PatchStyle.clearTextCache()
        invalidateOpenWindows()
    }

    /// Marks every AppKit view in every open window as needing layout and display so custom
    /// AppKit surfaces (`CanvasView`, `PatchEditorView`, `ViewerView`) repaint immediately.
    private func invalidateOpenWindows() {
        guard let app = NSApp else { return }
        for window in app.windows {
            if let root = window.contentView {
                Self.markNeedsRedraw(root)
            }
        }
    }

    private static func markNeedsRedraw(_ view: NSView) {
        view.needsLayout = true
        view.needsDisplay = true
        for child in view.subviews {
            markNeedsRedraw(child)
        }
    }
}

/// Property wrapper that subscribes a SwiftUI view to `HotReload.shared.revision` in Debug
/// builds without altering structural identity.
@propertyWrapper
public struct ObserveInjection: DynamicProperty {
    @State private var reload = HotReload.shared

    public init() {}

    public var wrappedValue: Int {
        reload.revision
    }
}

public extension View {
    /// Registers the enclosing SwiftUI `body` with `HotReload.shared.revision` while
    /// preserving the concrete `View` type (never erasing to `AnyView`).
    @inlinable
    func enableInjection() -> Self {
        _ = HotReload.shared.revision
        return self
    }
}
#else
@propertyWrapper
public struct ObserveInjection: DynamicProperty {
    public init() {}
    public var wrappedValue: Int { 0 }
}

public extension View {
    @inlinable
    func enableInjection() -> Self { self }
}
#endif
