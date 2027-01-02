// Around: what the system shows around an app (docs/springboard.md): permission alerts, banners, Live
// Activities, its icon and widget on the Home Screen. Each button starts one, and each answer is a line on stdout and the
// text at the bottom, but for the location's authorization, which also comes unasked and is only on stdout. `-do <button>`
// presses it at launch. With `-pulse` the whole app is in an animation without end.
import ActivityKit
import AppTrackingTransparency
import AuthenticationServices
import AVFoundation
import Contacts
import CoreLocation
import EventKit
import Photos
import Speech
import StoreKit
import SwiftUI
import UserNotifications
import WidgetKit

@Observable final class Last {
  static let shared = Last()
  var event = ""
}

nonisolated func log(_ line: String) {
  print("event: \(line)")
  fflush(stdout)
}
nonisolated func event(_ line: String) {   // shown until the next one
  log(line)
  DispatchQueue.main.async { Last.shared.event = line }
}

@MainActor final class Around: NSObject, UNUserNotificationCenterDelegate, CLLocationManagerDelegate, ASWebAuthenticationPresentationContextProviding {
  static let shared = Around()
  let center = UNUserNotificationCenter.current()
  let location = CLLocationManager()
  var session: ASWebAuthenticationSession?
  var scene: UIWindowScene { UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first! }
  var top: UIViewController {
    var top = scene.keyWindow!.rootViewController!
    while let next = top.presentedViewController { top = next }
    return top
  }

  override init() {
    super.init()
    center.delegate = self
    location.delegate = self
  }

  static let names = ["notifications", "camera", "microphone", "contacts", "photos", "photos-add", "calendar", "reminders", "tracking", "speech", "location",
                      "location-always", "notify", "notify-actions", "activity", "activity-update", "activity-end", "sign-in", "review", "subscriptions", "region", "alert", "icon-night", "icon-cake", "widgets"]

  func perform(_ name: String) async {
    switch name {
    case "notifications":
      event("notifications \(String(describing: try? await center.requestAuthorization(options: [.alert, .sound, .badge])))")
    case "icon-night", "icon-cake":
      let app = UIApplication.shared
      do {
        try await app.setAlternateIconName(name == "icon-night" ? "Night" : nil)
        event("icon \(app.alternateIconName ?? "none")")
      } catch {
        event("icon \(error)")
      }
    case "widgets":
      WidgetCenter.shared.reloadAllTimelines()
      WidgetCenter.shared.invalidateConfigurationRecommendations()
      do {
        event("widgets \(try await WidgetCenter.shared.currentConfigurations().map(\.family))")
      } catch {
        event("no widgets: \(error)")
      }
    case "camera":
      event("camera \(await AVCaptureDevice.requestAccess(for: .video))")
    case "microphone":
      event("microphone \(await AVAudioApplication.requestRecordPermission())")
    case "contacts":
      event("contacts \(String(describing: try? await CNContactStore().requestAccess(for: .contacts))) \(CNContactStore.authorizationStatus(for: .contacts).rawValue)")
    case "photos":
      event("photos \(await PHPhotoLibrary.requestAuthorization(for: .readWrite).rawValue)")
    case "photos-add":
      event("photos-add \(await PHPhotoLibrary.requestAuthorization(for: .addOnly).rawValue)")
    case "calendar":
      event("calendar \(String(describing: try? await EKEventStore().requestFullAccessToEvents()))")
    case "reminders":
      event("reminders \(String(describing: try? await EKEventStore().requestFullAccessToReminders()))")
    case "tracking":
      event("tracking \(await ATTrackingManager.requestTrackingAuthorization().rawValue)")
    case "speech":
      event("speech \(await withCheckedContinuation { c in SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0.rawValue) } })")
    case "location":
      location.requestWhenInUseAuthorization()
    case "location-always":
      location.requestAlwaysAuthorization()
    case "notify", "notify-actions":
      let content = UNMutableNotificationContent()
      content.title = "The cake is ready"
      content.body = "Take it out of the oven before it burns."
      if name == "notify-actions" {
        let actions = [UNNotificationAction(identifier: "later", title: "Later"), UNTextInputNotificationAction(identifier: "reply", title: "Reply")]
        center.setNotificationCategories([UNNotificationCategory(identifier: "oven", actions: actions, intentIdentifiers: [])])
        content.categoryIdentifier = "oven"
      }
      do {
        try await center.add(UNNotificationRequest(identifier: name, content: content, trigger: nil))
      } catch {
        event("not notified: \(error)")
      }
    case "activity":
      do {
        let content = ActivityContent(state: Baking.ContentState(minutes: 12), staleDate: nil)
        let activity = try Activity.request(attributes: Baking(cake: "Sponge"), content: content)
        event("activity \(activity.activityState)")
        Task {
          for await state in activity.activityStateUpdates { event("activity state \(state)") }
        }
      } catch {
        event("no activity: \(error)")
      }
    case "activity-update":
      for activity in Activity<Baking>.activities {
        await activity.update(ActivityContent(state: Baking.ContentState(minutes: 3), staleDate: nil))
      }
      event("activities \(Activity<Baking>.activities.map { $0.content.state.minutes })")
    case "activity-end":
      for activity in Activity<Baking>.activities {
        await activity.end(nil, dismissalPolicy: .immediate)
      }
    case "sign-in":
      let s = ASWebAuthenticationSession(url: URL(string: UserDefaults.standard.string(forKey: "url") ?? "https://example.com")!,
                                         callback: .https(host: "example.com", path: "/done")) { callback, error in
        event("signed in: \(callback?.absoluteString ?? "no, \((error as NSError?)?.domain ?? "") \((error as NSError?)?.code ?? 0)")")
      }
      s.presentationContextProvider = self
      session = s
      event("signing in: \(s.start())")
    case "review":
      AppStore.requestReview(in: scene)
    case "subscriptions":
      do {
        try await AppStore.showManageSubscriptions(in: scene)
        event("subscriptions closed")
      } catch {
        event("no subscriptions: \(error)")
      }
    case "region":
      location.startMonitoring(for: CLCircularRegion(center: CLLocationCoordinate2D(latitude: 50.0875, longitude: 14.4213), radius: 200, identifier: "bakery"))
    case "alert":
      let alert = UIAlertController(title: "The oven is hot", message: nil, preferredStyle: .alert)
      alert.addAction(UIAlertAction(title: "Fine", style: .default) { _ in event("alert closed") })
      top.present(alert, animated: true)
    default:
      event("no \(name)")
    }
  }

  func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor { scene.keyWindow! }
  nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent n: UNNotification) async -> UNNotificationPresentationOptions {
    event("will present \(n.request.identifier)")
    return [.banner, .list, .sound]
  }
  nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive r: UNNotificationResponse) async {
    event("response \(r.actionIdentifier) \((r as? UNTextInputNotificationResponse)?.userText ?? "")")
  }
  nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
    log("location authorization \(manager.authorizationStatus.rawValue) accuracy \(manager.accuracyAuthorization.rawValue)")
  }
  nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
    event("location \(locations.last!.coordinate.latitude)")
  }
  nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
    event("location failed: \(error)")
  }
  nonisolated func locationManager(_ manager: CLLocationManager, didStartMonitoringFor region: CLRegion) {
    event("monitoring \(region.identifier)")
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

final class SceneDelegate: NSObject, UIWindowSceneDelegate {
  func windowScene(_ scene: UIWindowScene, performActionFor item: UIApplicationShortcutItem, completionHandler: @escaping (Bool) -> Void) {
    event("shortcut \(item.type)")
    completionHandler(true)
  }
}
final class AppDelegate: NSObject, UIApplicationDelegate {
  func application(_ app: UIApplication, configurationForConnecting session: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
    let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
    configuration.delegateClass = SceneDelegate.self
    return configuration
  }
}

@main struct AroundApp: App {
  @UIApplicationDelegateAdaptor private var delegate: AppDelegate
  @State private var taps = 0

  var body: some Scene {
    WindowGroup {
      ScrollView {
        LazyVGrid(columns: [GridItem(), GridItem()], spacing: 12) {
          ForEach(Around.names, id: \.self) { name in
            Button(name) { Task { await Around.shared.perform(name) } }
              .frame(maxWidth: .infinity, minHeight: 44)
              .background(Color.accentColor.opacity(0.1), in: .rect(cornerRadius: 12))
          }
        }
        .padding()
        Button("Taps: \(taps)") { taps += 1 }
        Text(Last.shared.event)
      }
      .onOpenURL { event("url \($0)") }
      .task {
        _ = Around.shared
        if CommandLine.arguments.contains("-pulse") {
          UIView.animate(withDuration: 0.8, delay: 0, options: [.repeat, .autoreverse]) { Around.shared.top.view.alpha = 0.6 }
        }
        if let name = UserDefaults.standard.string(forKey: "do") {
          try? await Task.sleep(for: .seconds(1))
          await Around.shared.perform(name)
        }
      }
    }
  }
}
