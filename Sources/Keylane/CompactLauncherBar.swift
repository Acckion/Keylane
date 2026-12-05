import SwiftUI
import KeylaneCore

enum CompactLauncherShortcut: String, CaseIterable {
    case files = "file-search"
    case snippets = "search-snippets"
    case clipboard

    var id: CommandID { CommandID(rawValue: rawValue) }
    var title: String {
        switch self {
        case .files: "搜索文件"
        case .snippets: "搜索文字片段"
        case .clipboard: "剪贴板历史"
        }
    }
    var symbol: String {
        switch self {
        case .files: "folder"
        case .snippets: "text.badge.plus"
        case .clipboard: "clipboard"
        }
    }
}

enum CompactLauncherButtonGeometry {
    static let diameter = VisualStyle.launcherTopInset
    static let pitch = diameter + 8

    static func offset(for index: Int) -> CGFloat {
        VisualStyle.launcherWidth - diameter - CGFloat(CompactLauncherShortcut.allCases.count - 1 - index) * pitch
    }

    static func shortcut(at point: CGPoint) -> CompactLauncherShortcut? {
        let radius = diameter / 2
        return CompactLauncherShortcut.allCases.enumerated().first { index, _ in
            let x = point.x - (offset(for: index) + radius)
            let y = point.y - radius
            return x * x + y * y <= radius * radius
        }?.element
    }
}

/// Keeps the text editor mounted while the search surface joins or separates from its shortcuts.
struct CompactLauncherBar<Search: View>: View, Animatable {
    let model: Model
    var separation: CGFloat
    let interactive: Bool
    @ViewBuilder let search: () -> Search

    var animatableData: CGFloat {
        get { separation }
        set { separation = newValue }
    }

    var body: some View {
        let layout = CompactLauncherLayout(separation: separation, interactive: interactive)
        let diameter = layout.diameter

        ZStack(alignment: .topLeading) {
            search().frame(width: layout.searchWidth)

            if layout.progress > 0 {
                ForEach(layout.buttons) { button in
                    Button {
                        model.runCommand(button.id, origin: .search, usageKey: button.id.rawValue)
                    } label: {
                        Circle()
                            .fill(Color.primary.opacity(0.035))
                            .frame(width: diameter, height: diameter)
                            .overlay {
                                Image(systemName: button.symbol)
                                    .font(.system(size: 20, weight: .medium))
                                    .opacity(button.glyphOpacity)
                                    .blur(radius: 5 * (1 - button.glyphOpacity))
                                    .allowsHitTesting(false)
                            }
                            .contentShape(.interaction, Circle())
                    }
                    .buttonStyle(.plain)
                    .help(button.title)
                    .accessibilityLabel(button.title)
                    .scaleEffect(button.scale)
                    .opacity(button.opacity)
                    .offset(x: button.offset)
                    .disabled(model.launcherModules?.isRegisteredCommandEnabled(button.id) == false)
                    .allowsHitTesting(interactive)
                    .accessibilityHidden(!interactive)
                }
            }
        }
        .frame(width: layout.width, height: diameter, alignment: .topLeading)
    }
}

/// Positions material and hit targets from the same compact progress.
private struct CompactLauncherLayout {
    let separation: CGFloat
    let interactive: Bool
    let diameter = CompactLauncherButtonGeometry.diameter
    let width = VisualStyle.launcherWidth
    var progress: CGFloat { range(separation, from: 0, to: 1) }
    var searchWidth: CGFloat {
        width - CGFloat(CompactLauncherShortcut.allCases.count) * CompactLauncherButtonGeometry.pitch * progress
    }
    var buttons: [ButtonLayout] {
        let shortcuts = CompactLauncherShortcut.allCases

        return shortcuts.enumerated().map { index, shortcut in
            let delay = CGFloat(index) * 0.12
            let travel = range(progress, from: 0.12 + delay, to: 0.82 + delay / 2)
            let target = CompactLauncherButtonGeometry.offset(for: index)
            let origin = min(width - diameter, searchWidth - diameter * 0.65)
            return ButtonLayout(
                id: shortcut.id, title: shortcut.title, symbol: shortcut.symbol,
                offset: origin + (target - origin) * travel, scale: 0.24 + 0.76 * travel,
                opacity: interactive
                    ? range(progress, from: 0.08 + delay, to: 0.25 + delay)
                    : range(progress, from: 0.39 + delay / 2, to: 0.72 + delay / 2),
                glyphOpacity: range(progress, from: 0.68 + delay / 2, to: 1)
            )
        }
    }

    struct ButtonLayout: Identifiable {
        let id: CommandID
        let title: String
        let symbol: String
        let offset: CGFloat
        let scale: CGFloat
        let opacity: CGFloat
        let glyphOpacity: CGFloat
    }

    func range(_ value: CGFloat, from start: CGFloat, to end: CGFloat) -> CGFloat {
        min(1, max(0, (value - start) / (end - start)))
    }
}

/// The main surface keeps its identity from the compact capsule to the expanded panel.
/// It lives behind the page canvas so horizontal navigation moves only its contents.
struct LauncherGlassSurface: View, Animatable {
    var separation: CGFloat
    let interactive: Bool
    let height: CGFloat
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var animatableData: CGFloat {
        get { separation }
        set { separation = newValue }
    }

    var body: some View {
        let layout = CompactLauncherLayout(separation: separation, interactive: interactive)
        let outline = RoundedRectangle(cornerRadius: layout.diameter / 2)
        let rimReveal = layout.range(height, from: layout.diameter, to: layout.diameter + 100)
        GlassEffectContainer(spacing: 12 * (1 - layout.range(layout.progress, from: 0.88, to: 1))) {
            ZStack(alignment: .topLeading) {
                CompactLauncherMaterial(shape: outline,
                                        width: layout.searchWidth, height: height, reduceTransparency: reduceTransparency)
                if layout.progress > 0 {
                    ForEach(layout.buttons) { button in
                        CompactLauncherMaterial(shape: Circle(), width: layout.diameter, height: layout.diameter,
                                                reduceTransparency: reduceTransparency)
                            .scaleEffect(button.scale)
                            .opacity(button.opacity)
                            .offset(x: button.offset)
                    }
                }
            }
            .frame(width: layout.width, height: height, alignment: .topLeading)
        }
        // Intensify the existing rim from inside the glass, never beyond the window mask.
        .overlay(alignment: .topLeading) {
            if !reduceTransparency && rimReveal > 0 {
                outline.strokeBorder(
                    LinearGradient(colors: [.white.opacity(0.24), .white.opacity(0.13), .white.opacity(0.08)],
                                   startPoint: .top, endPoint: .bottom),
                    lineWidth: 1
                )
                .frame(width: layout.searchWidth, height: height)
                .opacity(rimReveal)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Each compact control owns its fill; the enclosing frame stays transparent.
struct CompactLauncherMaterial<S: Shape>: View {
    let shape: S
    let width: CGFloat
    let height: CGFloat
    let reduceTransparency: Bool
    @Environment(\.keylaneTheme) private var theme
    var body: some View {
        shape.fill(reduceTransparency ? Color(nsColor: .windowBackgroundColor) : .clear)
            .frame(width: width, height: height)
            .overlay {
                if let theme, !theme.usesSystemMaterial {
                    ThemeBackgroundView(theme: theme).clipShape(shape)
                }
            }
            .glassEffect(reduceTransparency ? .identity : LauncherGlassMaterial.swiftUI, in: shape)
    }
}
