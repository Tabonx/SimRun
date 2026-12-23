import SwiftUI

struct CounterView: View {
    @Environment(Store.self) private var store
    @State private var taps = 0

    var body: some View {
        VStack(spacing: 12) {
            Text("Title one")
            Text(describe(store.count))
            Text(Theme.greeting)
            Text("launches \(Theme.launches)")
            Badge(taps: taps)
            Button("Tap") {
                taps += 1
                Theme.launches += 1
                store.increment()
            }
        }
        .navigationTitle("Counter")
    }
}

private struct Badge: View {
    let taps: Int
    @State private var own = 100

    var body: some View {
        Button("badge \(taps) own \(own)") { own += 1 }
    }
}
