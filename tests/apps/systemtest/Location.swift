import CoreLocation
import SwiftUI

@MainActor final class Location: NSObject, CLLocationManagerDelegate {
  static let shared = Location()
  let manager = CLLocationManager()
  var live: Task<Void, Never>?

  override init() {
    super.init()
    manager.delegate = self
  }
  func monitor() {
    let region = CLCircularRegion(center: CLLocationCoordinate2D(latitude: 50.0875, longitude: 14.4213), radius: 200, identifier: "old town")
    manager.startMonitoring(for: region)
  }
  func follow() {
    live = Task {
      do {
        for try await update in CLLocationUpdate.liveUpdates() {
          event("live \(describe(update.location))")
        }
      } catch {
        event("live failed: \(error)")
      }
    }
  }
  func stop() {
    live?.cancel()
    manager.stopUpdatingLocation()
    event("stopped")
  }

  nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
    event("location authorization \(manager.authorizationStatus.rawValue) accuracy \(manager.accuracyAuthorization.rawValue)")
  }
  nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
    for location in locations {
      event("location \(describe(location))")
    }
  }
  nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
    event("location failed: \((error as NSError).domain) \((error as NSError).code)")
  }
  nonisolated func locationManager(_ manager: CLLocationManager, didEnterRegion region: CLRegion) {
    event("entered \(region.identifier)")
  }
  nonisolated func locationManager(_ manager: CLLocationManager, didExitRegion region: CLRegion) {
    event("left \(region.identifier)")
  }
  nonisolated func locationManager(_ manager: CLLocationManager, monitoringDidFailFor region: CLRegion?, withError error: Error) {
    event("monitoring failed: \(error)")
  }
}

nonisolated func describe(_ l: CLLocation?) -> String {
  guard let l else {
    return "nothing"
  }
  return String(format: "%.4f, %.4f ±%.0f at %.1f m/s, course %.0f, altitude %.0f, simulated %@", l.coordinate.latitude, l.coordinate.longitude,
                l.horizontalAccuracy, l.speed, l.course, l.altitude, l.sourceInformation?.isSimulatedBySoftware == true ? "yes" : "no")
}

struct LocationButtons: View {
  var body: some View {
    Section {
      Button("Allow location") { Location.shared.manager.requestWhenInUseAuthorization() }
      Button("Always allow location") { Location.shared.manager.requestAlwaysAuthorization() }
      Button("Locate once") { Location.shared.manager.requestLocation() }
      Button("Update location") { Location.shared.manager.startUpdatingLocation() }
      Button("Follow location") { Location.shared.follow() }
      Button("Stop locating") { Location.shared.stop() }
      Button("Monitor the old town") { Location.shared.monitor() }
      Button("Location services") { Task.detached { event("location services \(CLLocationManager.locationServicesEnabled())") } }
    }
  }
}
