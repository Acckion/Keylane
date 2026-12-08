import AppKit
import KeylaneCore
import SwiftUI

struct SettingsRevealRequest: Equatable {
    struct Command: Equatable {
        let page: String
        let id: CommandID
        let title: String
        let symbol: String
        let aliasKey: String
    }

    let itemID: String
    let command: Command?
    let occurrence = UUID()

    func needsContextualFallback(knownRows: Set<UUID>) -> Bool {
        command != nil && !knownRows.contains(occurrence)
    }

    init(command: Command) {
        self.itemID = "launcher-command:" + command.id.rawValue
        self.command = command
    }

    init(itemID: String) {
        self.itemID = itemID
        self.command = nil
    }
}

struct SettingsCommandRowPresence: PreferenceKey {
    static let defaultValue: Set<UUID> = []
    static func reduce(value: inout Set<UUID>, nextValue: () -> Set<UUID>) { value.formUnion(nextValue()) }
}

/// An asynchronous page can announce that it is still choosing its real
/// command rows, independently of whether provisional rows are shown.
struct SettingsCommandRowPending: PreferenceKey {
    static let defaultValue: Set<UUID> = []
    static func reduce(value: inout Set<UUID>, nextValue: () -> Set<UUID>) { value.formUnion(nextValue()) }
}

struct SettingsCommandReveal: ViewModifier {
    let request: SettingsRevealRequest
    @Environment(\.settingsCommandScroll) private var scroll
    @Environment(\.highlightedSettingsCommand) private var highlightedCommand

    func body(content: Content) -> some View {
        content
            .background(Color.accentColor.opacity(highlightedCommand == request.occurrence ? 0.19 : 0),
                        in: RoundedRectangle(cornerRadius: 8))
            .background {
                if let scroll, scroll.occurrence == request.occurrence {
                    SettingsCommandScrollAnchor(handler: scroll, kind: .row)
                }
            }
    }
}

/// Move the existing fixed-height viewport near a virtualized target so it
/// mounts the real row. Only the real row can acknowledge and highlight it.
struct SettingsCommandEstimatedAnchor: View {
    let request: SettingsRevealRequest
    let index: Int
    let rowHeight: CGFloat
    @Environment(\.displayScale) private var scale
    @Environment(\.settingsCommandScroll) private var scroll

    var body: some View {
        if let scroll, scroll.occurrence == request.occurrence {
            let stride = rowHeight + 1 / max(1, scale)
            SettingsCommandScrollAnchor(handler: scroll, kind: .estimate)
                .frame(width: 1, height: rowHeight)
                .offset(y: CGFloat(index) * stride)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

/// The container owns consumption across recycled native anchors.
final class SettingsCommandScrollSession {
    enum AnchorKind { case estimate, row }

    private(set) var occurrence: UUID?
    private var estimated = false
    private var completed = false

    func begin(_ occurrence: UUID?) {
        guard self.occurrence != occurrence else { return }
        self.occurrence = occurrence
        estimated = false
        completed = false
    }

    func allows(_ request: UUID, kind: AnchorKind) -> Bool {
        occurrence == request && !completed && (kind == .row || !estimated)
    }

    @discardableResult
    func accept(_ request: UUID, kind: AnchorKind) -> Bool {
        guard allows(request, kind: kind) else { return false }
        switch kind {
        case .estimate: estimated = true
        case .row: completed = true
        }
        return true
    }
}

struct SettingsCommandScrollHandler: Equatable {
    let occurrence: UUID
    let session: SettingsCommandScrollSession
    let didScroll: (UUID) -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.occurrence == rhs.occurrence && lhs.session === rhs.session
    }
}

/// Use the laid-out row in the native scroll view. A SwiftUI ID inside a lazy
/// list can be unavailable when the page is first opened.
private struct SettingsCommandScrollAnchor: NSViewRepresentable {
    let handler: SettingsCommandScrollHandler
    let kind: SettingsCommandScrollSession.AnchorKind

    func makeNSView(context: Context) -> AnchorView { AnchorView() }

    func updateNSView(_ view: AnchorView, context: Context) {
        let changed = view.handler != handler || view.kind != kind
        view.handler = handler
        view.kind = kind
        if changed { view.schedule() }
    }

    final class AnchorView: NSView {
        var handler: SettingsCommandScrollHandler?
        var kind: SettingsCommandScrollSession.AnchorKind = .row
        private var pending: UUID?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); schedule() }
        override func layout() { super.layout(); schedule() }

        func schedule() {
            guard let handler, handler.occurrence != pending, window != nil,
                  handler.session.allows(handler.occurrence, kind: kind) else { return }
            pending = handler.occurrence
            DispatchQueue.main.async { [weak self] in self?.scroll(handler) }
        }

        private func scroll(_ queued: SettingsCommandScrollHandler) {
            let request = queued.occurrence
            guard pending == request else { return }
            pending = nil
            guard handler == queued, queued.session.allows(request, kind: kind),
                  window != nil, bounds.height > 0, let scrollView = enclosingScrollView else { return }
            let clip = scrollView.contentView
            let row = convert(bounds, to: clip)
            guard row.height > 0, clip.bounds.height > 0 else { return }

            var proposed = clip.bounds
            proposed.origin.y += row.midY - clip.bounds.midY
            clip.scroll(to: clip.constrainBoundsRect(proposed).origin)
            scrollView.reflectScrolledClipView(clip)

            let visible = convert(bounds, to: clip).intersection(clip.bounds)
            guard !visible.isNull, visible.height >= min(row.height, clip.bounds.height) - 1,
                  queued.session.accept(request, kind: kind) else { return }
            if kind == .row { handler?.didScroll(request) }
        }
    }
}

extension EnvironmentValues {
    @Entry var settingsRevealRequest: SettingsRevealRequest? = nil
    @Entry var highlightedSettingsCommand: UUID? = nil
    @Entry var settingsCommandScroll: SettingsCommandScrollHandler? = nil
}

/// Owns the scrolling and navigation chrome for every settings destination.
/// The settings window applies toolbar styling outside the scrolling content.
struct SettingsPageContainer<Content: View>: View {
    private enum Anchor: Hashable { case top }

    let pageID: String
    let title: String
    let symbol: String
    let subtitle: String
    let target: SettingsRevealRequest?
    let showsHeader: Bool
    let centeredHeader: Bool
    var commandFallback: ((SettingsRevealRequest) -> AnyView)?
    @State private var availableCommandRows: Set<UUID> = []
    @State private var pendingCommandRows: Set<UUID> = []
    @State private var resolvedCommand: UUID?
    @State private var highlightedCommand: UUID?
    @ViewBuilder let content: () -> Content
    @Binding var headerScrolledAway: Bool
    @Environment(\.colorScheme) private var scheme

    init(pageID: String, title: String, symbol: String, subtitle: String, target: SettingsRevealRequest?, showsHeader: Bool = true, centeredHeader: Bool = false,
         headerScrolledAway: Binding<Bool>, commandFallback: ((SettingsRevealRequest) -> AnyView)? = nil,
         @ViewBuilder content: @escaping () -> Content) {
        self.pageID = pageID
        self.title = title
        self.symbol = symbol
        self.subtitle = subtitle
        self.target = target
        self.showsHeader = showsHeader
        self.centeredHeader = centeredHeader
        self._headerScrolledAway = headerScrolledAway
        self.content = content
        self.commandFallback = commandFallback
    }

    @State private var scrollSession = SettingsCommandScrollSession()
    @State private var armedCommand: UUID?
    @State private var scrolledCommand: UUID?

    private var commandOccurrence: UUID? { target?.command == nil ? nil : target?.occurrence }

    private var scrollHandler: SettingsCommandScrollHandler? {
        guard let armedCommand, armedCommand == commandOccurrence else { return nil }
        return SettingsCommandScrollHandler(occurrence: armedCommand, session: scrollSession) { occurrence in
            if scrollSession.occurrence == occurrence { scrolledCommand = occurrence }
        }
    }

    private func armScroll(_ occurrence: UUID?) {
        guard scrollSession.occurrence != occurrence || armedCommand != occurrence else { return }
        scrollSession.begin(occurrence)
        armedCommand = occurrence
        scrolledCommand = nil
        highlightedCommand = nil
        resolvedCommand = nil
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    Color.clear.frame(height: 0).accessibilityHidden(true).id(Anchor.top)
                    VStack(spacing: 16) {
                        if showsHeader {
                            SettingsPageHeader(pageID: pageID, title: title, symbol: symbol, subtitle: subtitle, centered: centeredHeader)
                                .onGeometryChange(for: Bool.self) {
                                    $0.frame(in: .scrollView).maxY <= 0
                                } action: { headerScrolledAway = $0 }
                        }
                        if let target, resolvedCommand == target.occurrence, !pendingCommandRows.contains(target.occurrence),
                           target.needsContextualFallback(knownRows: availableCommandRows), let commandFallback {
                            commandFallback(target)
                                .modifier(SettingsCommandReveal(request: target))
                        }
                        content().environment(\.settingsRevealRequest, target).id(pageID)
                    }
                    .environment(\.highlightedSettingsCommand, highlightedCommand)
                    .environment(\.settingsCommandScroll, scrollHandler)
                    .padding(.horizontal, 18).padding(.top, 14).padding(.bottom, 30)
                    .frame(maxWidth: 820).frame(maxWidth: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(scheme == .dark ? Color(white: 0.065) : Color(white: 0.965))
            .onChange(of: pageID) { _, _ in
                if target?.command == nil { proxy.scrollTo(Anchor.top, anchor: .top) }
            }
            .onPreferenceChange(SettingsCommandRowPresence.self) { availableCommandRows = $0 }
            .onPreferenceChange(SettingsCommandRowPending.self) { pendingCommandRows = $0 }
            .onAppear { armScroll(commandOccurrence) }
            .onDisappear { armScroll(nil) }
            .onChange(of: commandOccurrence, initial: true) { _, occurrence in armScroll(occurrence) }
            .onChange(of: target, initial: true) { _, value in
                if let value, value.command == nil { proxy.scrollTo(value.itemID, anchor: .center) }
            }
            .task(id: target?.occurrence) {
                guard let target, target.command != nil else { return }
                // Let the extension register its existing rows before showing the contextual fallback.
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled, scrollSession.occurrence == target.occurrence else { return }
                resolvedCommand = target.occurrence
            }
            .task(id: scrolledCommand) {
                guard let scrolledCommand, scrollSession.occurrence == scrolledCommand else { return }
                highlightedCommand = scrolledCommand
                try? await Task.sleep(for: .seconds(3))
                if !Task.isCancelled, scrollSession.occurrence == scrolledCommand, highlightedCommand == scrolledCommand {
                    highlightedCommand = nil
                }
            }
        }
    }
}
