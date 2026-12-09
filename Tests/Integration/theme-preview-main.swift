import AppKit
import KeylaneCore
import SwiftUI
@testable import Keylane

@_cdecl("keylane_theme_preview_fixture_main")
@MainActor public func runThemePreviewFixture() -> Int32 {
    NSApplication.shared.setActivationPolicy(.prohibited)
    let state = ThemePreviewState()
    state.formChoice = "Orange"
    state.formText = "Fixture"
    for appearance in ThemeAppearance.allCases {
        guard let theme = ThemeDefinition.builtins.first(where: { $0.appearance == appearance }) else { return 2 }
        let host = NSHostingView(rootView: ThemePreview(theme: theme, state: state).frame(width: 420))
        host.frame.size = host.fittingSize
        guard host.bounds.width == 420, host.bounds.height > 200,
              let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return 3 }
        host.cacheDisplay(in: host.bounds, to: bitmap)
        print("PASS Theme Preview appearance \(appearance) rendered at \(host.bounds.size)")
    }
    guard state.formChoice == "Orange", state.formText == "Fixture" else { return 4 }
    state.notice("Local only")
    guard state.feedback?.message == "Local only" else { return 5 }
    print("PASS preview appearance changes keep the local draft; sample action updates preview state")
    return 0
}
