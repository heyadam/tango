import CoreLocation

/// The current coordinates, or nil until Core Location has a fix.
public final class DeviceLocator: NSObject, CLLocationManagerDelegate {
    struct Client {
        var authorizationStatus: () -> CLAuthorizationStatus
        var requestWhenInUseAuthorization: () -> Void
        var startUpdatingLocation: () -> Void
        var stopUpdatingLocation: () -> Void
    }

    private let makeClient: @MainActor (DeviceLocator) -> Client
    private var client: Client?
    private var report: (((latitude: Double, longitude: Double)?) -> Void)?

    public override convenience init() {
        self.init(makeClient: { locator in
            let manager = CLLocationManager()
            manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
            manager.delegate = locator
            return Client(
                authorizationStatus: { manager.authorizationStatus },
                requestWhenInUseAuthorization: { manager.requestWhenInUseAuthorization() },
                startUpdatingLocation: { manager.startUpdatingLocation() },
                stopUpdatingLocation: { manager.stopUpdatingLocation() }
            )
        })
    }

    init(makeClient: @escaping @MainActor (DeviceLocator) -> Client) {
        self.makeClient = makeClient
        super.init()
    }

    /// Starts location updates. Keeps the underlying manager across `stop()` so a system
    /// authorization prompt is not cancelled when the scene goes inactive briefly.
    public func start(report: @escaping ((latitude: Double, longitude: Double)?) -> Void) {
        guard self.report == nil else { return }
        self.report = report
        report(nil)
        let activeClient = client ?? makeClient(self)
        client = activeClient
        let status = activeClient.authorizationStatus()
        if status == .notDetermined { activeClient.requestWhenInUseAuthorization() }
        if Self.canLocate(status) { activeClient.startUpdatingLocation() }
    }

    public func stop() {
        report = nil
        client?.stopUpdatingLocation()
    }

    isolated deinit {
        report = nil
        client?.stopUpdatingLocation()
        client = nil
    }

    static func canLocate(_ status: CLAuthorizationStatus) -> Bool {
        #if os(iOS)
        status == .authorizedWhenInUse || status == .authorizedAlways
        #elseif os(macOS)
        status == .authorized || status == .authorizedAlways
        #endif
    }

    func authorizationChanged(to status: CLAuthorizationStatus) {
        guard report != nil, let client else { return }
        if Self.canLocate(status) {
            client.startUpdatingLocation()
        } else {
            client.stopUpdatingLocation()
            report?(nil)
        }
    }

    func receiveLocation(latitude: Double, longitude: Double) {
        guard let report, let client, Self.canLocate(client.authorizationStatus()) else { return }
        report((latitude, longitude))
    }

    func receiveFailure() {
        report?(nil)
    }

    public nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor [weak self] in
            self?.authorizationChanged(to: status)
        }
    }

    public nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let coordinate = locations.last?.coordinate else { return }
        let latitude = coordinate.latitude
        let longitude = coordinate.longitude
        Task { @MainActor [weak self] in
            self?.receiveLocation(latitude: latitude, longitude: longitude)
        }
    }

    public nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor [weak self] in
            self?.receiveFailure()
        }
    }
}
