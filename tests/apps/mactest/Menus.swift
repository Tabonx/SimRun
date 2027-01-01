// A menu whose submenus are filled by their delegates, each in another way, and what these were asked for (tests/checks/mac-menus.js).
import AppKit

@MainActor class Filler: NSObject {
  static var calls: [String] = []
  var opened = false
  var name: String { String(className.split(separator: ".").last!) }
  func heard(_ call: String) { Self.calls.append("\(name) \(call)") }
  @objc func chosen(_ item: NSMenuItem) {
    heard("chose \(item.title)")
    did("chose \(item.title)" + (opened ? " before it closed" : ""))
  }
  func item(_ title: String, _ key: String = "") -> NSMenuItem {
    let item = NSMenuItem(title: title, action: #selector(chosen), keyEquivalent: key)
    item.target = self
    return item
  }
}
final class Updating: Filler, NSMenuDelegate {
  func menuNeedsUpdate(_ menu: NSMenu) {
    heard("fills")
    menu.items = [item("Updated", "j")]
  }
}
final class Counting: Filler, NSMenuDelegate {
  static var count = 3
  func numberOfItems(in menu: NSMenu) -> Int { Self.count }
  func menu(_ menu: NSMenu, update item: NSMenuItem, at index: Int, shouldCancel: Bool) -> Bool {
    heard("fills \(index)")
    item.title = "Counted \(index)"
    item.target = self
    item.action = #selector(chosen)
    item.keyEquivalent = index == 0 ? "i" : ""
    return index < 1   // the rest stays as it is
  }
}
final class OnlyCounting: Filler, NSMenuDelegate {
  func numberOfItems(in menu: NSMenu) -> Int { 1 }
}
final class Opening: Filler, NSMenuDelegate {
  func menuWillOpen(_ menu: NSMenu) {
    heard("opens")
    opened = true
    menu.items = [item("Opened", "y")]
  }
  func menuDidClose(_ menu: NSMenu) {
    heard("closes")
    opened = false
    menu.removeAllItems()
  }
}
final class Answering: Filler, NSMenuDelegate {
  func menuNeedsUpdate(_ menu: NSMenu) {
    heard("fills")
    menu.items = [item("Answered", "u")]
  }
  func menuHasKeyEquivalent(_ menu: NSMenu, for event: NSEvent, target: AutoreleasingUnsafeMutablePointer<AnyObject?>, action: UnsafeMutablePointer<Selector?>) -> Bool {
    guard event.charactersIgnoringModifiers == "u" else { return false }
    target.pointee = self
    action.pointee = #selector(answered)
    return true
  }
  @objc func answered() { heard("answers") }
}

extension Probe {
  static let fillers: [Filler & NSMenuDelegate] = [Updating(), Counting(), OnlyCounting(), Opening(), Answering()]
  @objc static func fillMenus() {
    let menu = NSMenu(title: "Filled")
    for filler in fillers {
      menu.addItem(withTitle: filler.name, action: nil, keyEquivalent: "").submenu = NSMenu(title: filler.name)
      menu.items.last!.submenu!.delegate = filler
    }
    NSApp.mainMenu!.addItem(withTitle: "Filled", action: nil, keyEquivalent: "").submenu = menu
  }
  @objc static func count(_ items: Int) { Counting.count = items }
  // what the delegates have heard since the last time
  @objc static func heardByFillers() -> String {
    defer { Filler.calls = [] }
    return Filler.calls.joined(separator: ", ")
  }
}
