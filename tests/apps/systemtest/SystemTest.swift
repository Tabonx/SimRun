// SystemTest — what iOS does to an app (docs/system.md), as a SwiftUI app sees it: each event is a line on stdout and
// on the screen (and in the unified log, to compare with the Simulator: log stream --predicate 'subsystem == "event"').
// Buttons start what a test needs the app itself to do.
import AuthenticationServices
import OSLog
import SafariServices
import SwiftUI
import UIKit
import UserNotifications

@MainActor final class Events: ObservableObject {
  static let shared = Events()
  @Published var lines: [String] = []
}

nonisolated func event(_ line: String) {
  print("event: \(line)")
  fflush(stdout)
  Logger(subsystem: "event", category: "event").log("\(line, privacy: .public)")
  Task { @MainActor in Events.shared.lines.append(line) }
}

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
  func application(_ app: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
    if let word = ProcessInfo.processInfo.environment["WORD"] {
      Shared.write(word)
    }
    event("launched")
    Tasks.register()
    UNUserNotificationCenter.current().delegate = self
    let center = NotificationCenter.default
    center.addObserver(forName: UIApplication.protectedDataWillBecomeUnavailableNotification, object: nil, queue: nil) { _ in
      event("protected data goes")
    }
    center.addObserver(forName: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil, queue: nil) { _ in
      event("protected data is back: \(UIApplication.shared.isProtectedDataAvailable)")
    }
    let formatter = DateFormatter()
    formatter.dateFormat = "HH:mm"
    formatter.locale = Locale(identifier: "en_US_POSIX")
    let format = { formatter.string(from: Date(timeIntervalSince1970: 0)) }
    let calendar = Calendar.autoupdatingCurrent, zone = TimeZone.autoupdatingCurrent
    _ = format()
    center.addObserver(forName: .NSSystemTimeZoneDidChange, object: nil, queue: nil) { _ in
      event("time zone \(TimeZone.current.identifier) \(zone.identifier) \(calendar.timeZone.identifier) \(Calendar.current.timeZone.identifier) \(format()) main \(Thread.isMainThread)")
    }
    center.addObserver(forName: UIApplication.significantTimeChangeNotification, object: nil, queue: nil) { _ in
      event("significant time change \(NSTimeZone.system.identifier)")
    }
    return true
  }
  func applicationSignificantTimeChange(_ app: UIApplication) {
    event("told of a significant time change")
  }
  func applicationDidReceiveMemoryWarning(_ app: UIApplication) {
    event("memory warning")
  }
  func applicationWillTerminate(_ app: UIApplication) {
    event("will terminate")
  }
  func application(_ app: UIApplication, didReceiveRemoteNotification info: [AnyHashable: Any], fetchCompletionHandler done: @escaping (UIBackgroundFetchResult) -> Void) {
    event("remote notification \(info["id"] ?? "-")")
    done(.newData)
  }
  func application(_ app: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken token: Data) {
    event("device token of \(token.count) bytes")
  }
  func application(_ app: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
    event("no device token: \(error)")
  }
  func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent n: UNNotification, withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
    event("will present \(describe(n))")
    done((n.request.content.userInfo["present"] as? UInt).map(UNNotificationPresentationOptions.init) ?? [.banner, .list, .sound])
  }
  func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive r: UNNotificationResponse, withCompletionHandler done: @escaping () -> Void) {
    let text = (r as? UNTextInputNotificationResponse).map { " \"\($0.userText)\"" } ?? ""
    event("response \(r.actionIdentifier)\(text) to \(describe(r.notification))")
    done()
  }
}

@MainActor func changeIcon(_ name: String?) {
  UIApplication.shared.setAlternateIconName(name) { error in
    let code = (error as NSError?).map { "\($0.domain) \($0.code)" } ?? "changed"
    DispatchQueue.main.async { event("icon \(code): \(UIApplication.shared.alternateIconName ?? "none")") }
  }
}

func describe(_ n: UNNotification) -> String {
  let kind = n.request.trigger.map { String(describing: type(of: $0)) } ?? "no trigger"
  return "\(n.request.identifier.count == 36 ? "a UUID" : n.request.identifier) \"\(n.request.content.title)\" (\(kind))"
}

@MainActor enum Notifications {
  static let center = UNUserNotificationCenter.current()

  static func ask() async {
    let actions = [UNNotificationAction(identifier: "later", title: "Later"),
                   UNTextInputNotificationAction(identifier: "reply", title: "Reply")]
    center.setNotificationCategories([UNNotificationCategory(identifier: "message", actions: actions, intentIdentifiers: [])])
    do {
      event("notifications allowed: \(try await center.requestAuthorization(options: [.alert, .sound, .badge]))")
    } catch {
      event("notifications failed: \(error)")
    }
  }
  static func schedule(_ id: String, _ trigger: UNNotificationTrigger?) async {
    let content = UNMutableNotificationContent()
    content.title = "Title of \(id)"
    content.categoryIdentifier = "message"
    content.badge = 3
    do {
      try await center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
      event("scheduled \(id)")
    } catch {
      event("not scheduled: \(error)")
    }
  }
  static func scheduleYesterday() async {
    let yesterday = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: Date(timeIntervalSinceNow: -86400))
    await schedule("every yesterday", UNCalendarNotificationTrigger(dateMatching: yesterday, repeats: true))
    await schedule("noon", UNCalendarNotificationTrigger(dateMatching: yesterday, repeats: false))
  }
  static func list() async {
    let s = await center.notificationSettings()
    event("settings: authorization \(s.authorizationStatus.rawValue), alert \(s.alertSetting.rawValue), badge \(s.badgeSetting.rawValue), sound \(s.soundSetting.rawValue), style \(s.alertStyle.rawValue), list \(s.notificationCenterSetting.rawValue), lock \(s.lockScreenSetting.rawValue), previews \(s.showPreviewsSetting.rawValue), critical \(s.criticalAlertSetting.rawValue), time sensitive \(s.timeSensitiveSetting.rawValue), scheduled \(s.scheduledDeliverySetting.rawValue), car \(s.carPlaySetting.rawValue), announcement \(s.announcementSetting.rawValue), direct \(s.directMessagesSetting.rawValue)")
    event("pending: \(await center.pendingNotificationRequests().map(\.identifier).sorted())")
    event("delivered: \(await center.deliveredNotifications().map(describe).sorted())")
    event("categories: \(await center.notificationCategories().map(\.identifier))")
  }
}

struct VoiceOverEvents: ViewModifier {
  @Environment(\.accessibilityVoiceOverEnabled) var on

  func body(content: Content) -> some View {
    content.onChange(of: on) { event("SwiftUI's VoiceOver \($1)") }
  }
}

@main struct SystemTest: App {
  @UIApplicationDelegateAdaptor(AppDelegate.self) var delegate
  @Environment(\.scenePhase) var phase

  init() {
    NotificationCenter.default.addObserver(forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification, object: nil, queue: nil) { change in
      let reason = change.userInfo?[NSUbiquitousKeyValueStoreChangeReasonKey] as? Int
      let keys = change.userInfo?[NSUbiquitousKeyValueStoreChangedKeysKey] as? [String]
      Task { @MainActor in event("cloud reason \(reason ?? -1): \((keys ?? []).sorted())") }
    }
    if CommandLine.arguments.contains("-accessibility") {
      NotificationCenter.default.addObserver(forName: UIAccessibility.darkerSystemColorsStatusDidChangeNotification, object: nil, queue: nil) { _ in
        event("contrast changed")
      }
      NotificationCenter.default.addObserver(forName: UIAccessibility.voiceOverStatusDidChangeNotification, object: nil, queue: nil) { _ in
        event("VoiceOver \(UIAccessibility.isVoiceOverRunning)")
      }
      event("contrast \(UIAccessibility.isDarkerSystemColorsEnabled), bold \(UIAccessibility.isBoldTextEnabled), motion \(UIAccessibility.isReduceMotionEnabled), VoiceOver \(UIAccessibility.isVoiceOverRunning)")
    }
  }

  var body: some Scene {
    WindowGroup {
      if UserDefaults.standard.string(forKey: "show") == "dark" {
        Color.black.ignoresSafeArea()
      } else {
        ContentView()
          .modifier(VoiceOverEvents())
          .onOpenURL { event("url \($0.absoluteString)") }
          .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { event("link \($0.webpageURL?.absoluteString ?? "-")") }
      }
    }
    .onChange(of: phase) { _, now in event("phase \(now)") }
  }
}

struct ContentView: View {
  @ObservedObject var events = Events.shared

  var body: some View {
    NavigationStack {
      List {
        switch UserDefaults.standard.string(forKey: "show") {   // each part fits on the screen
        case "location": LocationButtons()
        case "store": PurchaseButtons()
        case "library": LibraryButtons()
        case "calendars": CalendarButtons()
        case "icons": IconButtons()
        default: Buttons()
        }
        Section("Events") {
          ForEach(Array(events.lines.enumerated()), id: \.offset) { Text($1) }
        }
      }
      .listSectionSpacing(.compact)
      .navigationTitle("System")
    }
  }
}

struct IconButtons: View {
  var body: some View {
    ForEach(["Night", "Missing", nil], id: \.self) { name in
      Button("Icon \(name ?? "none")") { changeIcon(name) }
    }
  }
}

struct Buttons: View {
  var body: some View {
    Section {
      Button("Background task") { backgroundTask(ends: true) }
      Button("Background task that never ends") { backgroundTask(ends: false) }
      Button("Heartbeat", action: heartbeat)
      Button("Submit tasks") { Task { await Tasks.submit() } }
    }
    Section {
      Button("Allow notifications") { Task { await Notifications.ask() } }
      Button("Notify now") { Task { await Notifications.schedule("now", nil) } }
      Button("Notify in 2 seconds") { Task { await Notifications.schedule("soon", UNTimeIntervalNotificationTrigger(timeInterval: 2, repeats: false)) } }
      Button("Notify at noon") { Task { await Notifications.schedule("noon", UNCalendarNotificationTrigger(dateMatching: DateComponents(hour: 12), repeats: true)) } }
      Button("Notify yesterday") { Task { await Notifications.scheduleYesterday() } }
      Button("List notifications") { Task { await Notifications.list() } }
      Button("Register for remote notifications") { UIApplication.shared.registerForRemoteNotifications() }
    }
    Section {
      Button("Sign in on the web") { Web.shared.signIn() }
      Button("Sign in privately") { Web.shared.signIn(privately: true) }
      Button("Show a web page") { Web.shared.show() }
    }
  }
}

// Works for 3 s, or until it is told that its time is up, unless it ignores that.
@MainActor var task = UIBackgroundTaskIdentifier.invalid
@MainActor func backgroundTask(ends: Bool) {
  task = UIApplication.shared.beginBackgroundTask(withName: "test") {
    event("background task expires")
    if ends {
      UIApplication.shared.endBackgroundTask(task)
    }
  }
  event("background task began: \(task != .invalid)")
  if ends {
    DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
      event("background task done, \(UIApplication.shared.backgroundTimeRemaining < 1000 ? "in the background" : "in front")")
      UIApplication.shared.endBackgroundTask(task)
    }
  }
}

@MainActor func heartbeat() {
  Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { _ in event("beat") }
}

// Safari's screens, for the page given with -url.
@MainActor final class Web: NSObject, ASWebAuthenticationPresentationContextProviding, @preconcurrency SFSafariViewControllerDelegate {
  static let shared = Web()
  let url = URL(string: UserDefaults.standard.string(forKey: "url") ?? "https://example.com")!
  var session: ASWebAuthenticationSession?
  var window: UIWindow { UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first! }

  func signIn(privately: Bool = false) {
    let s = ASWebAuthenticationSession(url: url, callbackURLScheme: "systemtest-auth") { callback, error in
      event("signed in: \(callback?.absoluteString ?? "no, \((error as NSError?)?.domain ?? "") \((error as NSError?)?.code ?? 0)")")
    }
    s.prefersEphemeralWebBrowserSession = privately
    s.presentationContextProvider = self
    session = s
    event("signing in: \(s.start())")
  }
  func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor { window }

  func show() {
    let c = SFSafariViewController(url: url)
    c.delegate = self
    window.rootViewController!.present(c, animated: true)
  }
  func safariViewController(_ controller: SFSafariViewController, didCompleteInitialLoad ok: Bool) { event("page loaded: \(ok)") }
  func safariViewControllerDidFinish(_ controller: SFSafariViewController) { event("page closed") }
}
