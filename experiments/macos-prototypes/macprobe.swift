import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import ScreenCaptureKit
import UniformTypeIdentifiers

func axAttr(_ el: AXUIElement, _ name: String) -> AnyObject? {
    var val: AnyObject?
    let err = AXUIElementCopyAttributeValue(el, name as CFString, &val)
    return err == .success ? val : nil
}

func axString(_ el: AXUIElement, _ name: String) -> String? {
    axAttr(el, name) as? String
}

func axChildren(_ el: AXUIElement) -> [AXUIElement] {
    (axAttr(el, kAXChildrenAttribute) as? [AXUIElement]) ?? []
}

func axParent(_ el: AXUIElement) -> AXUIElement? {
    guard let p = axAttr(el, kAXParentAttribute) else { return nil }
    return (p as! AXUIElement)
}

func axFrame(_ el: AXUIElement) -> CGRect? {
    guard let pv = axAttr(el, kAXPositionAttribute),
          let sv = axAttr(el, kAXSizeAttribute) else {
        return nil
    }
    var pt = CGPoint.zero
    var sz = CGSize.zero
    AXValueGetValue(pv as! AXValue, .cgPoint, &pt)
    AXValueGetValue(sv as! AXValue, .cgSize, &sz)
    return CGRect(origin: pt, size: sz)
}

func findElement(_ root: AXUIElement, where pred: (AXUIElement) -> Bool) -> AXUIElement? {
    if pred(root) { return root }
    for c in axChildren(root) {
        if let found = findElement(c, where: pred) {
            return found
        }
    }
    return nil
}

func savePNG(_ image: CGImage, to path: String) -> Bool {
    let url = URL(fileURLWithPath: path)
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        return false
    }
    CGImageDestinationAddImage(dest, image, nil)
    return CGImageDestinationFinalize(dest)
}

func captureWindows(for pid: pid_t, outPrefix: String) async {
    do {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        let wins = content.windows.filter { $0.owningApplication?.processID == pid && $0.isOnScreen && $0.frame.width > 50 && $0.frame.height > 50 }
        print("SCK onScreen windows: \(wins.count)")
        for (idx, w) in wins.enumerated() {
            let filter = SCContentFilter(desktopIndependentWindow: w)
            let cfg = SCStreamConfiguration()
            cfg.width = Int(w.frame.width * 2)
            cfg.height = Int(w.frame.height * 2)
            cfg.scalesToFit = false
            cfg.showsCursor = false
            let img = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
            let outPath = "\(outPrefix)-win\(idx).png"
            _ = savePNG(img, to: outPath)
            print("  captured win[\(idx)] \"\(w.title ?? "")\" \(Int(w.frame.width))x\(Int(w.frame.height)) layer=\(w.windowLayer) -> \(outPath)")
        }
    } catch {
        print("SCK ERROR: \(error)")
    }
}

@main
struct MacProbe {
    static func main() async {
        _ = NSApplication.shared
        _ = CGMainDisplayID()
        let args = CommandLine.arguments
        guard args.count >= 3 else { exit(2) }
        let pid = pid_t(args[1])!
        let outPrefix = args[2]
        let doDrive = args.contains("--drive")

        let frontBefore = NSWorkspace.shared.frontmostApplication?.localizedName ?? "nil"
        print("Frontmost BEFORE: \(frontBefore)")

        let appEl = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appEl, 3.0)

        var wins: [AXUIElement] = []
        for _ in 0..<30 {
            if let w = axAttr(appEl, kAXWindowsAttribute) as? [AXUIElement], !w.isEmpty {
                wins = w
                break
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        print("AXWindows count: \(wins.count)")
        guard let mainWin = wins.first else { exit(1) }

        if doDrive {
            // 1. Resize window via AXSize!
            var newSize = CGSize(width: 960, height: 600)
            let sizeVal = AXValueCreate(.cgSize, &newSize)!
            let re = AXUIElementSetAttributeValue(mainWin, kAXSizeAttribute as CFString, sizeVal)
            print("AXResize -> 960x600 err=\(re.rawValue)")

            // 2. Click Increment x2
            if let btn = findElement(mainWin, where: { axString($0, "AXIdentifier") == "incrementButton" }) {
                _ = AXUIElementPerformAction(btn, kAXPressAction as CFString)
                try? await Task.sleep(nanoseconds: 100_000_000)
                _ = AXUIElementPerformAction(btn, kAXPressAction as CFString)
                print("AXPress incrementButton x2 OK")
            }

            // 3. Fill text field
            if let tf = findElement(mainWin, where: { axString($0, "AXIdentifier") == "filterField" }) {
                _ = AXUIElementSetAttributeValue(tf, kAXValueAttribute as CFString, "Andor" as CFTypeRef)
                print("AXSetValue filterField='Andor' OK")
            }

            // 4. Switch segmented control to "Table" (desc == "Table")
            if let seg = findElement(mainWin, where: {
                axString($0, kAXRoleAttribute) == "AXRadioButton" &&
                (axString($0, kAXTitleAttribute) == "Table" || axString($0, kAXDescriptionAttribute) == "Table")
            }) {
                let e = AXUIElementPerformAction(seg, kAXPressAction as CFString)
                print("AXPress segmented 'Table' -> err=\(e.rawValue)")
            }

            // 5. Select "Calendar" in sidebar (walk up to AXRow!)
            if let cal = findElement(mainWin, where: {
                axString($0, kAXRoleAttribute) == "AXStaticText" && axString($0, kAXValueAttribute) == "Calendar"
            }) {
                var cur: AXUIElement? = cal
                while let node = cur {
                    if axString(node, kAXRoleAttribute) == "AXRow" {
                        let e = AXUIElementSetAttributeValue(node, kAXSelectedAttribute as CFString, kCFBooleanTrue)
                        print("Sidebar AXRow 'Calendar' select -> err=\(e.rawValue)")
                        break
                    }
                    cur = axParent(node)
                }
            }

            // 6. Open app's own Settings via AXMenuBar (skip Apple menu at index 0!)
            if let menuBar = axAttr(appEl, kAXMenuBarAttribute) {
                let items = axChildren(menuBar as! AXUIElement)
                print("AXMenuBar top-level menus: \(items.map { axString($0, kAXTitleAttribute) ?? "?" })")
                for menu in items.dropFirst() {
                    if let settingsItem = findElement(menu, where: {
                        let t = axString($0, kAXTitleAttribute) ?? ""
                        return t.hasPrefix("Settings") || t.hasPrefix("Nastavení")
                    }) {
                        let e = AXUIElementPerformAction(settingsItem, kAXPressAction as CFString)
                        print("AXMenuBar app Settings press -> err=\(e.rawValue)")
                        break
                    }
                }
            }

            try? await Task.sleep(nanoseconds: 500_000_000)

            let frontAfter = NSWorkspace.shared.frontmostApplication?.localizedName ?? "nil"
            print("Frontmost AFTER: \(frontAfter) (changed=\(frontAfter != frontBefore))")

            if let updatedWins = axAttr(appEl, kAXWindowsAttribute) as? [AXUIElement] {
                print("AXWindows AFTER count: \(updatedWins.count)")
                for (i, w) in updatedWins.enumerated() {
                    print("  win[\(i)] title=\"\(axString(w, kAXTitleAttribute) ?? "")\" frame=\(String(describing: axFrame(w)))")
                }
            }

            for id in ["sectionTitle", "modeLabel", "statusLabel"] {
                if let el = findElement(mainWin, where: { axString($0, "AXIdentifier") == id }) {
                    print("  \(id) = \(axString(el, kAXValueAttribute) ?? "nil")")
                }
            }
        }

        await captureWindows(for: pid, outPrefix: outPrefix)
    }
}
