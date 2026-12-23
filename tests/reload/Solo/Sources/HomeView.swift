import SwiftUI

struct HomeView: View {
    var body: some View {
        NavigationStack {
            List {
                NavigationLink("Counter") { CounterView() }
                NavigationLink("UIKit") { LegacyScreen() }
            }
            .navigationTitle("Solo")
        }
    }
}
