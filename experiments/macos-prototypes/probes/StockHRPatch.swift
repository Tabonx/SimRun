import SwiftUI

@_cdecl("patched_stock_body")
public func patchedStockBody() -> AnyView {
    AnyView(
        VStack(spacing: 12) {
            Text("STOCK BUILD HOT RELOADED!")
                .font(.largeTitle.bold())
                .foregroundStyle(.green)
            Text("Zero -enable-implicit-dynamic! Pure witness table patch!")
        }
        .padding(32)
        .frame(width: 520, height: 220)
    )
}
