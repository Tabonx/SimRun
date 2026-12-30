// Purchases, for `skyroom store`: what StoreKit tells the app about its products and transactions.
import StoreKit
import SwiftUI
import UIKit

@MainActor enum Purchases {
  static func watch() {
    Task {
      for await update in Transaction.updates {
        if case .verified(let transaction) = update {
          event("update \(transaction.productID)\(transaction.revocationDate == nil ? "" : " revoked")")
          await transaction.finish()
        }
      }
    }
  }

  static func list() async {
    do {
      let products = try await Product.products(for: ["coffee", "pro", "monthly", "unknown"])
      event("products: \(products.map { "\($0.id) \($0.displayPrice)" }.sorted())")
    } catch {
      event("no products: \(error)")
    }
    var owned: [String] = []
    for await case .verified(let transaction) in Transaction.currentEntitlements {
      owned.append(transaction.productID)
    }
    event("owned: \(owned.sorted())")
  }

  static func buy(_ id: String) async {
    do {
      guard let product = try await Product.products(for: [id]).first else {
        event("no product \(id)")
        return
      }
      switch try await product.purchase() {
      case .success(.verified(let transaction)):
        await transaction.finish()
        event("bought \(transaction.productID) in \(transaction.environment.rawValue)")
      case .success(.unverified): event("bought \(id), unverified")
      case .pending: event("\(id) is pending")
      case .userCancelled: event("\(id) cancelled")
      @unknown default: event("\(id): unknown")
      }
    } catch {
      print("purchase of \(id): \(error)")
      event("\(id) failed")
    }
  }

  static func restore() async {
    do {
      try await AppStore.sync()
      event("restored")
    } catch StoreKitError.userCancelled {
      event("restore cancelled")
    } catch {
      event("restore failed")
    }
  }

  static func app() async {
    do {
      let app = try await AppTransaction.shared.payloadValue
      event("app \(app.appVersion), at first \(app.originalAppVersion) of \(app.originalPurchaseDate.ISO8601Format()) in \(app.environment.rawValue)")
    } catch {
      event("no app transaction")
    }
  }

  static func vendor() {
    event("vendor \(UIDevice.current.identifierForVendor?.uuidString ?? "-")")
  }
}

struct PurchaseButtons: View {
  var body: some View {
    Section {
      Button("List purchases") { Task { await Purchases.list() } }
      ForEach(["coffee", "pro", "monthly"], id: \.self) { id in
        Button("Buy \(id)") { Task { await Purchases.buy(id) } }
      }
      Button("Restore purchases") { Task { await Purchases.restore() } }
      Button("App transaction") { Task { await Purchases.app() } }
      Button("Vendor", action: Purchases.vendor)
    }
    .task { Purchases.watch() }
  }
}
