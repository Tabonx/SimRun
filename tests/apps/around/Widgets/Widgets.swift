// AroundWidgets: Around's Live Activity, on the Lock Screen and in the Dynamic Island, and its widget, which the user
// configures: a link, and a button that bakes one more, which the app's group knows too.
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
    Shelf.group.set(Shelf.group.integer(forKey: "cakes") + 1, forKey: "cakes")
    try Data(count: Shelf.crumbs + 1).write(to: Shelf.file)
    return .result()
  }
}

struct ChooseShelf: WidgetConfigurationIntent {
  static let title: LocalizedStringResource = "Choose a shelf"
  @Parameter(title: "Shelf", default: "Cakes") var name: String
}

struct Shelf: TimelineEntry {
  static let groupName = "group.com.tabonx.skyroom.around"
  static let group = UserDefaults(suiteName: groupName)!
  static let file = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupName)!.appending(path: "crumbs")
  static var cakes: Int { UserDefaults.standard.integer(forKey: "cakes") }
  static var crumbs: Int { (try? Data(contentsOf: file).count) ?? 0 }
  let date = Date.now
  let name: String
  let cakes = Self.cakes
  let shared = "Shared: \(group.integer(forKey: "cakes")) and \(crumbs)"
}
struct ShelfProvider: AppIntentTimelineProvider {
  func placeholder(in context: Context) -> Shelf { Shelf(name: "No shelf") }
  func snapshot(for shelf: ChooseShelf, in context: Context) async -> Shelf { Shelf(name: shelf.name) }
  func timeline(for shelf: ChooseShelf, in context: Context) async -> Timeline<Shelf> { Timeline(entries: [Shelf(name: shelf.name)], policy: .never) }
}
struct Cakes: Widget {
  var body: some WidgetConfiguration {
    AppIntentConfiguration(kind: "cakes", intent: ChooseShelf.self, provider: ShelfProvider()) { shelf in
      VStack {
        Text("\(shelf.name): \(shelf.cakes)")
        Text(shelf.shared)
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
  init() {   // as slow as the libraries of a debug build make it
    Thread.sleep(forTimeInterval: Double(ProcessInfo.processInfo.environment["WIDGETS_START"] ?? "") ?? 0)
  }
  var body: some Widget {
    BakingActivity()
    Cakes()
  }
}
