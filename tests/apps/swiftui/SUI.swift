import SwiftUI
@main struct SUIApp: App {
    var body: some Scene {
        WindowGroup {
            if #available(iOS 18.0, *), CommandLine.arguments.contains("-tabs") {
                TabsView()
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
