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

// Safely check if an address is readable in our process using vm_region_64!
func isReadable(_ addr: UInt) -> Bool {
    if addr < 0x100000000 || addr > 0x0000800000000000 || (addr & 7) != 0 { return false }
    var a: vm_address_t = addr
    var sz: vm_size_t = 0
    var info = vm_region_basic_info_data_64_t()
    var count = mach_msg_type_number_t(MemoryLayout<vm_region_basic_info_data_64_t>.size / MemoryLayout<Int32>.size)
    var obj: mach_port_t = 0
    let kr = withUnsafeMutablePointer(to: &info) { ptr in
        ptr.withMemoryRebound(to: Int32.self, capacity: Int(count)) {
            vm_region_64(mach_task_self_, &a, &sz, VM_REGION_BASIC_INFO_64, $0, &count, &obj)
        }
    }
    return kr == KERN_SUCCESS && a <= addr && (addr + 64) <= (a + sz) && (info.protection & VM_PROT_READ) != 0
}

func scanClosureBox(_ ptr: UInt, depth: Int, mainStart: UInt, mainEnd: UInt, visited: inout Set<UInt>, found: inout [UInt]) {
    if depth > 6 || visited.contains(ptr) || !isReadable(ptr) { return }
    visited.insert(ptr)
    let words = UnsafeRawPointer(bitPattern: ptr)!.bindMemory(to: UInt64.self, capacity: 12)
    for k in 0..<12 {
        let w = UInt(words[k])
        if w >= mainStart && w < mainEnd {
            if !found.contains(w) { found.append(w) }
        } else if k >= 2 && w > 0x100000000 && w < 0x0000800000000000 && (w & 7) == 0 {
            scanClosureBox(w, depth: depth + 1, mainStart: mainStart, mainEnd: mainEnd, visited: &visited, found: &found)
        }
    }
}

func harvest(_ value: Any, depth: Int, mainStart: UInt, mainEnd: UInt, seenObjs: NSMutableSet, visitedPtrs: inout Set<UInt>, found: inout [UInt]) {
    if depth > 14 { return }
    let tname = "\(type(of: value))"
    if tname.contains("->") {
        let words = withUnsafeBytes(of: value) { Array($0.bindMemory(to: UInt64.self)) }
        if !words.isEmpty {
            let fn = UInt(words[0])
            if fn >= mainStart && fn < mainEnd && !found.contains(fn) { found.append(fn) }
            if words.count >= 2 {
                scanClosureBox(UInt(words[1]), depth: 0, mainStart: mainStart, mainEnd: mainEnd, visited: &visitedPtrs, found: &found)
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
        harvest(c.value, depth: depth + 1, mainStart: mainStart, mainEnd: mainEnd, seenObjs: seenObjs, visitedPtrs: &visitedPtrs, found: &found)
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
                    var vptrs = Set<UInt>()
                    harvest(node, depth: 0, mainStart: tStart, mainEnd: tEnd, seenObjs: NSMutableSet(), visitedPtrs: &vptrs, found: &found)
                    fputs("=== Element #\(targetID) -> \(found.count) app closure ptr(s) ===\n", stderr)
                    if !found.isEmpty {
                        let resolved = atosResolve(binary: binPath, loadAddr: loadAddr, addrs: found)
                        for (addr, line) in zip(found, resolved) {
                            fputs("  0x\(String(addr, radix: 16)) -> \(line)\n", stderr)
                        }
                    }
                }
            }
            exit(0)
        }
    }
}
