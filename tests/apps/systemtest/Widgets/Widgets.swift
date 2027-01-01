// SystemWidgets: SystemTest's widget extension, for `skyroom widgets` (tests/system/test_widgets.py).
import HealthKit
import Intents
import SwiftUI
import WidgetKit

struct Entry: TimelineEntry {
  let date: Date
  let color: Color
}

struct Provider: TimelineProvider {
  func placeholder(in context: Context) -> Entry { Entry(date: .now, color: .gray) }
  func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) { completion(placeholder(in: context)) }
  func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
    let start = Date(timeIntervalSinceReferenceDate: 0)
    completion(Timeline(entries: [Entry(date: start, color: .red), Entry(date: start + 3600, color: .blue)], policy: .atEnd))
  }
}

// Fills the widget with the entry's color; in the dark, with green.
struct ColorView: View {
  let entry: Entry
  @Environment(\.colorScheme) var scheme
  var body: some View {
    Text(entry.date, style: .time)
      .containerBackground(scheme == .dark ? .green : entry.color, for: .widget)
  }
}

struct Colors: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: "colors", provider: Provider()) { ColorView(entry: $0) }
      .configurationDisplayName("Colors")
      .description("Red, then blue")
      .supportedFamilies([.systemSmall, .systemMedium, .systemExtraLarge, .accessoryCircular])
  }
}

struct BrokenProvider: TimelineProvider {
  func placeholder(in context: Context) -> Entry { Entry(date: .now, color: .gray) }
  func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) { completion(placeholder(in: context)) }
  func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) { fatalError("no timeline") }
}

struct Broken: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: "broken", provider: BrokenProvider()) { ColorView(entry: $0) }
      .supportedFamilies([.systemLarge])
  }
}

struct NowProvider: TimelineProvider {
  func placeholder(in context: Context) -> Entry { Entry(date: .now, color: .gray) }
  func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) { completion(placeholder(in: context)) }
  func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
    print("health in a widget: \(HKHealthStore.isHealthDataAvailable())")
    completion(Timeline(entries: [placeholder(in: context)], policy: .never))
  }
}

// Its description is what it reads of the app's, its one entry is from now.
struct Now: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: "now", provider: NowProvider()) { ColorView(entry: $0) }
      .description(Shared.read())
      .supportedFamilies([.systemSmall])
  }
}

// What Xcode makes of Intents.intentdefinition, in which Blue is the default and only Red has a shade.
@objc enum Paint: Int { case unknown, red, blue }
@objc(PaintIntent) final class PaintIntent: INIntent {
  @NSManaged var paint: Paint
  @NSManaged var shade: String?
}

struct PaintProvider: IntentTimelineProvider {
  func placeholder(in context: Context) -> Entry { Entry(date: .now, color: .gray) }
  func getSnapshot(for intent: PaintIntent, in context: Context, completion: @escaping (Entry) -> Void) { completion(placeholder(in: context)) }
  func getTimeline(for intent: PaintIntent, in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
    let color: Color = intent.shade != nil ? .red : intent.paint == .blue ? .blue : .gray
    completion(Timeline(entries: [Entry(date: .now, color: color)], policy: .never))
  }
}

struct Painted: Widget {
  var body: some WidgetConfiguration {
    IntentConfiguration(kind: "painted", intent: PaintIntent.self, provider: PaintProvider()) { ColorView(entry: $0) }
      .supportedFamilies([.systemSmall])
  }
}

@main struct SystemWidgets: WidgetBundle {
  var body: some Widget {
    Colors()
    Broken()
    Now()
    Painted()
  }
}
