import SwiftUI
@main struct SUIApp: App {
    var body: some Scene {
        WindowGroup {
            if #available(iOS 18.0, *), CommandLine.arguments.contains("-tabs") {
                TabsView()
            } else if UserDefaults.standard.bool(forKey: "feed") {
                Feed()
            } else {
                ContentView()
            }
        }
    }
}
@available(iOS 18.0, *)
struct TabsView: View {
    var body: some View {
        TabView {
            Tab("One", systemImage: "1.circle") { Text("First") }.accessibilityIdentifier("tab.one")
            Tab("Two", systemImage: "2.circle") { Text("Second") }.accessibilityIdentifier("tab.two")
        }
    }
}
struct ContentView: View {
    @State var n = 0
    @State var t = ""
    @State var b = true
    var body: some View {
        NavigationStack {
            List {
                Section("Counter") {
                    Stepper("Count: \(n)", value: $n)
                    TextField("Type here", text: $t)
                    Toggle("A toggle", isOn: $b)
                }
                Section("Rows") {
                    ForEach(0..<5) { i in NavigationLink("Row \(i)") { Text("Detail \(i)").font(.largeTitle) } }
                    NavigationLink { Text("Detail") } label: { LabeledContent("No value") { HStack {}.accessibilityHidden(true) } }
                }
            }.navigationTitle("SwiftUI (sim build)")
        }
    }
}
// Loads more whenever its end is seen, three times; -feed YES shows it.
struct Feed: View {
    @State var count = 30
    @State var seen: Set<Int> = []
    var body: some View {
        ScrollView {
            LazyVStack {
                ForEach(0..<count, id: \.self) { i in
                    Text("Item \(i)").frame(height: 60).onAppear {
                        seen.insert(i)
                        if i == count - 1, count < 120 {
                            Task {
                                try await Task.sleep(for: .milliseconds(300))
                                count += 30
                            }
                        }
                    }
                }
                ScrollView(.horizontal) {
                    HStack { ForEach(0..<20) { Text("Card \($0)").frame(width: 120, height: 300) } }
                }
                Text("Seen \(seen.count)")
            }
        }
    }
}
