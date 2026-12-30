import AppKit
import DeveloperToolsSupport
import ImageIO
import MachO
import SwiftUI
import UniformTypeIdentifiers

typealias CGSConnectionID = UInt32
typealias CGSSpaceID = UInt64

func findPreviewRegistries(in header: UnsafePointer<mach_header_64>) -> [any PreviewRegistry.Type] {
    var size: UInt = 0
    guard let rawPtr = getsectiondata(header, "__TEXT", "__swift5_types", &size) else {
        return []
    }
    let count = Int(size) / MemoryLayout<Int32>.size
    let offsets = UnsafeRawPointer(rawPtr).bindMemory(to: Int32.self, capacity: count)
    var found: [any PreviewRegistry.Type] = []

    for i in 0..<count {
        let fieldAddr = UnsafeRawPointer(offsets.advanced(by: i))
        let rel = Int(offsets[i])
        let descAddr = fieldAddr.advanced(by: rel)
        let flags = descAddr.load(as: UInt32.self)
        let kind = flags & 0x1F
        guard kind == 17 || kind == 16 else { continue }
        let accessFnField = descAddr.advanced(by: 12)
        let accessRel = Int(accessFnField.load(as: Int32.self))
        guard accessRel != 0 else { continue }
        let accessFnPtr = accessFnField.advanced(by: accessRel)
        typealias AccessFn = @convention(c) (Int) -> UnsafeRawPointer
        let fn = unsafeBitCast(accessFnPtr, to: AccessFn.self)
        let metadata = fn(0)
        let type = unsafeBitCast(metadata, to: Any.Type.self)
        if let reg = type as? any PreviewRegistry.Type {
            found.append(reg)
        }
    }
    return found
}

@MainActor
func extractView(from preview: Preview) -> AnyView? {
    func walk(_ value: Any, depth: Int) -> AnyView? {
        if depth > 14 { return nil }
        if let f = value as? @MainActor () -> AnyView { return f() }
        if let f = value as? () -> AnyView { return f() }
        if let view = value as? any View {
            return AnyView(view)
        }
        // Dump structure once
        if let fn = value as? @MainActor () throws -> any View {
            if let v = try? fn() { return AnyView(v) }
        }
        if let fn = value as? () throws -> any View {
            if let v = try? fn() { return AnyView(v) }
        }
        if let fn = value as? @MainActor () -> any View {
            return AnyView(fn())
        }
        if let fn = value as? () -> any View {
            return AnyView(fn())
        }
        let m = Mirror(reflecting: value)
        for child in m.children {
            if let v = walk(child.value, depth: depth + 1) {
                return v
            }
        }
        return nil
    }
    return walk(preview, depth: 0)
}

@main
struct PreviewRunner {
    @MainActor
    static func main() {
        guard CommandLine.arguments.count >= 3 else {
            fputs("Usage: preview_runner <dylib> <outDir>\n", stderr)
            exit(2)
        }
        let dylibPath = CommandLine.arguments[1]
        let outDir = CommandLine.arguments[2]

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)

        guard dlopen(dylibPath, RTLD_NOW) != nil else {
            fputs("dlopen failed: \(String(cString: dlerror()))\n", stderr)
            exit(1)
        }

        var targetHeader: UnsafePointer<mach_header_64>?
        for i in 0..<_dyld_image_count() {
            if let name = _dyld_get_image_name(i), String(cString: name) == dylibPath {
                targetHeader = _dyld_get_image_header(i).withMemoryRebound(to: mach_header_64.self, capacity: 1) { $0 }
                break
            }
        }
        guard let hdr = targetHeader else {
            fputs("Could not locate loaded image\n", stderr)
            exit(1)
        }

        let registries = findPreviewRegistries(in: hdr)
        print("Discovered \(registries.count) #Preview(s) in \(dylibPath):")

        let sl = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW)
        let slsMain = unsafeBitCast(dlsym(sl, "SLSMainConnectionID"), to: (@convention(c) () -> CGSConnectionID).self)
        let slsSpaceCreate = unsafeBitCast(dlsym(sl, "SLSSpaceCreate"), to: (@convention(c) (CGSConnectionID, Int32, CFDictionary?) -> CGSSpaceID).self)
        let slsSpaceDestroy = unsafeBitCast(dlsym(sl, "SLSSpaceDestroy"), to: (@convention(c) (CGSConnectionID, CGSSpaceID) -> Void).self)
        let slsMove = unsafeBitCast(dlsym(sl, "SLSMoveWindowsToManagedSpace"), to: (@convention(c) (CGSConnectionID, CFArray, CGSSpaceID) -> Void).self)
        let slsCapture = unsafeBitCast(dlsym(sl, "SLSHWCaptureWindowList"), to: (@convention(c) (CGSConnectionID, UnsafeMutablePointer<UInt32>, Int32, UInt32) -> Unmanaged<CFArray>?).self)

        let cid = slsMain()
        let space = slsSpaceCreate(cid, 1, nil)
        defer { slsSpaceDestroy(cid, space) }

        for (idx, reg) in registries.enumerated() {
            do {
                let preview = try reg.makePreview()
                let m = Mirror(reflecting: preview)
                let title = (m.children.first { $0.label == "displayName" }?.value as? String) ?? "Preview-\(idx)"
                print("  [\(idx)] \"\(title)\" (\(reg.fileID):\(reg.line))")
                print("      Preview fields:", m.children.map { "\($0.label ?? "?"):\(type(of: $0.value))" })
                if let view = extractView(from: preview) {
                    let host = NSHostingView(rootView: view)
                    let fit = host.fittingSize
                    let size = CGSize(width: max(fit.width, 200), height: max(fit.height, 80))
                    let win = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                                       styleMask: [.titled, .fullSizeContentView],
                                       backing: .buffered, defer: false)
                    win.titlebarAppearsTransparent = true
                    win.titleVisibility = .hidden
                    win.contentView = host
                    win.orderBack(nil)
                    slsMove(cid, [win.windowNumber] as CFArray, space)
                    RunLoop.main.run(until: Date().addingTimeInterval(0.15))

                    var wid = UInt32(win.windowNumber)
                    if let arr = slsCapture(cid, &wid, 1, 0)?.takeRetainedValue(),
                       CFArrayGetCount(arr) > 0 {
                        let img = unsafeBitCast(CFArrayGetValueAtIndex(arr, 0), to: CGImage.self)
                        let outPath = "\(outDir)/preview-\(idx).png"
                        let url = URL(fileURLWithPath: outPath)
                        if let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) {
                            CGImageDestinationAddImage(dest, img, nil)
                            CGImageDestinationFinalize(dest)
                            print("      RENDERED \(img.width)x\(img.height) -> \(outPath)")
                        }
                    }
                    win.close()
                } else {
                    print("      Could not extract View directly; dumping source mirror:")
                    if let src = m.children.first(where: { $0.label == "dataSource" })?.value {
                        let sm = Mirror(reflecting: src)
                        func dumpM(_ v: Any, _ d: Int) {
                            let mm = Mirror(reflecting: v)
                            print(String(repeating: "  ", count: d) + "\(type(of: v)) [\(mm.displayStyle.map { "\($0)" } ?? "none")]")
                            for c in mm.children {
                                print(String(repeating: "  ", count: d+1) + "\(c.label ?? "_"): \(type(of: c.value))")
                                if d < 10 { dumpM(c.value, d+2) }
                            }
                        }
                        dumpM(src, 3)
                    }
                }
            } catch {
                print("  [\(idx)] ERROR: \(error)")
            }
        }
    }
}
