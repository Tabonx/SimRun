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
       id == ident {
        return el
    }
    if el.responds(to: Selector(("accessibilityChildren"))),
       let kids = el.perform(Selector(("accessibilityChildren")))?.takeUnretainedValue() as? [AnyObject] {
        for k in kids { if let f = findAXByID(k, seen, ident) { return f } }
    }
    if let v = el as? NSView {
        for k in v.subviews { if let f = findAXByID(k, seen, ident) { return f } }
    }
    return nil
}

// Recursively reflect ANY SwiftUI.AccessibilityNode with Swift.Mirror to harvest all closure code pointers in the app binary!
func harvestAppCodePointers(_ value: Any, depth: Int, mainStart: UInt, mainEnd: UInt, seenObjs: NSMutableSet, out: inout [(path: String, ptr: UInt)], path: String) {
    if depth > 14 { return }
    let tname = "\(type(of: value))"
    // If value is a Swift closure (function type "(...) -> ..."), read its fnPtr (word 0) and capture context (word 1)!
    if tname.contains("->") {
        let words = withUnsafeBytes(of: value) { Array($0.bindMemory(to: UInt64.self)) }
        if !words.isEmpty {
            let fn = UInt(words[0])
            if fn >= mainStart && fn < mainEnd {
                out.append((path, fn))
            }
            // Also peek inside partial-apply heap context box (first 6 words after 16B header) for nested app closure pointers!
            if words.count >= 2, let ctx = UnsafeRawPointer(bitPattern: UInt(words[1])) {
                let ctxWords = ctx.bindMemory(to: UInt64.self, capacity: 8)
                for k in 2..<8 {
                    let w = UInt(ctxWords[k])
                    if w >= mainStart && w < mainEnd {
                        out.append((path + ".ctx[\(k)]", w))
                    }
                }
            }
        }
        return
    }

    if type(of: value) is AnyClass {
        let obj = value as AnyObject
        let key = NSValue(nonretainedObject: obj)
        if seenObjs.contains(key) { return }
        seenObjs.add(key)
    }

    let m = Mirror(reflecting: value)
    for child in m.children {
        let lbl = child.label ?? "_"
        if lbl == "parent" || lbl == "children" || lbl == "viewRendererHost" || lbl == "environment" || lbl == "relationshipScope" {
            continue
        }
        harvestAppCodePointers(child.value, depth: depth + 1, mainStart: mainStart, mainEnd: mainEnd, seenObjs: seenObjs, out: &out, path: "\(path).\(lbl)")
    }
}

func mainTextRange() -> (UInt, UInt, UInt) {
    let hdr = _dyld_get_image_header(0)!
    let slide = UInt(bitPattern: _dyld_get_image_vmaddr_slide(0))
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
    DispatchQueue.main.async {
        NSApp.setActivationPolicy(.accessory)
    }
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

            guard let w = NSApp.windows.first(where: { $0.isVisible && $0.frame.width > 200 }),
                  let cv = w.contentView else { exit(1) }

            let (tStart, tEnd, loadAddr) = mainTextRange()
            let binPath = String(cString: _dyld_get_image_name(0)!)

            for targetID in ["incrementButton", "resetButton", "sectionTitle"] {
                if let node = findAXByID(w, NSMutableSet(), targetID) {
                    var ptrs: [(path: String, ptr: UInt)] = []
                    harvestAppCodePointers(node, depth: 0, mainStart: tStart, mainEnd: tEnd, seenObjs: NSMutableSet(), out: &ptrs, path: targetID)
                    var uniqueAddrs: [UInt] = []
                    for item in ptrs where !uniqueAddrs.contains(item.ptr) { uniqueAddrs.append(item.ptr) }
                    fputs("=== Element #\(targetID) (\(type(of: node))) -> \(uniqueAddrs.count) app code ptr(s) ===\n", stderr)
                    if !uniqueAddrs.isEmpty {
                        let resolved = atosResolve(binary: binPath, loadAddr: loadAddr, addrs: uniqueAddrs)
                        for (addr, line) in zip(uniqueAddrs, resolved) {
                            fputs("  0x\(String(addr, radix: 16)) -> \(line)\n", stderr)
                        }
                    }
                } else {
                    fputs("=== Element #\(targetID) NOT FOUND ===\n", stderr)
                }
            }
            exit(0)
        }
    }
}
