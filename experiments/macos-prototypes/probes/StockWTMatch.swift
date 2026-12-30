import SwiftUI

public struct NewStockView: View {
    public init() {}
    public var body: some View {
        VStack(spacing: 12) {
            Text("STOCK BUILD RELOADED!")
                .font(.largeTitle.bold())
                .foregroundStyle(.green)
            Text("Zero -enable-implicit-dynamic! Pure witness-table swap!")
        }
        .padding(32)
        .frame(width: 520, height: 220)
    }
}
