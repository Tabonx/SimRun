import AppKit
import DeveloperToolsSupport
import ImageIO
import MachO
import SwiftUI
import UniformTypeIdentifiers

typealias CGSConnectionID = UInt32
typealias CGSSpaceID = UInt64

// SwiftUI.Preview.init wraps the user's `body: @MainActor () -> any View` closure INSIDE `makeBody`'s capture context!
// Let's check Mirror of `makeBody` OR invoke `makeBody` using its thick function pointer!
// Wait: in Swift on arm64, a closure `() -> StructOfSizeN` has context in x20 and indirect result in x8 if > 32 bytes, or returns in x0..x3!
// Let's check the size of `ViewPreviewBody` using `MemoryLayout` via existential!
// Even BETTER: SwiftUI's `makeBody` CAPTURED the `@MainActor () -> any View` closure in its Swift heap context object!
// Wait: can we just check `SwiftUI` for `ViewPreviewBody` or `PreviewSource` protocol?!
// Let's check `Preview.init` disassembly or `ViewPreviewBody` type metadata size/fields!

@_silgen_name("swift_getTypeByMangledNameInEnvironment")
func _getType(_ name: UnsafePointer<UInt8>, _ len: Int, _ env: UnsafeRawPointer?, _ args: UnsafeRawPointer?) -> Any.Type?

@MainActor
func inspectPreview(_ preview: Preview) -> AnyView? {
    // Walk mirror to find `makeBody`
    func findMakeBody(_ v: Any, _ d: Int) -> Any? {
        if d > 10 { return nil }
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
    // Look at the Swift existential box of makeBodyAny: (fnPtr, ctxPtr, _, metadata)
    // Wait: in Swift, `any PreviewSource` might already be a protocol in DeveloperToolsSupport!
    // First let's inspect the heap context of makeBodyAny!
    let words = withUnsafeBytes(of: makeBodyAny) { Array($0.bindMemory(to: UInt64.self)) }
    print("makeBodyAny existential words:", words.map { String(format: "0x%llx", $0) })
    // words[0] = fnPtr, words[1] = heapContextPtr!
    // In SwiftUI, `ViewPreviewBody` is returned by `fnPtr(context: x20)`.
    // Wait: what if `fnPtr` returns a 5-word `any View` (40 bytes -> indirect x8) or a 1-word class/box?
    // Let's check `dlsym` for `ViewPreviewBody` type metadata in SwiftUI!
    let handle = dlopen("/System/Library/Frameworks/SwiftUI.framework/SwiftUI", RTLD_LAZY)
    // Try finding ViewPreviewBody metadata via nm or dynamic lookup? Let's print the symbol of fnPtr via dladdr!
    var info = Dl_info()
    if dladdr(UnsafeRawPointer(bitPattern: UInt(words[0])), &info) != 0, let sname = info.dli_sname {
        print("fnPtr symbol:", String(cString: sname))
    }
    if handle != nil { dlclose(handle) }
    return nil
}

@main
struct TestP {
    @MainActor
    static func main() {
        let p = Preview("Hi") { Text("Hello") }
        _ = inspectPreview(p)
    }
}
