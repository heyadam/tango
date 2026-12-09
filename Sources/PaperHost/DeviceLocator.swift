import CoreLocation

/// The current coordinates, or nil until Core Location has a fix.
public final class DeviceLocator: NSObject, CLLocationManagerDelegate {
    private var manager: CLLocationManager?
    private var report: (((latitude: Double, longitude: Double)?) -> Void)?

    public func start(report: @escaping ((latitude: Double, longitude: Double)?) -> Void) {
        guard manager == nil else { return }
        let manager = CLLocationManager()
        self.manager = manager
        self.report = report
        report(nil)
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        manager.delegate = self
        if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
        if Self.canLocate(manager.authorizationStatus) { manager.startUpdatingLocation() }
    }

    public func stop() {
        manager?.stopUpdatingLocation()
        manager?.delegate = nil
        manager = nil
        report = nil
    }

    isolated deinit { stop() }

    private static func canLocate(_ status: CLAuthorizationStatus) -> Bool {
        #if os(iOS)
        status == .authorizedWhenInUse || status == .authorizedAlways
        #elseif os(macOS)
        status == .authorized || status == .authorizedAlways
        #endif
    }

    public nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let id = ObjectIdentifier(manager)
        Task { @MainActor [weak self] in
            guard let self, let manager = self.manager, ObjectIdentifier(manager) == id else { return }
            if Self.canLocate(manager.authorizationStatus) {
                manager.startUpdatingLocation()
            } else {
                manager.stopUpdatingLocation()
                self.report?(nil)
            }
        }
    }

    public nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let coordinate = locations.last?.coordinate else { return }
        let id = ObjectIdentifier(manager)
        Task { @MainActor [weak self] in
            guard let self, let manager = self.manager, ObjectIdentifier(manager) == id,
                  Self.canLocate(manager.authorizationStatus) else { return }
            self.report?((coordinate.latitude, coordinate.longitude))
        }
    }

    public nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        let id = ObjectIdentifier(manager)
        Task { @MainActor [weak self] in
            guard let self, let manager = self.manager, ObjectIdentifier(manager) == id else { return }
            self.report?(nil)
        }
    }
}
