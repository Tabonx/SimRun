import SwiftUI
import AppKit

struct MediaItem: Identifiable, Hashable {
    let id: String
    let title: String
    let year: Int
    var watched: Bool
}

@main
struct RichMacApp: App {
    @State private var items: [MediaItem] = [
        .init(id: "1", title: "Dune", year: 2021, watched: false),
        .init(id: "2", title: "Severance", year: 2022, watched: true),
        .init(id: "3", title: "Andor", year: 2022, watched: false),
        .init(id: "4", title: "The Bear", year: 2022, watched: false),
    ]
    @State private var selectedID: String? = "1"
    @State private var searchText: String = ""
    @State private var showSheet: Bool = false
    @State private var showPopover: Bool = false
    @State private var isHovered: Bool = false
    @State private var lastEvent: String = "None"
    @State private var pickedFile: String = "None"
    @FocusState private var searchFocused: Bool

    var body: some Scene {
        WindowGroup("RichMacApp") {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    TextField("Search (⌘F)...", text: $searchText)
                        .textFieldStyle(.roundedBorder)
                        .focused($searchFocused)
                        .accessibilityIdentifier("searchField")
                        .frame(width: 240)

                    Button("Open Sheet") {
                        showSheet = true
                    }
                    .accessibilityIdentifier("openSheetBtn")

                    Button("Popover") {
                        showPopover.toggle()
                    }
                    .accessibilityIdentifier("popoverBtn")
                    .popover(isPresented: $showPopover) {
                        VStack(spacing: 8) {
                            Text("Popover Content")
                                .font(.headline)
                            Button("Popover Action") {
                                lastEvent = "Popover clicked"
                                showPopover = false
                            }
                            .accessibilityIdentifier("popoverActionBtn")
                        }
                        .padding()
                    }

                    Button("NSAlert") {
                        let alert = NSAlert()
                        alert.messageText = "Delete Item?"
                        alert.informativeText = "This cannot be undone."
                        alert.addButton(withTitle: "Delete")
                        alert.addButton(withTitle: "Cancel")
                        let res = alert.runModal()
                        lastEvent = res == .alertFirstButtonReturn ? "Alert: Delete" : "Alert: Cancel"
                    }
                    .accessibilityIdentifier("alertBtn")

                    Button("Open File") {
                        let panel = NSOpenPanel()
                        panel.canChooseFiles = true
                        if panel.runModal() == .OK, let url = panel.url {
                            pickedFile = url.lastPathComponent
                            lastEvent = "Picked: \(url.lastPathComponent)"
                        } else {
                            lastEvent = "Panel Cancelled"
                        }
                    }
                    .accessibilityIdentifier("openFileBtn")
                }

                HStack(spacing: 16) {
                    Text("Last Event: \(lastEvent)")
                        .accessibilityIdentifier("lastEventLabel")
                    Text("Picked: \(pickedFile)")
                        .accessibilityIdentifier("pickedFileLabel")
                    Text(isHovered ? "HOVERED" : "not-hovered")
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(isHovered ? Color.accentColor.opacity(0.25) : Color.secondary.opacity(0.1), in: Capsule())
                        .onHover { hovering in
                            isHovered = hovering
                            if hovering { lastEvent = "Hover entered" }
                        }
                        .accessibilityIdentifier("hoverBadge")
                }

                List(selection: $selectedID) {
                    ForEach(items.filter { searchText.isEmpty || $0.title.localizedCaseInsensitiveContains(searchText) }) { item in
                        HStack {
                            Text(item.title)
                            Spacer()
                            Text(item.watched ? "Watched" : "Unwatched")
                                .foregroundStyle(.secondary)
                        }
                        .tag(item.id)
                        .contextMenu {
                            Button("Toggle Watched") {
                                if let idx = items.firstIndex(where: { $0.id == item.id }) {
                                    items[idx].watched.toggle()
                                    lastEvent = "Context toggled \(item.title)"
                                }
                            }
                            Button("Delete", role: .destructive) {
                                items.removeAll { $0.id == item.id }
                                lastEvent = "Context deleted \(item.title)"
                            }
                        }
                    }
                }
                .listStyle(.inset)
                .accessibilityIdentifier("mediaList")
            }
            .padding(16)
            .frame(minWidth: 780, minHeight: 460)
            .sheet(isPresented: $showSheet) {
                VStack(spacing: 12) {
                    Text("Sheet Title").font(.title2.bold())
                    Button("Confirm Sheet") {
                        lastEvent = "Sheet confirmed"
                        showSheet = false
                    }
                    .accessibilityIdentifier("confirmSheetBtn")
                }
                .padding(24)
                .frame(width: 320, height: 180)
            }
        }
        .commands {
            CommandGroup(after: .textEditing) {
                Button("Find…") {
                    searchFocused = true
                    lastEvent = "Cmd+F triggered"
                }
                .keyboardShortcut("f", modifiers: .command)

                Button("Quick Action") {
                    lastEvent = "Cmd+K triggered"
                }
                .keyboardShortcut("k", modifiers: .command)
            }
        }
    }
}
