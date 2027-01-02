// A macOS app for tests/checks/mac.sh: a SwiftUI window, and in Probe what an app does that a user would see or lose. Scripts call it with objc.send.
import AVFoundation
import AppKit
import Carbon
import CoreBluetooth
import CoreLocation
import EventKit
import LocalAuthentication
import Nested
import SwiftUI
import notify
import UserNotifications
import os

let skyLight = "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight"

struct ContentView: View {
  @AppStorage("note") var note = "none"
  var body: some View {
    VStack {
      Text("Note: \(note), \(nestedGreeting())")
      TextField("Note", text: $note)
    }.padding().frame(width: 320, height: 160).modifier(ScreensOpener())
  }
}

final class Delegate: NSObject, NSApplicationDelegate {
  func applicationWillFinishLaunching(_ notification: Notification) {
    if ProcessInfo.processInfo.environment["MACTEST_EARLY"] != nil {
      Probe.window(["level": NSWindow.Level.screenSaver.rawValue])
      NSApp.setActivationPolicy(.regular)
      NSApp.activate(ignoringOtherApps: true)
    }
    if ProcessInfo.processInfo.environment["MACTEST_ALONE"] != nil {
      let connection = unsafeBitCast(dlsym(dlopen(skyLight, RTLD_NOW), "SLSMainConnectionID"), to: (@convention(c) () -> Int32).self)()
      print("alone: connection \(connection), window \(Probe.bareWindow()), pasted \(Probe.pasted())")
      exit(0)
    }
    if ProcessInfo.processInfo.environment["MACTEST_CRASH"] != nil {
      fatalError("asked to crash at launch")
    }
    if ProcessInfo.processInfo.environment["MACTEST_HANG"] != nil {
      sleep(1000)
    }
  }
  func applicationDidFinishLaunching(_ notification: Notification) {
    if ProcessInfo.processInfo.environment["MACTEST_MENU"] != nil {   // SwiftUI never disables one with a submenu
      let menu = NSMenu(title: "AppKit"), group = NSMenu(title: "Group")
      menu.autoenablesItems = false
      group.addItem(withTitle: "By Kind", action: #selector(NSApplication.terminate), keyEquivalent: "")
      menu.addItem(withTitle: "Group", action: nil, keyEquivalent: "").submenu = group
      menu.items[0].isEnabled = false
      for title in ["Hidden", "Alternate"] {
        menu.addItem(withTitle: title, action: #selector(NSApplication.terminate), keyEquivalent: "k")
      }
      menu.items[1].isHidden = true
      menu.items[2].isAlternate = true
      menu.items[2].keyEquivalentModifierMask = [.command, .option]
      NSApp.mainMenu!.addItem(withTitle: "AppKit", action: nil, keyEquivalent: "").submenu = menu
      Probe.fillMenus()
    }
    if ProcessInfo.processInfo.environment["MACTEST_WEB"] != nil {
      dlopen("/System/Library/Frameworks/WebKit.framework/WebKit", RTLD_NOW)
      let web = (NSClassFromString("WKWebView") as! NSView.Type).init(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
      web.perform(Selector(("loadHTMLString:baseURL:")), with: "<button>In the page</button>", with: nil)
      let window = NSWindow(contentRect: web.frame, styleMask: [.titled], backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      window.title = "Web"
      window.contentView = web
      window.orderFront(nil)
      Probe.kept.append(window)
    }
  }
  func application(_ application: NSApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
    Cloud.answers["push"] = "registered"
  }
  func application(_ application: NSApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
    Cloud.answers["push"] = "\((error as NSError).domain) \((error as NSError).code)"
  }
  func applicationWillTerminate(_ notification: Notification) {
    UserDefaults.standard.set("written while quitting", forKey: "last")
    print("quitting")
  }
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    Probe.refusesToQuit ? .terminateCancel : .terminateNow
  }
}

@objc(Probe) @MainActor final class Probe: NSObject {
  @objc static func log(_ value: String) {
    Logger(subsystem: "com.example.skyroom.mactest", category: "probe").debug("by Logger with \(value)")
  }
  @objc static func complain(_ times: Int) {
    let log = Logger(subsystem: "com.example.skyroom.mactest", category: "chyby v síti")
    log.error("the cause")
    for _ in 0..<times { log.error("it went wrong") }
  }
  static var refusesToQuit = false
  @objc static func ask(after blocks: Int) {   // in an alert, once the main queue has worked on something for a while
    Thread.sleep(forTimeInterval: 0.008)
    DispatchQueue.main.async {
      if blocks > 0 {
        ask(after: blocks - 1)
      } else {
        NSAlert().runModal()
        answers += 1
        did("answer \(answers)")
      }
    }
  }
  static var answers = 0
  @objc static func news(_ there: Bool) { Did.shared.news = there }   // what is in the window "Input" moves
  static var kept: [Any] = []

  // ---- what a user would see
  @objc static func window(_ options: [String: Any]) {
    let w = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 300, height: 200), styleMask: [.titled, .resizable, .closable], backing: .buffered, defer: false)
    w.isReleasedWhenClosed = false
    w.level = NSWindow.Level(rawValue: options["level"] as? Int ?? 0)
    w.collectionBehavior = NSWindow.CollectionBehavior(rawValue: options["behavior"] as? UInt ?? 0)
    w.backgroundColor = .red
    w.title = options["title"] as? String ?? "Probe"
    w.makeKeyAndOrderFront(nil)
    w.orderFrontRegardless()
    kept.append(w)
  }
  // as Universal Control's framework makes one, without AppKit
  @objc static func bareWindow() -> String {
    typealias Region = @convention(c) (UnsafePointer<CGRect>, UnsafeMutablePointer<UnsafeRawPointer?>) -> Int32
    typealias Create = @convention(c) (Int32, Int32, UnsafeRawPointer, UnsafeRawPointer, Int32, UnsafeMutablePointer<UInt64>, Float, Float, Int32, UnsafeMutablePointer<UInt32>, UnsafeRawPointer?) -> Int32
    typealias Spaces = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
    typealias Order = @convention(c) (Int32, UInt32, Int32, UInt32) -> Int32
    let library = dlopen(skyLight, RTLD_NOW)
    let connection = unsafeBitCast(dlsym(library, "SLSMainConnectionID"), to: (@convention(c) () -> Int32).self)()
    var frame = CGRect(x: 0, y: 0, width: 200, height: 200), region: UnsafeRawPointer?, tags: UInt64 = 0, window: UInt32 = 0
    _ = unsafeBitCast(dlsym(library, "CGSNewRegionWithRect") ?? dlsym(library, "SLSNewRegionWithRect"), to: Region.self)(&frame, &region)
    let error = unsafeBitCast(dlsym(library, "SLSNewWindowWithOpaqueShapeAndContext"), to: Create.self)(connection, 2, region!, region!, 13, &tags, 300, 300, 64, &window, nil)
    _ = unsafeBitCast(dlsym(library, "SLSOrderWindow"), to: Order.self)(connection, window, 1, 0)
    let spaces = unsafeBitCast(dlsym(library, "SLSCopySpacesForWindows"), to: Spaces.self)(connection, 7, [window] as CFArray)?.takeRetainedValue() as? [Any]
    return error == 0 ? "on \(spaces?.count ?? -1) spaces of displays" : "error \(error)"
  }
  // what AppKit and IOSurface ask LaunchServices as the app launches, 100 times, each for a new URL, as one keeps its answers
  @objc static func asksAboutItself() -> String {
    let start = Date()
    var answers: Set<Bool?> = []
    for _ in 0..<100 {
      let url = NSURL(fileURLWithPath: Bundle.main.bundlePath, isDirectory: true)
      var asked: AnyObject?, copied: Unmanaged<CFTypeRef>?
      try? url.getResourceValue(&asked, forKey: URLResourceKey("_NSURLApplicationPrefersSafeApertureWindowedCompatKey"))
      CFURLCopyResourcePropertyForKey(url, "_NSURLApplicationPrefersExternalGPUKey" as CFString, &copied, nil)
      answers.formUnion([asked as? Bool, copied?.takeRetainedValue() as? Bool])
    }
    return answers == [false] && Date().timeIntervalSince(start) < 0.25 ? "no, at once" : "\(answers) in \(Date().timeIntervalSince(start)) s"
  }
  @objc static func everything() {
    window(["behavior": NSWindow.CollectionBehavior.canJoinAllSpaces.rawValue])
    window(["behavior": NSWindow.CollectionBehavior.moveToActiveSpace.rawValue])
    window(["behavior": NSWindow.CollectionBehavior([.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]).rawValue, "level": NSWindow.Level.statusBar.rawValue])
    let panel = NSPanel(contentRect: NSRect(x: 250, y: 250, width: 200, height: 100), styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
    (kept.last as! NSWindow).addChildWindow(panel, ordered: .above)
    let popover = NSPopover()
    popover.contentViewController = NSViewController()
    popover.contentViewController!.view = NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 50))
    popover.show(relativeTo: .zero, of: panel.contentView!, preferredEdge: .minY)
    kept += [panel, popover]
    NSApp.setActivationPolicy(.regular)
    NSApp.activate(ignoringOtherApps: true)
    NSRunningApplication.current.activate(options: [.activateAllWindows])
    NSApp.requestUserAttention(.criticalRequest)
    NSApp.dockTile.badgeLabel = "9"
    NSSound.beep()
  }
  // as AppKit ends a drag that it follows itself, and one that the window server follows
  @objc static func dragWindow() {
    window([:])
    let w = kept.last as! NSWindow
    w.perform(NSSelectorFromString("_startClientSideMove"))
    w.perform(NSSelectorFromString("_stopClientSideMove"))
    w.performDrag(with: NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 9, y: 210), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
  }
  @objc static func fullScreen() {
    window(["behavior": NSWindow.CollectionBehavior.fullScreenPrimary.rawValue])
    (kept.last as! NSWindow).toggleFullScreen(nil)
  }
  static let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
  @objc static func menuBar(_ shown: Bool) {
    Did.shared.inMenuBar = shown
    item.isVisible = shown
    item.button!.title = "MACTEST"
    item.button!.target = Clock.self
    item.button!.action = #selector(Clock.clicked)
    item.button!.sendAction(on: [.leftMouseUp, .rightMouseUp])
  }
  @objc static func sheet() {
    let alert = NSAlert()
    alert.messageText = "Sheet"
    alert.beginSheetModal(for: NSApp.windows.first { $0.isVisible && $0.canBecomeKey }!) { _ in }
  }
  @objc static func reopenSheet() {
    let sheet = NSApp.windows.first { $0.isSheet }!
    sheet.orderOut(nil)
    Timer.scheduledTimer(withTimeInterval: 0.5, repeats: false) { _ in MainActor.assumeIsolated { sheet.makeKeyAndOrderFront(nil) } }
  }
  @objc static func menu() {
    let menu = NSMenu()
    menu.addItem(withTitle: "Item", action: nil, keyEquivalent: "")
    CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) {
      Timer.scheduledTimer(withTimeInterval: 1, repeats: false) { _ in MainActor.assumeIsolated { menu.cancelTracking() } }.tolerance = 0
      menu.popUp(positioning: nil, at: NSPoint(x: 300, y: 300), in: nil)
    }
  }
  @objc static func openPanel() {
    let panel = NSOpenPanel()
    panel.begin { print("open panel: \($0.rawValue)") }
    kept.append(panel)
    CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) {
      print("modal open panel: \(NSOpenPanel().runModal().rawValue)")
    }
  }
  @objc static func launch(_ app: String) -> String {
    NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: app), configuration: .init()) { print("opened: \($0 != nil)", $1.map { "\($0)" } ?? "") }
    return "\(NSWorkspace.shared.open(URL(fileURLWithPath: app)))"
  }
  @objc static func showInFinder() -> Bool {
    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: "/bin/ls"), URL(fileURLWithPath: "/bin/sh")])
    return NSWorkspace.shared.selectFile("/bin/cat", inFileViewerRootedAtPath: "") && NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: "/bin")
      && !NSWorkspace.shared.selectFile("/bin/missing", inFileViewerRootedAtPath: "")
  }
  @objc static func tellFinder() -> String {
    var error: NSDictionary?
    _ = NSAppleScript(source: "tell application \"Finder\" to activate")!.executeAndReturnError(&error)
    return "\(error?["NSAppleScriptErrorNumber"] ?? "told")"
  }
  @objc static func askToFilm() {
    AVCaptureDevice.requestAccess(for: .video) { print("camera: \($0)") }
  }
  @objc static func askToNotify() {
    UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { print("notifications: \($0)", $1.map { "\($0)" } ?? "") }
  }
  @objc static func askForTheRest() {
    let location = CLLocationManager(), events = EKEventStore()
    location.requestWhenInUseAuthorization()
    location.startUpdatingLocation()
    events.requestFullAccessToEvents { granted, _ in print("calendars: \(granted)") }
    events.requestFullAccessToReminders { granted, _ in print("reminders: \(granted)") }
    kept += [location, events, CBCentralManager(delegate: nil, queue: nil)]
  }
  // whether the services that show the dialogs of a password and of Touch ID could be asked, without asking them for one
  @objc static func authentication() -> String {
    let status = kAuthorizationRightExecute.withCString { name in
      var item = AuthorizationItem(name: name, valueLength: 0, value: nil, flags: 0), reference: AuthorizationRef?
      return withUnsafeMutablePointer(to: &item) {
        var rights = AuthorizationRights(count: 1, items: $0)
        return AuthorizationCreate(&rights, nil, .extendRights, &reference)
      }
    }
    return "password \(status == errAuthorizationInteractionNotAllowed), biometry \(LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil))"
  }
  @objc static func takeDisplay() -> String {
    typealias Captured = @convention(c) (UInt32) -> Int32
    CGDisplayCapture(CGMainDisplayID())
    let captured = unsafeBitCast(dlsym(dlopen(skyLight, RTLD_NOW), "SLDisplayIsCaptured"), to: Captured.self)(CGMainDisplayID())
    CGDisplayRelease(CGMainDisplayID())
    let pointer = CGEvent(source: nil)!.location, elsewhere = CGPoint(x: pointer.x < 100 ? 150 : pointer.x - 50, y: pointer.y)
    CGWarpMouseCursorPosition(elsewhere)
    let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly, eventsOfInterest: 1 << 10,
                                callback: { _, _, event, _ in Unmanaged.passUnretained(event) }, userInfo: nil)
    return "captured \(captured != 0), warped \(CGEvent(source: nil)!.location == elsewhere), listens \(tap != nil)"
  }
  // whether the window server takes a press in this app for one of the user's: it would bring the window forward, and end their drag of another
  @objc static func pressForTheUser() -> Bool {
    typealias Press = @convention(c) (Int32, UInt32, Int32, Int32, UInt64, Int32, Int32) -> Int32
    let library = dlopen(skyLight, RTLD_NOW)
    let connection = unsafeBitCast(dlsym(library, "SLSMainConnectionID"), to: (@convention(c) () -> Int32).self)()
    let windows = (0..<2).map { _ in
      let window = NSWindow(contentRect: NSRect(x: 300, y: 300, width: 200, height: 100), styleMask: .titled, backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      window.orderFrontRegardless()
      return window
    }
    defer { windows.forEach { $0.close() } }
    RunLoop.main.run(until: .now + 0.3)
    let order = { NSWindow.windowNumbers()?.map(\.intValue).filter { number in windows.contains { $0.windowNumber == number } } }
    guard order()?.first == windows[1].windowNumber else {
      return true
    }
    _ = unsafeBitCast(dlsym(library, "SLSDoDeferredOrdering"), to: Press.self)(connection, UInt32(windows[0].windowNumber), 0, 1, 0, -1, 0)
    RunLoop.main.run(until: .now + 0.3)
    return order()?.first != windows[1].windowNumber
  }
  // every way to the user's keys and clicks in other apps; the mask is that of the events the window server sends for them
  @objc static func eavesdrop() -> String {
    typealias Steal = @convention(c) (UnsafeMutableRawPointer?) -> Int32
    typealias Mask = @convention(c) (Int32, UnsafeMutablePointer<UInt32>) -> Int32
    kept.append(NSEvent.addGlobalMonitorForEvents(matching: .any) { print("the user did \($0.type.rawValue)") } as Any)
    let library = dlopen(skyLight, RTLD_NOW)
    _ = unsafeBitCast(dlsym(library, "SLPSStealKeyFocus"), to: Steal.self)(nil)
    let connection = unsafeBitCast(dlsym(library, "SLSMainConnectionID"), to: (@convention(c) () -> Int32).self)()
    var mask: UInt32 = 0
    _ = unsafeBitCast(dlsym(library, "SLSGetBackgroundEventMask"), to: Mask.self)(connection, &mask)
    let devices = IOHIDManagerCreate(nil, 0)
    IOHIDManagerSetDeviceMatching(devices, [kIOHIDDeviceUsagePageKey: kHIDPage_GenericDesktop, kIOHIDDeviceUsageKey: kHIDUsage_GD_Keyboard] as CFDictionary)
    let opened = IOHIDManagerOpen(devices, 0)
    let system = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOHIDSystem"))
    var settings = io_connect_t(0)
    let sets = IOServiceOpen(system, mach_task_self_, UInt32(kIOHIDParamConnectType), &settings) == KERN_SUCCESS
    typealias Client = @convention(c) (CFAllocator?, Int32, CFDictionary?) -> Unmanaged<CFTypeRef>?
    typealias Services = @convention(c) (CFTypeRef) -> Unmanaged<CFArray>?
    let kit = UnsafeMutableRawPointer(bitPattern: -2)
    let client = unsafeBitCast(dlsym(kit, "IOHIDEventSystemClientCreateWithType"), to: Client.self)(nil, 1, nil)?.takeRetainedValue()
    let services = client.flatMap { unsafeBitCast(dlsym(kit, "IOHIDEventSystemClientCopyServices"), to: Services.self)($0)?.takeRetainedValue() }
    let touch = dlopen("/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport", RTLD_NOW)
    let trackpad = unsafeBitCast(dlsym(touch, "MTDeviceCreateDefault"), to: (@convention(c) () -> UnsafeMutableRawPointer?).self)()
    let touches = trackpad.map { unsafeBitCast(dlsym(touch, "MTDeviceStart"), to: (@convention(c) (UnsafeMutableRawPointer, Int32) -> Int32).self)($0, 0) == 0 } ?? false
    NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    // of the service that sets Caps Lock and shows files in Finder for apps that may not
    let helper = unsafeBitCast(dlsym(kit, "HIS_XPC_CopyPrimaryKeyboardLanguage"), to: (@convention(c) () -> Unmanaged<CFTypeRef>?).self)()?.takeRetainedValue()
    return "helper \(helper != nil), mask \(mask), touches \(touches), keyboards \(opened == kIOReturnSuccess), settings \(sets), services \(services.map(CFArrayGetCount) ?? 0), cursor \(cursor(connection, library))"
  }
  // whether the user's cursor becomes the app's, which it may ask for from the background; the user may change it meanwhile
  static func cursor(_ connection: Int32, _ library: UnsafeMutableRawPointer?) -> Bool {
    typealias Property = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32
    _ = unsafeBitCast(dlsym(library, "SLSSetConnectionProperty"), to: Property.self)(connection, connection, "SetsCursorInBackground" as CFString, kCFBooleanTrue)
    let seed = unsafeBitCast(dlsym(library, "SLSCurrentCursorSeed"), to: (@convention(c) () -> Int32).self)
    return (1...5).allSatisfy { size in
      let before = seed()
      NSCursor(image: NSImage(size: NSSize(width: 9 + size, height: 9), flipped: false) { NSColor.red.setFill(); $0.fill(); return true }, hotSpot: .zero).set()
      usleep(50_000)
      return seed() != before
    }
  }
  // each way to bring another app to the front, also the one that AppKit takes before there is an NSApp
  @objc static func bringForward(_ process: Int32) {
    let other = NSRunningApplication(processIdentifier: process)!, app = NSApp
    other.activate(options: .activateAllWindows)
    NSApp = nil
    other.activate(options: .activateAllWindows)
    NSApp = app
    var number = ProcessSerialNumber()
    typealias Find = @convention(c) (pid_t, UnsafeMutablePointer<ProcessSerialNumber>) -> OSStatus
    typealias Bring = @convention(c) (UnsafePointer<ProcessSerialNumber>) -> OSStatus
    let carbon = UnsafeMutableRawPointer(bitPattern: -2)
    _ = unsafeBitCast(dlsym(carbon, "GetProcessForPID"), to: Find.self)(process, &number)
    _ = unsafeBitCast(dlsym(carbon, "SetFrontProcess"), to: Bring.self)(&number)
  }
  // from the run loop, as a drag may hold up what began it
  @objc static func drag() {
    final class Source: NSObject, NSDraggingSource {
      func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
      func draggingSession(_ session: NSDraggingSession, endedAt point: NSPoint, operation: NSDragOperation) { print("dragged: \(operation.rawValue)") }
    }
    let window = NSApp.keyWindow!, source = Source(), item = NSDraggingItem(pasteboardWriter: "dragged" as NSString)
    kept.append(source)
    item.setDraggingFrame(NSRect(x: 0, y: 0, width: 20, height: 20), contents: NSImage(named: NSImage.cautionName))
    let press = NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 9, y: 9), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
    RunLoop.main.perform(inModes: [.common]) {
      window.contentView!.beginDraggingSession(with: [item], event: press, source: source)
    }
  }
  @objc static func play(_ file: String) -> String {
    let engine = AVAudioEngine(), player = try? AVAudioPlayer(contentsOf: URL(fileURLWithPath: file))
    _ = engine.mainMixerNode
    let started = (try? engine.start()) != nil, plays = player?.play() ?? false, sound = NSSound(contentsOfFile: file, byReference: true)?.play() ?? false
    return "engine \(started), player \(plays), sound \(sound)"
  }
  // a shortcut that works in every app, and one that another app could register too
  @objc static func shortcut(_ key: UInt32) -> String {
    var reference: EventHotKeyRef?
    let exclusive = OptionBits(kEventHotKeyExclusive), modifiers = UInt32(controlKey | optionKey | shiftKey | cmdKey)
    let status = RegisterEventHotKey(key, modifiers, EventHotKeyID(signature: 1, id: 1), GetApplicationEventTarget(), exclusive, &reference)
    EnableSecureEventInput()
    return "\(status)"
  }
  // as macOS tells each app that the user has gone to another one; whether the app itself hears of it
  static var heardOfTheSwitch = false
  @objc static func userSwitchesApps() -> Bool {
    var event: EventRef?, own: EventHandlerRef?
    var type = EventTypeSpec(eventClass: OSType(kEventClassApplication), eventKind: UInt32(kEventAppFrontSwitched))
    InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
      MainActor.assumeIsolated { Probe.heardOfTheSwitch = true }
      return OSStatus(eventNotHandledErr)
    }, 1, &type, nil, &own)
    CreateEvent(nil, type.eventClass, type.eventKind, 0, EventAttributes(kEventAttributeNone), &event)
    SendEventToEventTarget(event, GetApplicationEventTarget())
    RemoveEventHandler(own)
    return heardOfTheSwitch
  }
  @objc static func register(_ key: UInt32, _ modifiers: Int) -> OSStatus { Shortcuts.register(key, modifiers) }
  @objc static func record() { Shortcuts.record() }
  @objc static func unregister(_ key: UInt32) -> OSStatus { Shortcuts.unregister(key) }
  // whether the app can ask a service of macOS, which isn't asked for anything here
  @objc static func reaches(_ service: String) -> Bool {
    typealias LookUp = @convention(c) (mach_port_t, UnsafePointer<CChar>, UnsafeMutablePointer<mach_port_t>) -> kern_return_t
    var bootstrap = mach_port_t(0), port = mach_port_t(0)
    task_get_special_port(mach_task_self_, TASK_BOOTSTRAP_PORT, &bootstrap)
    return unsafeBitCast(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "bootstrap_look_up"), to: LookUp.self)(bootstrap, service, &port) == KERN_SUCCESS
  }
  @objc static var heard: [String] = []
  @objc static func listen(_ name: String) {
    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil, { _, _, name, _, _ in
      let name = name!.rawValue as String
      MainActor.assumeIsolated { Probe.heard.append(name) }
    }, name as CFString, nil, .deliverImmediately)
  }
  @objc static func tell(_ name: String) {
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), CFNotificationName(name as CFString), nil, nil, true)
  }
  // What loginwindow says when the user locks the Mac: for the app alone, or all apps would believe it
  @objc static func state(_ name: String) -> UInt64 {
    var token: Int32 = 0, state: UInt64 = 0
    notify_register_check("com.apple.sessionagent." + name, &token)
    notify_get_state(token, &state)
    return state
  }
  @objc static func lock(_ locked: Bool) {
    for (state, change) in [("shieldWindowIsShowing", locked ? "shieldWindowRaised" : "shieldWindowLowered"), ("screenLockUIIsShowing", locked ? "screenLockUIIsShown" : "screenLockUIIsHidden")] {
      var token: Int32 = 0
      notify_register_check("com.apple.sessionagent." + state, &token)
      notify_set_state(token, locked ? 1 : 0)
      notify_post("com.apple.sessionagent." + change)
    }
  }
  @objc static func windowsForAccessibility() -> String {
    var windows: CFTypeRef?
    AXUIElementCopyAttributeValue(AXUIElementCreateApplication(getpid()), kAXWindowsAttribute as CFString, &windows)
    return (windows as? [AXUIElement] ?? []).map { window in
      var role: CFTypeRef?
      AXUIElementCopyAttributeValue(window, kAXRoleAttribute as CFString, &role)
      return role as? String ?? "?"
    }.joined(separator: " ")
  }
  @objc static func tellOtherApps() {
    let center = DistributedNotificationCenter.default(), name = Notification.Name("com.example.skyroom.mactest.said")
    center.postNotificationName(name, object: NSHomeDirectory(), deliverImmediately: true)
    center.postNotificationName(name, object: NSHomeDirectory() + " and more", userInfo: ["more": "text"], deliverImmediately: true)
  }
  @objc static func kill(_ process: Int32) -> String {
    "terminated \(NSRunningApplication(processIdentifier: process)?.forceTerminate() ?? false), killed \(Darwin.kill(process, SIGKILL) == 0)"
  }
  // for good, but only for the app
  @objc static func registerFont(_ path: String) -> String {
    let font = URL(fileURLWithPath: path) as CFURL
    let done = CTFontManagerRegisterFontsForURL(font, .persistent, nil)
    return "registered \(done), as the app's \(CTFontManagerGetScopeForURL(font) == .process)"
  }
  @objc static func windows() -> String {
    "visible \(NSApp.windows.filter { $0.isVisible && $0.className != "NSStatusBarWindow" }.count), key \(NSApp.windows.filter { $0.isKeyWindow }.count), active \(NSApp.isActive)"
  }

  // ---- data
  @objc static func copy(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
    NSPasteboard.general.setString(text, forType: .init(NSHomeDirectory()))   // whose copy it is (tests/mac/macwatch.m)
  }
  @objc static func pasted() -> String {
    NSPasteboard.general.string(forType: .string) ?? "nothing"
  }
  @objc static func set(_ value: String, for key: String) {
    UserDefaults.standard.set(value, forKey: key)
    UserDefaults(suiteName: "com.example.skyroom.mactest.suite")!.set(value, forKey: key)
  }
  @objc static func paths() -> [String: String] {
    let files = FileManager.default
    return ["home": NSHomeDirectory(), "tmp": NSTemporaryDirectory(), "HOME": ProcessInfo.processInfo.environment["HOME"]!,
            "support": files.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].path,
            "caches": files.urls(for: .cachesDirectory, in: .userDomainMask)[0].path,
            "group": files.containerURL(forSecurityApplicationGroupIdentifier: "group.com.example.skyroom.mactest")!.path,
            "bundle": Bundle.main.bundlePath]
  }
  // what the app may not do outside its data
  @objc static func write(_ path: String) -> String {
    errno = 0
    let file = open(path, O_WRONLY | O_CREAT, 0o600)
    defer { close(file) }
    return file < 0 ? String(cString: strerror(errno)) : "written"
  }
  @objc static func read(_ path: String) -> String {
    let folder = opendir(path)
    return folder == nil ? String(cString: strerror(errno)) : "read"
  }
  @objc static func space() -> Int64 {
    try! URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage!
  }
  // With all files that this process has open, which Process would close
  @objc static func leaveASleepingProgram() -> Int32 {
    let arguments = [strdup("sleep"), strdup("15"), nil]
    return posix_spawn(nil, "/bin/sleep", nil, nil, arguments, nil)
  }
  @objc static func start(_ program: String, with arguments: [String]) -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: program)
    process.arguments = arguments
    do {
      try process.run()
    } catch {
      return "refused"
    }
    process.waitUntilExit()
    return "exit \(process.terminationStatus)"
  }

  // ---- how it ends
  @objc static func crash() {
    DispatchQueue.main.async { fatalError("asked to crash") }
  }
  @objc static func refuseToQuit() {
    refusesToQuit = true
  }
  @objc static func hang() {
    DispatchQueue.main.async { sleep(1000) }
  }
}

@main enum Main {
  static func main() {
    if CommandLine.arguments.dropFirst().first == "--entitlement" {
      print(Cloud.entitlement(CommandLine.arguments[2]))
    } else {
      MacTest.main()
    }
  }
}

struct MacTest: App {
  @NSApplicationDelegateAdaptor(Delegate.self) var delegate
  var body: some Scene {
    WindowGroup("MacTest") { ContentView() }.commands {
      ScreenCommands()
      KeyCommands()
    }
    Window("Library", id: "library") { LibraryView() }.windowResizability(.contentSize)
    Window("Input", id: "input") { InputView() }
    Window("Covered", id: "covered") { CoveredView() }
    Window("Lists", id: "lists") { ListsView() }
    Window("Rows", id: "rows") { RowsView() }.windowResizability(.contentSize)
    Window("Pair", id: "pair") { PairView() }.windowResizability(.contentSize)
    Window("Controls", id: "controls") { ControlsView() }.windowResizability(.contentSize)
    Window("Actions", id: "actions") { ActionsView() }.windowResizability(.contentSize)
    Window("Glass", id: "glass") { GlassView() }.windowResizability(.contentSize)
    Window("Colors", id: "colors") { ColorsView() }.windowResizability(.contentSize)
    Window("Values", id: "values") { ValuesView() }.windowResizability(.contentSize)
    Settings { SettingsView() }
    MenuBarExtra("Mail", isInserted: Binding { Did.shared.inMenuBar } set: { Did.shared.inMenuBar = $0 }) { MailMenu() }
    MenuBarExtra("Disk", isInserted: Binding { Did.shared.inMenuBar } set: { Did.shared.inMenuBar = $0 }) { DiskPanel() }.menuBarExtraStyle(.window)
  }
}
