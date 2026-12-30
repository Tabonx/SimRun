import SwiftUI
import AppKit

@main
struct TestMacApp: App {
    @State private var selectedSection: String? = "Library"
    @State private var displayMode: String = "Grid"
    @State private var filterText: String = ""
    @State private var tapCount: Int = 0
    @State private var statusMessage: String = "Ready"
    @State private var showSpoilers: Bool = false

    var body: some Scene {
        WindowGroup("TestMacApp") {
            NavigationSplitView {
                List(selection: $selectedSection) {
                    Label("Library", systemImage: "books.vertical").tag("Library")
                    Label("Calendar", systemImage: "calendar").tag("Calendar")
                    Label("Discover", systemImage: "sparkles").tag("Discover")
                }
                .navigationSplitViewColumnWidth(min: 180, ideal: 200)
            } detail: {
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        Text("Section: \(selectedSection ?? "None")")
                            .font(.title2.bold())
                            .accessibilityIdentifier("sectionTitle")
                        Spacer()
                        Text("Mode: \(displayMode)")
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("modeLabel")
                    }

                    HStack(spacing: 12) {
                        TextField("Filter titles...", text: $filterText)
                            .textFieldStyle(.roundedBorder)
                            .accessibilityIdentifier("filterField")
                            .frame(maxWidth: 260)

                        Button("Increment (\(tapCount))") {
                            tapCount += 1
                            statusMessage = "Count is now \(tapCount)"
                        }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("incrementButton")
                    }

                    Text(statusMessage)
                        .font(.body)
                        .padding(10)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                        .accessibilityIdentifier("statusLabel")

                    List {
                        ForEach(["Dune", "Severance", "Andor", "The Bear"].filter {
                            filterText.isEmpty || $0.localizedCaseInsensitiveContains(filterText)
                        }, id: \.self) { item in
                            HStack {
                                Image(systemName: "film")
                                    .foregroundStyle(.tint)
                                Text(item)
                                Spacer()
                                Text(displayMode)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .listStyle(.inset)
                }
                .padding(20)
                .toolbar {
                    ToolbarItem(placement: .principal) {
                        Picker("Display Mode", selection: $displayMode) {
                            Text("Grid").tag("Grid")
                            Text("List").tag("List")
                            Text("Table").tag("Table")
                        }
                        .pickerStyle(.segmented)
                        .accessibilityIdentifier("modePicker")
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Button("Reset") {
                            tapCount = 0
                            filterText = ""
                            statusMessage = "Reset done"
                        }
                        .accessibilityIdentifier("resetButton")
                    }
                }
            }
            .frame(minWidth: 760, minHeight: 500)
        }

        Settings {
            TabView {
                Form {
                    Toggle("Hide Spoilers", isOn: $showSpoilers)
                        .accessibilityIdentifier("spoilersToggle")
                    Text("General settings content")
                }
                .padding()
                .tabItem {
                    Label("General", systemImage: "gear")
                }

                Form {
                    Text("Advanced settings content")
                }
                .padding()
                .tabItem {
                    Label("Advanced", systemImage: "slider.horizontal.3")
                }
            }
            .frame(width: 420, height: 220)
        }
    }
}
