// SystemTest — what iOS does to an app (docs/system.md), as a SwiftUI app sees it: each event is a line on stdout and
// on the screen (and in the unified log, to compare with the Simulator: log stream --predicate 'subsystem == "event"').
// Buttons start what a test needs the app itself to do.
import OSLog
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

final class AppDelegate: NSObject, UIApplicationDelegate {
  func application(_ app: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
    event("launched")
    let center = NotificationCenter.default
    center.addObserver(forName: UIApplication.protectedDataWillBecomeUnavailableNotification, object: nil, queue: nil) { _ in
      event("protected data goes")
    }
    center.addObserver(forName: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil, queue: nil) { _ in
      event("protected data is back: \(UIApplication.shared.isProtectedDataAvailable)")
    }
    return true
  }
  func applicationDidReceiveMemoryWarning(_ app: UIApplication) {
    event("memory warning")
  }
  func applicationWillTerminate(_ app: UIApplication) {
    event("will terminate")
  }
}

@main struct SystemTest: App {
  @UIApplicationDelegateAdaptor(AppDelegate.self) var delegate
  @Environment(\.scenePhase) var phase

  var body: some Scene {
    WindowGroup {
      ContentView()
        .onOpenURL { event("url \($0.absoluteString)") }
        .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { event("link \($0.webpageURL?.absoluteString ?? "-")") }
    }
    .onChange(of: phase) { _, now in event("phase \(now)") }
  }
}

struct ContentView: View {
  @ObservedObject var events = Events.shared

  var body: some View {
    NavigationStack {
      List {
        Section {
          Button("Background task") { backgroundTask(ends: true) }
          Button("Background task that never ends") { backgroundTask(ends: false) }
          Button("Heartbeat", action: heartbeat)
        }
        Section("Events") {
          ForEach(Array(events.lines.enumerated()), id: \.offset) { Text($1) }
        }
      }
      .navigationTitle("System")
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
