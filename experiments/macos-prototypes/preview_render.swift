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
    guard let rawPtr = getsectiondata(header, "__TEXT", "__swift5_types", &size) else { return [] }
    let count = Int(size) / MemoryLayout<Int32>.size
    let offsets = UnsafeRawPointer(rawPtr).bindMemory(to: Int32.self, capacity: count)
    var found: [any PreviewRegistry.Type] = []
    for i in 0..<count {
        let fieldAddr = UnsafeRawPointer(offsets.advanced(by: i))
        let descAddr = fieldAddr.advanced(by: Int(offsets[i]))
        let kind = descAddr.load(as: UInt32.self) & 0x1F
        guard kind == 17 || kind == 16 else { continue }
        let accessFnField = descAddr.advanced(by: 12)
        let accessRel = Int(accessFnField.load(as: Int32.self))
        guard accessRel != 0 else { continue }
        typealias AccessFn = @convention(c) (Int) -> UnsafeRawPointer
        let fn = unsafeBitCast(accessFnField.advanced(by: accessRel), to: AccessFn.self)
        let type = unsafeBitCast(fn(0), to: Any.Type.self)
        if let reg = type as? any PreviewRegistry.Type { found.append(reg) }
    }
    return found
}

@MainActor
func extractView(from preview: Preview) -> AnyView? {
    func findMakeBody(_ v: Any, _ d: Int) -> Any? {
        if d > 12 { return nil }
        let tname = "\(type(of: v))"
        if tname.contains("ViewPreviewBody") && tname.contains("->") {
            return v
        }
        for c in Mirror(reflecting: v).children {
            if let r = findMakeBody(c.value, d + 1) { return r }
        }
        return nil
    }
    guard let makeBodyAny = findMakeBody(preview, 0) else { return nil }
    // makeBodyAny existential payload: (fnPtr, partialApplyContextPtr)
    // The partial apply box of `PreviewSource.viewSource(body:)` holds the captured `@MainActor () -> any View` at +0x10!
    let words = withUnsafeBytes(of: makeBodyAny) { Array($0.bindMemory(to: UInt64.self)) }
    guard let ctxPtr = UnsafeRawPointer(bitPattern: UInt(words[1])) else { return nil }
    let bodyClosure = ctxPtr.advanced(by: 16).load(as: (@MainActor () -> any View).self)
    return AnyView(bodyClosure())
}

@main
struct PreviewRunner {
    @MainActor
    static func main() {
        let dylibPath = CommandLine.arguments[1]
        let outDir = CommandLine.arguments[2]
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)

        guard dlopen(dylibPath, RTLD_NOW) != nil else {
            fputs("dlopen failed: \(String(cString: dlerror()))\n", stderr); exit(1)
        }
        var hdr: UnsafePointer<mach_header_64>?
        for i in 0..<_dyld_image_count() {
            if let n = _dyld_get_image_name(i), String(cString: n) == dylibPath {
                hdr = _dyld_get_image_header(i).withMemoryRebound(to: mach_header_64.self, capacity: 1) { $0 }
                break
            }
        }
        let registries = findPreviewRegistries(in: hdr!)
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
            let preview = try! reg.makePreview()
            let title = (Mirror(reflecting: preview).children.first { $0.label == "displayName" }?.value as? String) ?? "Preview-\(idx)"
            guard let view = extractView(from: preview) else {
                print("[\(idx)] \(title): failed")
                continue
            }
            for mode in ["dark", "light"] {
                app.appearance = NSAppearance(named: mode == "light" ? .aqua : .darkAqua)
                let host = NSHostingView(rootView: view)
                let fit = host.fittingSize
                let win = NSWindow(contentRect: NSRect(origin: .zero, size: CGSize(width: max(fit.width, 160), height: max(fit.height, 60))),
                                   styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
                win.titlebarAppearsTransparent = true
                win.titleVisibility = .hidden
                win.standardWindowButton(.closeButton)?.isHidden = true
                win.standardWindowButton(.miniaturizeButton)?.isHidden = true
                win.standardWindowButton(.zoomButton)?.isHidden = true
                win.contentView = host
                win.orderBack(nil)
                slsMove(cid, [win.windowNumber] as CFArray, space)
                RunLoop.main.run(until: Date().addingTimeInterval(0.15))

                var wid = UInt32(win.windowNumber)
                if let arr = slsCapture(cid, &wid, 1, 0)?.takeRetainedValue(), CFArrayGetCount(arr) > 0 {
                    let img = unsafeBitCast(CFArrayGetValueAtIndex(arr, 0), to: CGImage.self)
                    let outPath = "\(outDir)/preview-\(idx)-\(mode).png"
                    let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: outPath) as CFURL, UTType.png.identifier as CFString, 1, nil)!
                    CGImageDestinationAddImage(dest, img, nil)
                    CGImageDestinationFinalize(dest)
                    print("[\(idx)] \"\(title)\" [\(mode)] (\(reg.fileID):\(reg.line)) -> \(img.width)x\(img.height) \(outPath)")
                }
                win.close()
            }
        }
    }
}
