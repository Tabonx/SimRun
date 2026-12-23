import SwiftUI

public struct Card: View {
    let title: String

    public init(_ title: String) {
        self.title = title
    }

    public var body: some View {
        Text("card \(title)")
            .modifier(Frame())
    }
}

struct Frame: ViewModifier {
    func body(content: Content) -> some View {
        content.padding(4)
    }
}
