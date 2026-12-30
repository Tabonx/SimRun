import SwiftUI

public struct NewStockView: View {
    public init() {}
    public var body: some View {
        VStack(spacing: 12) {
            Text("STOCK BUILD HOT RELOADED!")
                .font(.largeTitle.bold())
                .foregroundStyle(.green)
            Text("Zero -enable-implicit-dynamic! Pure witness-table swap!")
        }
        .padding(32)
        .frame(width: 520, height: 220)
    }
}

// Export the View witness table pointer of NewStockView!
@_cdecl("get_new_stock_view_wt")
public func getNewStockViewWT() -> UnsafeRawPointer {
    let exist: any View = NewStockView()
    // Existential container for `any View` (1 protocol): 3 payload words + metadata (word 3) + witnessTable (word 4)!
    return withUnsafeBytes(of: exist) { buf in
        let words = buf.bindMemory(to: UInt64.self)
        return UnsafeRawPointer(bitPattern: UInt(words[4]))!
    }
}
