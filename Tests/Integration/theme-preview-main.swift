import AppKit
import KeylaneCore
import SwiftUI
@testable import Keylane

@_cdecl("keylane_theme_preview_fixture_main")
@MainActor public func runThemePreviewFixture() -> Int32 {
    NSApplication.shared.setActivationPolicy(.prohibited)
    if ProcessInfo.processInfo.environment["KEYLANE_THEME_PREVIEW_SAMPLE"] == "1" {
        return sampleThemePreview()
    }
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

// These samples measure in-process AppKit layout and bitmap drawing only.
@MainActor private func sampleThemePreview() -> Int32 {
    func descendants(of view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap { descendants(of: $0) }
    }
    func elapsed(since start: UInt64) -> Double {
        Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
    }
    func percentile(_ values: [Double], _ fraction: Double) -> Double {
        let sorted = values.sorted()
        return sorted[max(0, Int(ceil(fraction * Double(sorted.count))) - 1)]
    }

    for appearance in ThemeAppearance.allCases {
        guard let theme = ThemeDefinition.builtins.first(where: { $0.appearance == appearance }) else { return 2 }
        var mounts: [Double] = []
        var scrolling: [Double] = []
        var travel: CGFloat = 0
        for index in 0..<8 {
            let result: Bool = autoreleasepool {
                let start = DispatchTime.now().uptimeNanoseconds
                let state = ThemePreviewState()
                state.formChoice = "Orange"
                state.formText = "Fixture"
                let host = NSHostingView(rootView: ThemePreview(theme: theme, state: state).frame(width: 420))
                host.frame.size = host.fittingSize
                let window = NSPanel(contentRect: NSRect(origin: .init(x: -20_000, y: -20_000), size: host.frame.size),
                    styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
                window.contentView = host
                window.setFrameOrigin(.init(x: -20_000, y: -20_000))
                window.orderBack(nil)
                defer { window.orderOut(nil); window.contentView = nil }
                host.layoutSubtreeIfNeeded()
                guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return false }
                host.cacheDisplay(in: host.bounds, to: bitmap)
                mounts.append(elapsed(since: start))
                guard index == 7 else { return true }
                let candidates = descendants(of: host).compactMap { $0 as? NSScrollView }
                guard let scroll = candidates.max(by: { $0.contentView.documentRect.height < $1.contentView.documentRect.height }) else {
                    print("Theme Preview sampler found no native scroll view")
                    return false
                }
                let range = scroll.contentView.documentRect.height - scroll.documentVisibleRect.height
                guard range >= 100 else {
                    print("Theme Preview sampler found only \(range) points of scroll range")
                    return false
                }
                let startingY = scroll.documentVisibleRect.minY
                for step in 1...48 {
                    let y = CGFloat(step <= 24 ? step : 48 - step) / 24 * range
                    let start = DispatchTime.now().uptimeNanoseconds
                    scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.origin.x,
                                                          y: scroll.contentView.documentRect.minY + y))
                    scroll.reflectScrolledClipView(scroll.contentView)
                    host.layoutSubtreeIfNeeded()
                    host.cacheDisplay(in: host.bounds, to: bitmap)
                    scrolling.append(elapsed(since: start))
                    travel = max(travel, abs(scroll.documentVisibleRect.minY - startingY))
                }
                if travel < range * 0.8 { print("Theme Preview sampler moved only \(travel) out of \(range) points") }
                return travel >= range * 0.8
            }
            guard result else { return 6 }
        }
        print(String(format: "THEME_PREVIEW_SAMPLE appearance=%@ width=420 mounts=8 first_mount_ms=%.2f repeat_median_ms=%.2f scroll_samples=48 scroll_median_ms=%.2f scroll_p95_ms=%.2f displacement_pt=%.1f",
                     appearance.rawValue, mounts[0], percentile(Array(mounts.dropFirst()), 0.5),
                     percentile(scrolling, 0.5), percentile(scrolling, 0.95), Double(travel)))
    }
    return 0
}
