// App Intents, for `simrun intents` and `simrun intent`.
import AppIntents
import Foundation

enum Size: String, AppEnum {
  case small, large
  static let typeDisplayRepresentation: TypeDisplayRepresentation = "Size"
  static let caseDisplayRepresentations: [Size: DisplayRepresentation] = [.small: "Small", .large: "Large"]
}

struct Cake: AppEntity {
  static let typeDisplayRepresentation: TypeDisplayRepresentation = "Cake"
  static let defaultQuery = CakeQuery()
  static let all = [Cake(id: "opera", layers: 6), Cake(id: "sponge", layers: 1)]
  let id: String
  @Property(title: "Layers") var layers: Int
  var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(id)") }

  init(id: String, layers: Int) {
    self.id = id
    self.layers = layers
  }
}

struct CakeQuery: EntityQuery {
  func entities(for ids: [String]) async throws -> [Cake] {
    Cake.all.filter { ids.contains($0.id) }
  }
}

struct FindCakes: AppIntent {
  static let title: LocalizedStringResource = "Find Cakes"
  @Parameter(title: "Layers") var layers: [Int]
  func perform() async throws -> some IntentResult & ReturnsValue<[Cake]> {
    .result(value: Cake.all.filter { layers.contains($0.layers) })
  }
}

struct OrderCake: AppIntent {
  static let title: LocalizedStringResource = "Order Cake"
  @Parameter(title: "Cake") var cake: Cake
  @Parameter(title: "Size") var size: Size
  @Parameter(title: "For") var name: String
  @Parameter(title: "Gift", default: false) var gift: Bool
  @Parameter(title: "Due") var due: Date?
  func perform() async throws -> some IntentResult & ReturnsValue<Date?> & ProvidesDialog {
    event("ordered \(size.rawValue) \(cake.id) of \(cake.layers) for \(name)\(gift ? ", a gift" : "")")
    return .result(value: due, dialog: "One \(cake.id) for \(name)")
  }
}

struct OpenCakes: AppIntent {
  static let title: LocalizedStringResource = "Open Cakes"
  static let openAppWhenRun = true
  func perform() async throws -> some IntentResult {
    event("cakes opened")
    return .result()
  }
}

struct BurnCake: AppIntent {
  struct Burnt: LocalizedError {
    let errorDescription: String? = "The cake is burnt"
  }
  static let title: LocalizedStringResource = "Burn Cake"
  func perform() async throws -> some IntentResult {
    guard Cake.all.isEmpty else {
      throw Burnt()
    }
    return .result()
  }
}
