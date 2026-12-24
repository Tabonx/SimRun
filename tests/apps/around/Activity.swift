import ActivityKit
import Foundation

// The app starts it, the widget extension draws it.
struct Baking: ActivityAttributes {
  struct ContentState: Codable, Hashable {
    var minutes: Int
  }
  var cake: String
}
