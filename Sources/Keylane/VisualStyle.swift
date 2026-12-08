import AppKit
import SwiftUI
import KeylaneCore

/// Shared typography and symbol metrics for navigation and action rows.
enum VisualStyle {
    // The 36pt circular controls and capsules share a center with the 28pt window corner:
    // 28pt outer radius - 18pt control radius = 10pt inset.
    static let launcherCornerRadius: CGFloat = 28
    static let launcherControlDiameter: CGFloat = 36
    static let launcherWidth: CGFloat = 760
    static let launcherExpandedHeight: CGFloat = 470
    static let launcherEdgeInset: CGFloat = 10
    static let launcherTopInset: CGFloat = 61
    static let launcherBottomInset: CGFloat = 52
    static let rowText = Font.system(size: 14, weight: .regular)
    static let actionSymbol = Font.system(size: 15, weight: .regular)
    static let sectionText = Font.system(size: 12, weight: .medium)
    static let actionIconWidth: CGFloat = 18
    static let actionSpacing: CGFloat = 9
    static let selectionRadius: CGFloat = 10
}

/// Shared C material for the compact bar and floating panels.
enum LauncherGlassMaterial {
    static var tintColor: NSColor { NSColor.gray.withAlphaComponent(0.12) }
    static var swiftUI: Glass { .regular.tint(Color(nsColor: tintColor)) }
}

/// Keep clicks in the launcher, even when the hosting view is hit over empty
/// content. Window dragging is handled by LauncherPanel's explicit top strip.
final class LauncherHostingView<Content: View>: NSHostingView<Content> {
    override func scrollWheel(with event: NSEvent) {
        if !LauncherScrollRouting.route(event, from: self) { super.scrollWheel(with: event) }
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
}

/// An inert, full-surface SwiftUI hit target behind expanded launcher controls.
/// It must not be used for the transparent gaps between compact controls.
struct LauncherBackgroundHitTarget: View {
    var body: some View {
        Color.clear.contentShape(Rectangle()).onTapGesture {}.accessibilityHidden(true)
    }
}

/// Shared backing for floating Keylane panels. Keep glass at the window's root
/// so AppKit composites it as the window material.
final class LauncherGlassView: NSGlassEffectView {
    private var themeObserver: NSObjectProtocol?
    private func updateTheme() {
        let theme = ThemeStore.shared.theme(for: effectiveAppearance)
        tintColor = theme.usesSystemMaterial ? LauncherGlassMaterial.tintColor
            : (try? KeylaneCore.ThemeRGBA(theme.background.color))?.nsColor.withAlphaComponent(0.16)
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); updateTheme() }
    deinit { if let themeObserver { NotificationCenter.default.removeObserver(themeObserver) } }
    override init(frame: NSRect) {
        super.init(frame: frame)
        style = .regular
        updateTheme()
        themeObserver = NotificationCenter.default.addObserver(forName: .keylaneThemeChanged, object: ThemeStore.shared, queue: .main) { [weak self] _ in self?.updateTheme() }
        cornerRadius = VisualStyle.launcherCornerRadius
        wantsLayer = true
        layer?.cornerRadius = cornerRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        if #available(macOS 27.0, *), responds(to: NSSelectorFromString("setEffectIsInteractive:")) {
            setValue(false, forKey: "effectIsInteractive")
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// WindowServer needs ordinary backing pixels to target wheel events over
/// the expanded SwiftUI glass. The glass itself is composited separately.
final class LauncherInputBacking: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func accessibilityIsIgnored() -> Bool { true }
}

/// Overlay content may be clipped, but the material's optical rim must not be
/// clipped by an enclosing layer. Compact and expanded Launcher share this host.
final class LauncherGlassHostView: NSView {
    override func scrollWheel(with event: NSEvent) {
        if !LauncherScrollRouting.route(event, from: self) { super.scrollWheel(with: event) }
    }
    lazy var glass = LauncherGlassView(frame: .zero)
    private let contentClip = NSView()
    private let inputBacking = LauncherInputBacking()
    private let includesGlass: Bool
    private let canvasWidth: NSLayoutConstraint?
    private let canvasHeight: NSLayoutConstraint?

    init(content: NSView, canvasSize: NSSize? = nil, includesGlass: Bool = true) {
        self.includesGlass = includesGlass
        canvasWidth = canvasSize.map { content.widthAnchor.constraint(equalToConstant: $0.width) }
        canvasHeight = canvasSize.map { content.heightAnchor.constraint(equalToConstant: $0.height) }
        super.init(frame: .zero)
        // Keep any separate native backdrop out of the foreground clip.
        // The clip tracks native bounds while the fixed-size canvas stays top-aligned.
        wantsLayer = true
        layer?.masksToBounds = false
        contentClip.wantsLayer = true
        contentClip.layer?.cornerRadius = cornerRadius(canvasWidth: canvasSize?.width)
        contentClip.layer?.cornerCurve = .continuous
        contentClip.layer?.masksToBounds = true
        if includesGlass {
            addSubview(glass)
        } else {
            inputBacking.wantsLayer = true
            inputBacking.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.025).cgColor
            inputBacking.layer?.cornerCurve = .continuous
            inputBacking.isHidden = true
            addSubview(inputBacking)
        }
        addSubview(contentClip)
        contentClip.addSubview(content)
        for child in subviews {
            child.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                child.leadingAnchor.constraint(equalTo: self.leadingAnchor),
                child.trailingAnchor.constraint(equalTo: self.trailingAnchor),
                child.topAnchor.constraint(equalTo: self.topAnchor),
                child.bottomAnchor.constraint(equalTo: self.bottomAnchor)
            ])
        }
        // Clip and native glass follow the window. The hosting view stays top-aligned
        // at the final viewport height, so an intermediate resize does not resize its list.
        content.translatesAutoresizingMaskIntoConstraints = false
        if let canvasWidth, let canvasHeight {
            NSLayoutConstraint.activate([
                content.centerXAnchor.constraint(equalTo: contentClip.centerXAnchor),
                content.topAnchor.constraint(equalTo: contentClip.topAnchor),
                canvasWidth, canvasHeight
            ])
        } else {
            NSLayoutConstraint.activate([
                content.leadingAnchor.constraint(equalTo: contentClip.leadingAnchor),
                content.trailingAnchor.constraint(equalTo: contentClip.trailingAnchor),
                content.topAnchor.constraint(equalTo: contentClip.topAnchor),
                content.bottomAnchor.constraint(equalTo: contentClip.bottomAnchor)
            ])
        }
        updateInputBacking(canvasWidth: canvasSize?.width)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateInputBacking(canvasWidth: canvasWidth?.constant)
    }

    private func updateInputBacking(canvasWidth: CGFloat?) {
        guard !includesGlass else { return }
        let radius = cornerRadius(canvasWidth: canvasWidth)
        // Compact controls are separate capsules. Keep the gaps clear until the
        // actual native window grows (the resize timeline merges them first).
        let hidden = bounds.height <= radius * 2 + 0.5
        if inputBacking.isHidden != hidden { inputBacking.isHidden = hidden }
        if inputBacking.layer?.cornerRadius != radius {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            inputBacking.layer?.cornerRadius = radius
            CATransaction.commit()
        }
    }

    private func cornerRadius(canvasWidth: CGFloat?) -> CGFloat {
        if includesGlass { return VisualStyle.launcherCornerRadius }
        let scale = (canvasWidth ?? VisualStyle.launcherWidth) / VisualStyle.launcherWidth
        return VisualStyle.launcherTopInset / 2 * scale
    }

    func setCanvasSize(_ size: NSSize) {
        if canvasWidth?.constant != size.width {
            contentClip.layer?.cornerRadius = cornerRadius(canvasWidth: size.width)
            updateInputBacking(canvasWidth: size.width)
        }
        if let canvasWidth, canvasWidth.constant != size.width { canvasWidth.constant = size.width }
        if let canvasHeight, canvasHeight.constant != size.height { canvasHeight.constant = size.height }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}
