import CoreLocation
import Testing
@testable import PaperHost

@Suite struct DeviceLocatorTests {
    @Test func stopKeepsUnderlyingClientAliveForInactivePromptTransitions() {
        var created = 0
        var authRequests = 0
        var starts = 0
        var stops = 0
        var status: CLAuthorizationStatus = .notDetermined

        let locator = DeviceLocator { _ in
            created += 1
            return DeviceLocator.Client(
                authorizationStatus: { status },
                requestWhenInUseAuthorization: { authRequests += 1 },
                startUpdatingLocation: { starts += 1 },
                stopUpdatingLocation: { stops += 1 }
            )
        }

        var reports: [(latitude: Double, longitude: Double)?] = []
        locator.start { reports.append($0) }
        #expect(created == 1)
        #expect(authRequests == 1)
        #expect(starts == 0)

        // Simulate iOS scene becoming inactive when the permission dialog opens.
        locator.stop()
        #expect(stops == 1)

        // Ignored while stopped.
        status = .authorizedAlways
        locator.authorizationChanged(to: status)
        locator.receiveLocation(latitude: 47.6, longitude: -122.3)
        #expect(starts == 0)
        #expect(reports.count == 1 && reports[0] == nil)

        // Re-starting after the prompt closes reuses the same manager and resumes updates.
        locator.start { reports.append($0) }
        #expect(created == 1)
        #expect(authRequests == 1)
        #expect(starts == 1)
        locator.receiveLocation(latitude: 47.6, longitude: -122.3)
        #expect(reports.last??.latitude == 47.6)
        #expect(reports.last??.longitude == -122.3)

        // Queued fixes delivered after authorization is revoked are ignored.
        status = .denied
        let beforeDenied = reports.count
        locator.receiveLocation(latitude: 1.0, longitude: 2.0)
        #expect(reports.count == beforeDenied)
    }
}
