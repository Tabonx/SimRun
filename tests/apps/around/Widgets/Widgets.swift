// AroundWidgets: Around's Live Activity, on the Lock Screen and in the Dynamic Island.
import ActivityKit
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

@main struct AroundWidgets: WidgetBundle {
  var body: some Widget { BakingActivity() }
}
