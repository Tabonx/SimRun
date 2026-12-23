import SwiftUI

@MainActor
func header(_ count: Int) -> some View {
    Text("\(count) books")
}

func about(_ version: Int = 1) -> String {
    "version \(version)"
}

struct Plain: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}
