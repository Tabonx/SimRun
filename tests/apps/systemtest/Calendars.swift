// The calendars and the reminders: what EventKit lets the app do, and what it finds there.
import EventKitUI
import SwiftUI

nonisolated enum Calendars {
  static func ask(_ request: (EKEventStore) async throws -> Bool) async {
    let answer = (try? await request(EKEventStore())).map(String.init) ?? "an error"
    event("asked: \(answer), calendar \(EKEventStore.authorizationStatus(for: .event).rawValue), reminders \(EKEventStore.authorizationStatus(for: .reminder).rawValue)")
  }

  static func add() {
    let store = EKEventStore()
    let lunch = EKEvent(eventStore: store)
    lunch.title = "Lunch"
    lunch.startDate = .now
    lunch.endDate = .now + 3600
    lunch.calendar = store.defaultCalendarForNewEvents
    let milk = EKReminder(eventStore: store)
    milk.title = "Milk"
    milk.calendar = store.defaultCalendarForNewReminders()
    let saved = [{ try store.save(lunch, span: .thisEvent) }, { try store.save(milk, commit: true) }].map { (try? $0()) != nil }
    event("added: event \(saved[0]), reminder \(saved[1])")
  }

  static func list() async {
    let store = EKEventStore()
    let events = store.events(matching: store.predicateForEvents(withStart: .now - 86400, end: .now + 86400, calendars: nil)).map(\.title)
    let reminders = await withCheckedContinuation { done in
      store.fetchReminders(matching: store.predicateForReminders(in: nil)) { found in done.resume(returning: found?.map(\.title) ?? []) }
    }
    event("list: \(events.compactMap { $0 }) \(reminders.compactMap { $0 })")
  }
}

struct EventEditor: UIViewControllerRepresentable {
  final class Closer: NSObject, EKEventEditViewDelegate {
    func eventEditViewController(_ editor: EKEventEditViewController, didCompleteWith action: EKEventEditViewAction) {
      event("editor: \(action == .saved ? "saved" : "not saved")")
      editor.dismiss(animated: true)
    }
  }

  func makeCoordinator() -> Closer { Closer() }

  func makeUIViewController(context: Context) -> EKEventEditViewController {
    let editor = EKEventEditViewController()
    editor.eventStore = EKEventStore()
    editor.editViewDelegate = context.coordinator
    return editor
  }

  func updateUIViewController(_ editor: EKEventEditViewController, context: Context) {}
}

struct CalendarButtons: View {
  @State private var edits = false

  var body: some View {
    Section {
      Button("Ask for the calendar") { Task { await Calendars.ask { try await $0.requestFullAccessToEvents() } } }
      Button("Ask to add events") { Task { await Calendars.ask { try await $0.requestWriteOnlyAccessToEvents() } } }
      Button("Ask for reminders") { Task { await Calendars.ask { try await $0.requestFullAccessToReminders() } } }
      Button("Add", action: Calendars.add)
      Button("List") { Task { await Calendars.list() } }
      Button("Edit") { edits = true }
        .sheet(isPresented: $edits) { EventEditor() }
    }
  }
}
