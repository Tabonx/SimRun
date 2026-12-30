// App Intents, for `skyroom intents` and `skyroom intent`.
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

struct Baker: AppEntity {
  static let typeDisplayRepresentation: TypeDisplayRepresentation = "Baker"
  static let defaultQuery = BakerQuery()
  static let all = [Baker(id: 1, name: "Ada Baker", town: "Brno"), Baker(id: 2, name: "Adam Cook", town: "Praha"), Baker(id: 3, name: "Eve", town: "Olomouc")]
  let id: Int
  @Property(title: "Name") var name: String
  let town: String
  var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)", subtitle: "\(town)") }

  init(id: Int, name: String, town: String) {
    self.id = id
    self.town = town
    self.name = name
  }
}

struct BakerQuery: EntityStringQuery {
  func entities(for ids: [Int]) async throws -> [Baker] {
    Baker.all.filter { ids.contains($0.id) }
  }
  func entities(matching text: String) async throws -> [Baker] {
    Baker.all.filter { $0.name.contains(text) || $0.town == text }
  }
  func suggestedEntities() async throws -> [Baker] {
    [Baker.all[0]]
  }
}

struct Topping: AppEntity {
  static let typeDisplayRepresentation: TypeDisplayRepresentation = "Topping"
  static let defaultQuery = ToppingQuery()
  let id: String
  var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(id.capitalized) topping") }
}

struct ToppingQuery: EnumerableEntityQuery {
  func allEntities() async throws -> [Topping] {
    ["cherry", "sour cherry", "nuts"].map(Topping.init)
  }
  func entities(for ids: [String]) async throws -> [Topping] {
    try await allEntities().filter { ids.contains($0.id) }
  }
}

struct DecorateCake: AppIntent {
  static let title: LocalizedStringResource = "Decorate Cake"
  @Parameter(title: "Baker") var baker: Baker
  @Parameter(title: "Toppings", default: []) var toppings: [Topping]
  @Parameter(title: "Helper") var helper: Baker?
  func perform() async throws -> some IntentResult & ReturnsValue<Baker> {
    event("\(baker.name) puts \(toppings.map(\.id)) on, helped by \(helper?.name ?? "nobody")")
    return .result(value: baker)
  }
}

@available(iOS 27.0, *)
@UnionValue enum Guest {
  case baker(Baker)
  case topping(Topping)
}

@available(iOS 27.0, *)
struct ServeCake: AppIntent {
  static let title: LocalizedStringResource = "Serve Cake"
  @Parameter(title: "To") var to: Guest
  func perform() async throws -> some IntentResult {
    event("served to \(to)")
    return .result()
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
