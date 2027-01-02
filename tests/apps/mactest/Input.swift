// The window and the menu of MacTest that say what a click, a key or an item of a menu did (tests/checks/mac-input.js).
import AppKit
import Carbon
import SwiftUI
import UniformTypeIdentifiers

@MainActor @Observable final class Did {
  static let shared = Did()
  var last = "nothing"
  var shelf = "empty"
  var inMenuBar = false
  var news = false
}
@MainActor func did(_ what: String) {
  Did.shared.last = what
}

struct KeyCommands: Commands {
  let keys: [Character] = ["1", "2", "[", "/", "=", "`", "z"]
  var body: some Commands {
    CommandMenu("Keys") {
      ForEach(keys, id: \.self) { key in Button("Key \(key)") { did("key \(key)") }.keyboardShortcut(KeyEquivalent(key)) }
      Button("Shifted") { did("shifted") }.keyboardShortcut("2", modifiers: [.command, .shift])
      Button("Help") { did("help") }.keyboardShortcut("?")
      Button("Larger") { did("larger") }.keyboardShortcut("+")
      Button("Never") { did("never") }.keyboardShortcut("9").disabled(true)
      Menu("Sort") { Button("By Name") { did("sorted by name") } }
      Button("Ask") {
        Task { @MainActor in
          let alert = NSAlert()
          alert.messageText = "Really?"
          alert.addButton(withTitle: "Yes")
          alert.addButton(withTitle: "No")
          did(alert.runModal() == .alertFirstButtonReturn ? "yes" : "no")
        }
      }
      Button("Show in Finder") {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: "/bin/ls")])
        did("went on")
      }
      Button("Held") { did("held \(NSEvent.modifierFlags.contains(.control))") }.keyboardShortcut("5", modifiers: .control)
      Button("Pause") { Thread.sleep(forTimeInterval: 1); did("paused") }
    }
  }
}

// Shortcuts for wherever the user is, by the codes of their keys.
@MainActor enum Shortcuts {
  private static var registered: [UInt32: EventHotKeyRef] = [:]
  private static let handler: Void = {
    let kinds = [kEventHotKeyPressed, kEventHotKeyReleased].map { EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0)) }
    InstallEventHandler(GetEventDispatcherTarget(), { _, event, _ in
      var name = EventHotKeyID()
      GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &name)
      let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed), key = name.id
      MainActor.assumeIsolated {
        did(pressed ? "pressed \(key)" : "\(Did.shared.last), released")
        if pressed && key == kVK_ANSI_A {
          NSAlert().runModal()
          did("answered")
        }
      }
      return noErr
    }, kinds.count, kinds, nil, nil)
  }()
  static func register(_ key: UInt32, _ modifiers: Int) -> OSStatus {
    _ = handler
    var reference: EventHotKeyRef?
    let status = RegisterEventHotKey(key, UInt32(modifiers), EventHotKeyID(signature: 1, id: key), GetApplicationEventTarget(), 0, &reference)
    registered[key] = reference ?? registered[key]
    return status
  }
  // as a field does in which a user records one: the next key, while it is down, with Command and Option
  static func record() {
    var monitor: Any?
    monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
      NSEvent.removeMonitor(monitor!)
      _ = register(UInt32(event.keyCode), cmdKey | optionKey)
      return nil
    }
  }
  static func unregister(_ key: UInt32) -> OSStatus { UnregisterEventHotKey(registered.removeValue(forKey: key)) }
}

final class Mouse: NSView {
  override var acceptsFirstResponder: Bool { true }
  override var intrinsicContentSize: NSSize { NSSize(width: 200, height: 40) }
  override func isAccessibilityElement() -> Bool { true }
  override func accessibilityRole() -> NSAccessibility.Role? { .image }
  override func accessibilityLabel() -> String? { "Canvas" }
  override func draw(_ dirty: NSRect) {
    NSColor.systemGreen.setFill()
    bounds.fill()
  }
  private func note(_ what: String, _ event: NSEvent) {
    let held = [(NSEvent.ModifierFlags.shift, "shift "), (.command, "command "), (.option, "option "), (.control, "control ")].filter { event.modifierFlags.contains($0.0) }.map(\.1)
    did(held.joined() + what + (event.clickCount == 1 ? "" : " \(event.clickCount)"))
  }
  override func mouseUp(with event: NSEvent) { note(dragged == .zero ? "click" : "drag by \(Int(dragged.width)), \(Int(dragged.height))", event) }
  override func rightMouseUp(with event: NSEvent) { note("right click", event) }
  private var dragged = CGSize.zero, scrolled = CGSize.zero
  override func mouseDown(with event: NSEvent) { dragged = .zero }
  override func mouseDragged(with event: NSEvent) {
    dragged.width += event.deltaX
    dragged.height += event.deltaY
  }
  override func scrollWheel(with event: NSEvent) {
    scrolled = event.phase == .began ? .zero : scrolled
    scrolled.width += event.scrollingDeltaX
    scrolled.height += event.scrollingDeltaY
    did("scrolled by \(Int(scrolled.width)), \(Int(scrolled.height))" + (event.phase == .ended ? " and ended" : ""))
  }
  override func updateTrackingAreas() {
    trackingAreas.forEach(removeTrackingArea)
    addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
  }
  override func mouseEntered(with event: NSEvent) { did("entered") }
  override func mouseExited(with event: NSEvent) { did("left") }
}
struct Canvas: NSViewRepresentable {
  func makeNSView(context: Context) -> Mouse { Mouse() }
  func updateNSView(_ view: Mouse, context: Context) {}
}

struct InputView: View {
  @State var text = ""
  @State var line: Int?
  @State var date = Calendar.current.date(from: DateComponents(year: 2026, month: 5, day: 4, hour: 9, minute: 30))!
  var body: some View {
    VStack(alignment: .leading) {
      if Did.shared.news { Color.orange.frame(height: 24) }
      Text(Did.shared.last).accessibilityIdentifier("did")
      TextField("Text", text: $text)
      DatePicker("When", selection: $date)
      Button("Press") { did("pressed") }.keyboardShortcut("3", modifiers: [.command, .shift])
      Text("Report")
        .onTapGesture(count: 2) { did("opened") }
        .onHover { did($0 ? "over the report" : "off the report") }
        .contextMenu {
          Section("This File") { Button("Rename") { did("renamed") } }
          Button("Lock") { did("locked") }.disabled(true)
          Menu("Move To") {
            Button("Trash") { did("moved to the trash") }
            Button("Archive") { did("archived") }
          }
        }
      Menu("Export") { Menu("Image") { Button("PNG") { did("exported a PNG") } } }.fixedSize()
      Button("Open") {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.plainText]
        panel.message = "Which notes?"
        panel.begin { did("opened \($0.rawValue)" + panel.urls.map { " \($0.lastPathComponent): \((try? String(contentsOf: $0, encoding: .utf8)) ?? "unread")" }.joined()) }
      }
      Button("Save") {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Notes 7/8"
        panel.allowedContentTypes = [.png]
        panel.accessoryView = NSButton(checkboxWithTitle: "Draft", target: nil, action: nil)
        did("saved \(panel.runModal().rawValue)" + (panel.url.map { " " + Picked.save(to: $0) } ?? ""))
      }
      Link("Terms", destination: URL(string: "https://example.com/terms")!).help("What you agree to")
      Canvas().frame(width: 200, height: 40)
      List(1..<80, id: \.self, selection: $line) { Text("Line \($0)").draggable("Line \($0)") }
        .contextMenu(forSelectionType: Int.self) { _ in } primaryAction: { did("opened line \($0.first!)") }.frame(height: 90)
    }.padding().frame(width: 360)
  }
}

// In the right of the menu bar
struct MailMenu: View {
  var body: some View {
    Button("Send") {}.disabled(true)
    Button("Check Now") { did("checked") }.keyboardShortcut("k")
    Menu("Accounts") { Button("Work") { did("work") } }
  }
}
struct DiskPanel: View {
  @Environment(\.openWindow) var openWindow
  var body: some View {
    VStack {
      Text("120 GB free")
      Button("Clean") { did("cleaned") }
      Button("Details") { openWindow(id: "controls") }
    }.padding().frame(width: 200)
  }
}
@MainActor final class Clock: NSObject {
  static let popover = NSPopover()
  @objc static func clicked(_ button: NSButton) {
    did("timer \(NSApp.currentEvent!.type == .rightMouseUp ? "right click" : "click")")
    popover.behavior = .transient
    popover.contentViewController = NSHostingController(rootView: Button("Start") { did("started") }.padding())
    popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
  }
}

struct ReadOnly: NSViewRepresentable {
  func makeNSView(context: Context) -> NSTextView {
    let view = NSTextView()
    view.string = "Only to read"
    view.isEditable = false
    return view
  }
  func updateNSView(_ view: NSTextView, context: Context) {}
}

// A card that takes the clicks on its label, and can be dragged from the first moment
final class Card: NSView, NSDraggingSource {
  func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
  override var intrinsicContentSize: NSSize { NSSize(width: 100, height: 20) }
  override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
  override func mouseDown(with event: NSEvent) {
    did("card")
    let item = NSDraggingItem(pasteboardWriter: "card" as NSString)
    item.setDraggingFrame(bounds, contents: nil)
    beginDraggingSession(with: [item], event: event, source: self)
  }
}
struct CardView: NSViewRepresentable {
  func makeNSView(context: Context) -> Card {
    let card = Card(), label = NSTextField(labelWithString: "In a card")
    label.frame = NSRect(x: 0, y: 0, width: 100, height: 20)
    card.addSubview(label)
    return card
  }
  func updateNSView(_ view: Card, context: Context) {}
}
@available(macOS 26, *)
struct Recognizer: NSGestureRecognizerRepresentable {
  func makeNSGestureRecognizer(context: Context) -> NSClickGestureRecognizer { NSClickGestureRecognizer() }
  func handleNSGestureRecognizerAction(_ recognizer: NSClickGestureRecognizer, context: Context) { did("recognized") }
}

struct Picked: FileDocument {
  static let readableContentTypes = [UTType.plainText]
  init() {}
  init(configuration: ReadConfiguration) throws {}
  func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: Data("exported".utf8)) }
  // An image, text in place of it, and a file beside the folder, which nobody has chosen
  static func save(to url: URL) -> String {
    let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    let image = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil).map { CGImageDestinationAddImage($0, context.makeImage()!, nil); return CGImageDestinationFinalize($0) }
    let text = (try? "saved".write(to: url, atomically: true, encoding: .utf8)) != nil
    let beside = (try? "saved".write(to: url.deletingLastPathComponent().appendingPathExtension("other"), atomically: false, encoding: .utf8)) != nil
    return "\(url.lastPathComponent) image \(image ?? false) text \(text) beside \(beside)"
  }
}

// Panels that the app itself takes away, and then one whose file has no name yet
@MainActor func abandonPanels() {
  var said: [String] = []
  func panel(_ name: String) -> (NSOpenPanel, (NSApplication.ModalResponse) -> Void) { (NSOpenPanel(), { said.append("\(name) \($0.rawValue)") }) }
  let (closed, closes) = panel("closed"), (sheet, ends) = panel("sheet"), (orphan, loses) = panel("orphan"), (modal, aborts) = panel("modal")
  closed.begin(completionHandler: closes)
  closed.close()
  let window = NSApp.windows.first { $0.title == "Covered" }!
  sheet.beginSheetModal(for: window, completionHandler: ends)
  window.endSheet(sheet)
  let parent = NSWindow(contentRect: window.frame, styleMask: [.titled], backing: .buffered, defer: false)
  parent.isReleasedWhenClosed = false
  parent.orderFront(nil)
  orphan.beginSheetModal(for: parent, completionHandler: loses)
  parent.close()
  let abort = Timer(timeInterval: 0.1, repeats: false) { _ in MainActor.assumeIsolated { NSApp.abortModal() } }
  RunLoop.main.add(abort, forMode: .modalPanel)
  aborts(modal.runModal())
  let last = NSSavePanel()
  last.nameFieldStringValue = ""
  last.allowedContentTypes = [.plainText]
  last.begin { did((said.sorted() + ["last \($0.rawValue) \(last.url?.lastPathComponent ?? "")"]).joined(separator: ", ")) }
}

class Note: NSDocument {
  override func writableTypes(for operation: NSDocument.SaveOperationType) -> [String] { [UTType.plainText.identifier] }
  override func data(ofType type: String) throws -> Data { Data("a note".utf8) }
  override func save(to url: URL, ofType type: String, for operation: NSDocument.SaveOperationType, completionHandler: @escaping (Error?) -> Void) {
    super.save(to: url, ofType: type, for: operation) { error in
      did("document \(url.lastPathComponent) \(error == nil)")
      completionHandler(error)
    }
  }
}

// Saves itself, so closing it asks nothing.
final class Draft: Note {
  override class var autosavesInPlace: Bool { true }
  override func read(from data: Data, ofType type: String) throws {}
}

// What takes no click or key although it looks as if it did.
struct CoveredView: View {
  static let panel = NSOpenPanel()
  @State var covered = false
  @State var checked = false
  @State var size = ""
  @State var importing = false
  @State var exporting = false
  @State var date = Calendar.current.date(from: DateComponents(year: 2026, month: 7, day: 1))!
  let dates = Calendar.current.date(from: DateComponents(year: 2026, month: 6, day: 1))!...Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 31))!
  var body: some View {
    VStack(alignment: .leading) {
      Text(Did.shared.last).accessibilityIdentifier("covered.did")
      Text("Selectable").textSelection(.enabled)
      ReadOnly().frame(height: 20)
      DatePicker("Due", selection: $date, in: dates, displayedComponents: .date)
      Button("Kept") { did("kept \(Self.panel.runModal().rawValue)") }
      Button("Import") { importing = true }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.text], allowsMultipleSelection: true,
                      onCompletion: { did("imported " + ((try? $0.get()) ?? []).map { "\($0.lastPathComponent) \($0.startAccessingSecurityScopedResource())" }.joined(separator: ", ")) }, onCancellation: { did("imported nothing") })
      Button("Document") { Note().runModalSavePanel(for: .saveAsOperation, delegate: nil, didSave: nil, contextInfo: nil) }
      Button("Abandon") { abandonPanels() }
      Button("Interrupt") {
        let panel = NSOpenPanel(), alert = Timer(timeInterval: 0.1, repeats: false) { _ in MainActor.assumeIsolated { _ = NSAlert().runModal() } }
        RunLoop.main.add(alert, forMode: .modalPanel)
        did("interrupted \(panel.runModal().rawValue) \(panel.url?.lastPathComponent ?? "")")
      }
      Button("Withdraw") {
        importing = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { importing = false; did("withdrew") }
      }
      Button("Publish") { exporting = true }
        .fileExporter(isPresented: $exporting, document: Picked(), contentType: .plainText, defaultFilename: "Exported") { did("exported \((try? $0.get())?.lastPathComponent ?? "nothing")") }
      Toggle("Cover", isOn: $covered)
      ZStack {
        VStack {
          Button("Below") { did("below") }
          HStack {
            Text("Idle")
            if #available(macOS 26, *) { Text("Watched").gesture(Recognizer()) }
            CardView()
          }
          Form {
            Button("In a form") { did("in the form") }
            Button("Dimmed") { did("dimmed") }.overlay { Color.black.opacity(0.3) }
          }.formStyle(.grouped).frame(height: 110)
          Picker("Size", selection: $size) { ForEach(["On", "M", "All"], id: \.self) { Text($0) } }.pickerStyle(.radioGroup)
          Toggle("Checked", isOn: $checked)
          Toggle("cM", isOn: $checked)
          List(1..<80) { Text("Low \($0)") }.frame(height: 90)
        }
        if covered { Color.black.opacity(0.3) }
      }
    }.padding().frame(width: 360)
  }
}

extension Probe {
  @objc static func closeEdited(_ path: String) {
    let draft = try! Draft(contentsOf: URL(filePath: path), ofType: UTType.plainText.identifier)
    draft.updateChangeCount(.changeDone)
    draft.canClose(withDelegate: self, shouldClose: #selector(document(_:shouldClose:contextInfo:)), contextInfo: nil)
  }
  @objc static func document(_ draft: NSDocument, shouldClose: Bool, contextInfo: UnsafeMutableRawPointer?) { closes = shouldClose }
  @objc static var closes = false
  // One window over another, both where the lower one is
  @objc static func put(_ title: String, over lower: String) {
    let window = { title in NSApp.windows.first { $0.title == title && $0.isVisible }! }
    window(title).setFrameOrigin(window(lower).frame.origin)
    window(title).makeKeyAndOrderFront(nil)
  }
  // Another window of the app over the middle of the one with the title
  @objc static func cover(_ title: String) {
    let under = NSApp.windows.first { $0.title == title && $0.isVisible }!
    let w = NSWindow(contentRect: under.frame, styleMask: [.titled, .closable], backing: .buffered, defer: false)
    w.isReleasedWhenClosed = false
    w.title = "Cover"
    w.setFrame(under.frame, display: true)
    w.makeKeyAndOrderFront(nil)
    kept.append(w)
  }
  @objc static func lateRows() {
    let w = NSWindow(contentRect: NSRect(x: 300, y: 300, width: 200, height: 120), styleMask: [.titled, .closable], backing: .buffered, defer: false)
    w.isReleasedWhenClosed = false
    w.title = "Late"
    let scroll = NSScrollView()
    scroll.documentView = LateRows()
    scroll.contentView.postsBoundsChangedNotifications = true
    NotificationCenter.default.addObserver(scroll.documentView!, selector: #selector(LateRows.scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
    w.contentView = scroll
    w.makeKeyAndOrderFront(nil)
  }
  // A popover from the window with the title
  @objc static func pop(_ title: String) {
    let popover = NSPopover()
    popover.behavior = .transient
    popover.contentViewController = NSHostingController(rootView: Text("Popped").padding())
    let view = NSApp.windows.first { $0.title == title && $0.isVisible }!.contentView!
    popover.show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
  }
}

// Drag and drop: rows that go to another place or to the next list, and a label whose drag says how it came along and ended.
final class Parcel: NSTextField, NSDraggingSource {
  func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { [.copy, .move, .generic] }
  func draggingSession(_ session: NSDraggingSession, movedTo point: NSPoint) {
    moves += 1
    last = point
  }
  func draggingSession(_ session: NSDraggingSession, endedAt point: NSPoint, operation: NSDragOperation) {
    did("parcel \(operation.rawValue)" + (moves > 1 && point == last && window!.frame.contains(point) ? " inside" : ""))
  }
  private var moves = 0, last = NSPoint.zero
  override func mouseDown(with event: NSEvent) {}
  override func mouseDragged(with event: NSEvent) {
    moves = 0
    let parcel = NSPasteboardItem()
    parcel.setString("parcel", forType: .string)
    parcel.setString("parcel", forType: NSPasteboard.PasteboardType("com.example.skyroom.parcel"))
    let item = NSDraggingItem(pasteboardWriter: parcel)
    item.setDraggingFrame(bounds, contents: NSImage(named: NSImage.cautionName))
    beginDraggingSession(with: [item], event: event, source: self)
  }
}
final class Shelf: NSTextField {
  private var seen: [String] = []
  private func see(_ what: String, _ info: NSDraggingInfo) {
    if seen.last != what { seen.append(what) }
    let local = info.draggingSource != nil && bounds.contains(convert(info.draggingLocation, from: nil))
    Did.shared.shelf = seen.joined(separator: " ") + (local ? "" : " of another app")
  }
  override func draggingEntered(_ info: NSDraggingInfo) -> NSDragOperation {
    seen = []
    see("entered", info)
    return draggingUpdated(info)
  }
  override func draggingUpdated(_ info: NSDraggingInfo) -> NSDragOperation {
    see("over", info)
    return info.draggingSourceOperationMask.contains(.move) ? .move : info.draggingSourceOperationMask.contains(.copy) ? .copy : []
  }
  override func draggingExited(_ info: NSDraggingInfo?) { Did.shared.shelf = "left" }
  override func prepareForDragOperation(_ info: NSDraggingInfo) -> Bool { true }
  override func performDragOperation(_ info: NSDraggingInfo) -> Bool {
    see(info.draggingPasteboard.string(forType: .string) ?? "nothing", info)
    guard stringValue == "Asks" else { return true }
    let alert = NSAlert()
    alert.messageText = "Replace?"
    alert.addButton(withTitle: "Replace")
    alert.addButton(withTitle: "Keep")
    return alert.runModal() == .alertFirstButtonReturn
  }
  override func concludeDragOperation(_ info: NSDraggingInfo?) { Did.shared.shelf += " concluded" }
}
struct DragLabel<View: NSTextField>: NSViewRepresentable {
  let text: String
  var types: [NSPasteboard.PasteboardType] = []
  func makeNSView(context: Context) -> View {
    let view = View(labelWithString: text)
    view.registerForDraggedTypes(types)
    return view
  }
  func updateNSView(_ view: View, context: Context) {}
}
// Only the rows in sight exist, and they come 70 ms after each page.
final class LateRows: NSView {
  override var isFlipped: Bool { true }

  init() {
    super.init(frame: NSRect(x: 0, y: 0, width: 180, height: 40 * 24))
    for i in 0..<40 {
      let row = NSTextField(labelWithString: "Late \(i + 1)")
      row.frame = NSRect(x: 10, y: i * 24, width: 160, height: 20)
      addSubview(row)
    }
    scrolled()
  }
  required init?(coder: NSCoder) { fatalError() }
  @objc func scrolled() {
    NSObject.cancelPreviousPerformRequests(withTarget: self)
    subviews.forEach { $0.isHidden = true }
    perform(#selector(come), with: nil, afterDelay: 0.07)
  }
  @objc func come() { subviews.forEach { $0.isHidden = !$0.frame.intersects(visibleRect) } }
}

struct ListsView: View {
  @State var order = ["One", "Two", "Three", "Four"]
  @State var taken: [String] = []
  var body: some View {
    VStack(alignment: .leading) {
      Text(Did.shared.last).accessibilityIdentifier("lists.did")
      Text(Did.shared.shelf).accessibilityIdentifier("shelf")
      Text(order.joined(separator: " ")).accessibilityIdentifier("order")
      Text("taken " + taken.joined(separator: " ")).accessibilityIdentifier("taken")
      HStack {
        DragLabel<Parcel>(text: "Parcel")
        DragLabel<Shelf>(text: "Shelf", types: [.string])
        DragLabel<Shelf>(text: "Files only", types: [.fileURL])
        DragLabel<Shelf>(text: "Asks", types: [.string])
        CardView()
      }
      HStack {
        List { ForEach(order, id: \.self) { Text($0) }.onMove { order.move(fromOffsets: $0, toOffset: $1) } }
        List(["a", "b"], id: \.self) { Text($0).draggable("item \($0)") }
        List { ForEach(taken, id: \.self) { Text($0) }; Text("Drop here") }.dropDestination(for: String.self) { items, _ in
          taken += items
          return true
        }
      }.frame(height: 160)
    }.padding().frame(width: 560)
  }
}
