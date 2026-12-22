import CoreLocation

@MainActor
final class LocationFeed: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private let onFix: (CLLocation) -> Void
    private let onError: (any Error) -> Void

    init(onFix: @escaping (CLLocation) -> Void, onError: @escaping (any Error) -> Void) {
        self.onFix = onFix
        self.onError = onError
        super.init()
        manager.delegate = self
        manager.requestWhenInUseAuthorization()
        manager.startUpdatingLocation()
    }

    func stop() {
        manager.stopUpdatingLocation()
    }

    // CoreLocation calls the delegate on the thread that made the manager
    nonisolated func locationManager(
        _ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]
    ) {
        MainActor.assumeIsolated { onFix(locations.last!) }
    }

    nonisolated func locationManager(
        _ manager: CLLocationManager, didFailWithError error: any Error
    ) {
        MainActor.assumeIsolated { onError(error) }
    }
}
