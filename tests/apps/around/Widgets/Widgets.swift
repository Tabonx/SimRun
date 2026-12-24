// AroundWidgets: Around's Live Activity, on the Lock Screen and in the Dynamic Island, and its widget: a link, and a button
// that bakes one more.
import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

struct BakingActivity: Widget {
  var body: some WidgetConfiguration {
    ActivityConfiguration(for: Baking.self) { context in
      HStack {
        Image(systemName: "oven.fill")
        Text("\(context.attributes.cake) cake")
        Spacer()
        Text("\(context.state.minutes) min").bold()
      }
      .padding()
      .activityBackgroundTint(.orange)
    } dynamicIsland: { context in
      DynamicIsland {
        DynamicIslandExpandedRegion(.leading) { Image(systemName: "oven.fill").foregroundStyle(.orange) }
        DynamicIslandExpandedRegion(.trailing) { Text("\(context.state.minutes) min") }
        DynamicIslandExpandedRegion(.bottom) { Text("\(context.attributes.cake) cake is in the oven") }
      } compactLeading: {
        Image(systemName: "oven.fill").foregroundStyle(.orange)
      } compactTrailing: {
        Text("\(context.state.minutes)m")
      } minimal: {
        Text("\(context.state.minutes)")
      }
    }
  }
}

struct Bake: AppIntent {
  static let title: LocalizedStringResource = "Bake a cake"
  func perform() async throws -> some IntentResult {
    UserDefaults.standard.set(Shelf.cakes + 1, forKey: "cakes")
    return .result()
  }
}

struct Shelf: TimelineEntry {
  static var cakes: Int { UserDefaults.standard.integer(forKey: "cakes") }
  let date = Date.now
  let cakes = Self.cakes
}
struct ShelfProvider: TimelineProvider {
  func placeholder(in context: Context) -> Shelf { Shelf() }
  func getSnapshot(in context: Context, completion: @escaping (Shelf) -> Void) { completion(Shelf()) }
  func getTimeline(in context: Context, completion: @escaping (Timeline<Shelf>) -> Void) { completion(Timeline(entries: [Shelf()], policy: .never)) }
}
struct Cakes: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: "cakes", provider: ShelfProvider()) { shelf in
      VStack {
        Text("Cakes: \(shelf.cakes)")
        Button("Bake", intent: Bake())
      }
      .containerBackground(.yellow, for: .widget)
      .widgetURL(URL(string: "around://shelf"))
    }
    .configurationDisplayName("Cakes")
    .supportedFamilies([.systemSmall])
  }
}

@main struct AroundWidgets: WidgetBundle {
  var body: some Widget {
    BakingActivity()
    Cakes()
  }
}
