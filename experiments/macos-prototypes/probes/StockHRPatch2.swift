@_private(sourceFile: "StockHRApp.swift") import StockHRApp
import SwiftUI

public struct ReloadedStockContentView: View {
    public init() {}
    public var body: some View {
        VStack(spacing: 12) {
            Text("STOCK BUILD HOT RELOADED!")
                .font(.largeTitle.bold())
                .foregroundStyle(.green)
            Text("Zero -enable-implicit-dynamic! Pure witness-table swap!")
                .font(.headline)
        }
        .padding(32)
        .frame(width: 520, height: 220)
    }
}

// Export a Swift function with the EXACT signature of View.body witness thunk (returns AnyView via indirect result)
@_silgen_name("simrun_make_reloaded_anyview")
public func makeReloadedAnyView() -> AnyView {
    AnyView(ReloadedStockContentView())
}
