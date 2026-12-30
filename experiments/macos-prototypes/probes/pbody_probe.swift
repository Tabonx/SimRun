import DeveloperToolsSupport
import SwiftUI

// Check @_spi or private symbols in DeveloperToolsSupport / SwiftUI
let p = Preview("Hi") { Text("Hello") }
let m = Mirror(reflecting: p)
for c in m.children {
    print("Preview.\(c.label ?? "?") =", type(of: c.value))
    if c.label == "dataSource" {
        let m2 = Mirror(reflecting: c.value)
        for c2 in m2.children {
            print("  dataSource.\(c2.label ?? "?") =", type(of: c2.value))
            let m3 = Mirror(reflecting: c2.value)
            for c3 in m3.children {
                if c3.label == "structure" {
                    let m4 = Mirror(reflecting: c3.value)
                    for c4 in m4.children {
                        let m5 = Mirror(reflecting: c4.value)
                        for c5 in m5.children {
                            print("    makeBody type =", type(of: c5.value))
                        }
                    }
                }
            }
        }
    }
}
