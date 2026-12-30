import AppKit
import ApplicationServices
import Darwin
import Foundation
import MachO

func findAXByID(_ el: AnyObject, _ seen: NSMutableSet, _ ident: String) -> AnyObject? {
    if seen.contains(el) { return nil }
    seen.add(el)
    if el.responds(to: Selector(("accessibilityIdentifier"))),
       let id = el.perform(Selector(("accessibilityIdentifier")))?.takeUnretainedValue() as? String,
       id == ident { return el }
    if el.responds(to: Selector(("accessibilityChildren"))),
       let kids = el.perform(Selector(("accessibilityChildren")))?.takeUnretainedValue() as? [AnyObject] {
        for k in kids { if let f = findAXByID(k, seen, ident) { return f } }
    }
    if let v = el as? NSView {
        for k in v.subviews { if let f = findAXByID(k, seen, ident) { return f } }
    }
    return nil
}

func safeChase(_ addr: UInt, depth: Int, mainStart: UInt, mainEnd: UInt, visited: inout Set<UInt>, found: inout [UInt]) {
    if depth > 8 || visited.contains(addr) || addr < 0x100000000 || addr > 0x0000800000000000 || (addr & 7) != 0 { return }
    visited.insert(addr)
    guard let p = UnsafeRawPointer(bitPattern: addr) else { return }
    let msz = malloc_size(p)
    if msz < 16 { return }
    let nwords = min(msz / 8, 24)
    let ws = p.bindMemory(to: UInt64.self, capacity: nwords)
    for k in 0..<nwords {
        let w = UInt(ws[k])
        if w >= mainStart && w < mainEnd {
            if !found.contains(w) { found.append(w) }
        } else if k >= 2 && w > 0x100000000 && w < 0x0000800000000000 && (w & 7) == 0 {
            safeChase(w, depth: depth + 1, mainStart: mainStart, mainEnd: mainEnd, visited: &visited, found: &found)
        }
    }
}

func dumpNodeTree(_ value: Any, depth: Int, mainStart: UInt, mainEnd: UInt, seenObjs: NSMutableSet, found: inout [UInt]) {
    if depth > 14 { return }
    let tname = "\(type(of: value))"
    if tname.contains("->") {
        let words = withUnsafeBytes(of: value) { Array($0.bindMemory(to: UInt64.self)) }
        if !words.isEmpty {
            let fn = UInt(words[0])
            if fn >= mainStart && fn < mainEnd && !found.contains(fn) { found.append(fn) }
            if words.count >= 2 {
                var vset = Set<UInt>()
                safeChase(UInt(words[1]), depth: 0, mainStart: mainStart, mainEnd: mainEnd, visited: &vset, found: &found)
            }
        }
        return
    }
    if type(of: value) is AnyClass {
        let key = NSValue(nonretainedObject: value as AnyObject)
        if seenObjs.contains(key) { return }
        seenObjs.add(key)
    }
    for c in Mirror(reflecting: value).children {
        let lbl = c.label ?? "_"
        if lbl == "parent" || lbl == "children" || lbl == "viewRendererHost" || lbl == "environment" || lbl == "relationshipScope" { continue }
        dumpNodeTree(c.value, depth: depth + 1, mainStart: mainStart, mainEnd: mainEnd, seenObjs: seenObjs, found: &found)
    }
}

func mainTextRange() -> (UInt, UInt, UInt) {
    let hdr = _dyld_get_image_header(0)!
    var sz: UInt = 0
    let text = getsectiondata(hdr.withMemoryRebound(to: mach_header_64.self, capacity: 1) { $0 }, "__TEXT", "__text", &sz)!
    let start = UInt(bitPattern: text)
    return (start, start + sz, UInt(bitPattern: hdr))
}

func atosResolve(binary: String, loadAddr: UInt, addrs: [UInt]) -> [String] {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/atos")
    p.arguments = ["-o", binary, "-l", String(format: "0x%lx", loadAddr)] + addrs.map { String(format: "0x%lx", $0) }
    let pipe = Pipe()
    p.standardOutput = pipe
    try? p.run()
    p.waitUntilExit()
    let s = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    return s.split(separator: "\n").map(String.init)
}

@_cdecl("run_source_finder")
public func runSourceFinder() {
    DispatchQueue.main.async { NSApp.setActivationPolicy(.accessory) }
    NotificationCenter.default.addObserver(forName: NSApplication.didFinishLaunchingNotification, object: nil, queue: .main) { _ in
        for w in NSApp.windows {
            w.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
            w.orderBack(nil)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            if NSApp.responds(to: Selector(("accessibilitySetValue:forAttribute:"))) {
                _ = NSApp.perform(Selector(("accessibilitySetValue:forAttribute:")), with: NSNumber(value: true), with: "AXEnhancedUserInterface")
            }
            let selfApp = AXUIElementCreateApplication(getpid())
            var tw: AnyObject?
            AXUIElementCopyAttributeValue(selfApp, kAXWindowsAttribute as CFString, &tw)

            guard let w = NSApp.windows.first(where: { $0.isVisible && $0.frame.width > 200 }) else { exit(1) }
            let (tStart, tEnd, loadAddr) = mainTextRange()
            let binPath = String(cString: _dyld_get_image_name(0)!)

            for targetID in ["incrementButton", "resetButton"] {
                if let node = findAXByID(w, NSMutableSet(), targetID) {
                    var found: [UInt] = []
                    dumpNodeTree(node, depth: 0, mainStart: tStart, mainEnd: tEnd, seenObjs: NSMutableSet(), found: &found)
                    fputs("=== ELEMENT #\(targetID) -> SOURCE LOCATIONS (\(found.count)) ===\n", stderr)
                    if !found.isEmpty {
                        for (a, l) in zip(found, atosResolve(binary: binPath, loadAddr: loadAddr, addrs: found)) {
                            fputs("  0x\(String(a, radix: 16)) -> \(l)\n", stderr)
                        }
                    }
                }
            }
            exit(0)
        }
    }
}
