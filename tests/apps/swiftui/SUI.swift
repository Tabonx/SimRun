import SwiftUI
@main struct SUIApp: App {
    var body: some Scene {
        WindowGroup {
            if #available(iOS 18.0, *), CommandLine.arguments.contains("-tabs") {
                TabsView()
            } else if UserDefaults.standard.bool(forKey: "feed") {
                Feed()
            } else if CommandLine.arguments.contains("-wheels") {
                Wheels()
            } else if CommandLine.arguments.contains("-sliders") {
                Sliders()
            } else if CommandLine.arguments.contains("-busy") {
                Busy()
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
// A form with a wheel in it; -wheels shows it.
@objc(WheelPage) final class WheelPage: NSObject, ObservableObject {
    static let shared = WheelPage()
    @Published var dates = false
    @Published var rows = 6
    @objc static func show(_ dates: Bool, rows: Int) {
        shared.dates = dates
        shared.rows = rows
    }
}
struct Wheels: View {
    @ObservedObject var page = WheelPage.shared
    @State var number = 3
    @State var date = Date(timeIntervalSince1970: 1_000_000_000)
    var body: some View {
        Form {
            Text(verbatim: "\(number) \(Int(date.timeIntervalSince1970))").accessibilityIdentifier("chosen")
            ForEach(1..<6) { Text("Before \($0)") }
            if page.dates {
                DatePicker("Date", selection: $date, displayedComponents: .date).datePickerStyle(.wheel)
            } else {
                Picker("Number", selection: $number) { ForEach(0..<100, id: \.self) { Text("Number \($0)") } }.pickerStyle(.wheel)
            }
            ForEach(1..<(page.rows + 1), id: \.self) { Text("After \($0)") }
        }
        .id("\(page.dates) \(page.rows)")
    }
}
// A tap keeps it busy for a while, then it shows when it was done; -busy shows it.
struct Busy: View {
    @State var done: Date?
    var body: some View {
        Button("Work") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                Thread.sleep(forTimeInterval: 2.5)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { done = .now }
            }
        }
        if let done { Text(verbatim: "\(done.timeIntervalSince1970)").accessibilityIdentifier("done") }
    }
}
// Each kind of slider, and the value it has set; -sliders shows them.
struct Sliders: View {
    @State var volume = 25.0
    @State var level = 5.0
    @State var native: Float = 40
    @State var rating = 0
    @State var fruit = "Apple"
    @State var year = 2000
    @State var inches = 9
    @State var day = 5
    var body: some View {
        Form {
            Slider(value: $volume, in: 0...50) { Text("Volume") }
            Slider(value: $level, in: 0...10, step: 2) { Text("Level") }
            NativeSlider(value: $native)
            HStack { ForEach(0..<10) { Image(systemName: $0 < rating ? "star.fill" : "star") } }
                .accessibilityElement()
                .accessibilityLabel("Rating")
                .accessibilityValue("\(rating) of 10")
                .accessibilityAdjustableAction { rating = min(max(rating + ($0 == .increment ? 1 : -1), 0), 10) }
            RemainingSlider()
            Text("Year").accessibilityElement().accessibilityLabel("Year").accessibilityValue("\(year) AD")
                .accessibilityAdjustableAction { year += $0 == .increment ? 1 : -1 }
            Text(verbatim: "\(year)").accessibilityIdentifier("year")
            HStack {
                Text("Day").accessibilityElement().accessibilityLabel("Day").accessibilityValue("December \(day), 2026")
                    .accessibilityAdjustableAction { day += $0 == .increment ? 1 : -1 }
                Text(verbatim: "\(day)").accessibilityIdentifier("day")
            }
            HStack {
                Text("Height").accessibilityElement().accessibilityLabel("Height").accessibilityValue("5'\(inches)")
                    .accessibilityAdjustableAction { inches = min(max(inches + ($0 == .increment ? 1 : -1), 9), 11) }
                Text(verbatim: "\(inches)").accessibilityIdentifier("inches")
            }
            Picker("Fruit", selection: $fruit) { ForEach(["Apple", "Banana", "Cherry"], id: \.self) { Text($0) } }.pickerStyle(.wheel)
            Text("\(volume) \(level) \(native) \(rating) \(fruit)").accessibilityIdentifier("values")
        }
    }
}
// It says how much is left, which falls while the slider rises.
struct RemainingSlider: UIViewRepresentable {
    final class Slider: UISlider {
        override var accessibilityValue: String? {
            get { "\(Int((100 - value).rounded())) left" }
            set {}
        }
    }
    func makeUIView(context: Context) -> Slider {
        let slider = Slider()
        slider.maximumValue = 100
        slider.accessibilityLabel = "Remaining"
        return slider
    }
    func updateUIView(_ slider: Slider, context: Context) {}
}
struct NativeSlider: UIViewRepresentable {
    @Binding var value: Float
    func makeUIView(context: Context) -> UISlider {
        let slider = UISlider(frame: .zero, primaryAction: UIAction { value = ($0.sender as! UISlider).value })
        slider.minimumValue = -100
        slider.maximumValue = 100
        slider.value = value
        slider.accessibilityLabel = "Balance"
        return slider
    }
    func updateUIView(_ slider: UISlider, context: Context) {}
}
