@_private(sourceFile: "HRApp.swift") import HRApp
import SwiftUI

extension ContentView {
    @_dynamicReplacement(for: bannerText())
    func _new_bannerText() -> String {
        "HOT RELOADED LIVE!"
    }

    @_dynamicReplacement(for: bannerColor())
    func _new_bannerColor() -> Color {
        .green
    }
}
