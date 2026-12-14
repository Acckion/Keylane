import SwiftUI
import AppKit
import Combine
import KeylaneCore

@Observable
private final class LauncherSwipeMotion {
    var offset: CGFloat = 0
}

private struct LauncherSwipeOffset: ViewModifier {
    let motion: LauncherSwipeMotion
    var spacing: CGFloat = 0
    var isSettled = false

    func body(content: Content) -> some View {
        content.offset(x: isSettled ? 0 : motion.offset + spacing)
    }
}

/// Store the already-built content so frame updates change its presentation,
/// without evaluating the launcher's search and navigation body again.
private struct LauncherFrameLayer<Content: View, Output: View>: View {
    let resize: LauncherResizePresentation
    let content: Content
    let transform: (Content, LauncherResizePresentation) -> Output

    var body: some View { transform(content, resize) }
}

private extension View {
    func launcherFrameLayer<Output: View>(_ resize: LauncherResizePresentation,
        transform: @escaping (Self, LauncherResizePresentation) -> Output) -> some View {
        LauncherFrameLayer(resize: resize, content: self, transform: transform)
    }

    func launcherFrameFade(_ resize: LauncherResizePresentation) -> some View {
        launcherFrameLayer(resize) { content, geometry in
            content.opacity(Model.launcherBackdropOpacity(at: geometry.height))
        }
    }

    func launcherResultsFade(_ resize: LauncherResizePresentation) -> some View {
        launcherFrameLayer(resize) { content, geometry in
            // Keep results visible until the native window is nearly folded.
            let remaining = geometry.height - VisualStyle.launcherTopInset
            let opacity = min(1, max(0, remaining / VisualStyle.launcherBottomInset))
            return content.opacity(opacity)
        }
    }

    func launcherViewportBottom(_ resize: LauncherResizePresentation) -> some View {
        launcherFrameLayer(resize) { content, geometry in
            content.offset(y: geometry.height - VisualStyle.launcherExpandedHeight)
        }
    }
}

struct Launcher: View {
    let model: Model
    @StateObject private var observation: ViewObservation
    @StateObject private var modifiers = LauncherModifiers()
    @State private var selection = LauncherResultSelection()
    @State private var lastHighlightedResultID: CommandID?
    @State private var selectionQuery = ""
    @State private var pageRevision = 0
    @State private var presentation = LauncherPagePresentation()
    @State private var pageHistory = LauncherPageHistory()
    @State private var presentedModuleActivation: LauncherModuleRegistry.Activation?
    private var moduleActivation: LauncherModuleRegistry.Activation? {
        model.launcherModules?.activation(forPage: model.pageID)
    }
    @State private var surfaceMounted = false
    @State private var pageSwipeMotion = LauncherSwipeMotion()
    @State private var pageSwipeNeighbor: PageID?
    @State private var pageSwipeDirection = 1
    @State private var swipeFiles: [SpotlightFile]?
    @State private var swipeClips: [ClipItem]?
    @State private var pageSwipeTransition: UUID?
    @State private var pageSwipeAwaitingContent = false
    @State private var pageSwipePreviewOpacity = 1.0
    @State private var dispatchedQuery: String?
    private var launcherVisible: Bool { presentation.visible }
    private var page: LauncherPage? { model.activeLauncherPage }
    private var showsFileResults: Bool { page?.contentPlacement == .fileResults }
    private var showsReadingDetail: Bool { page?.contentPlacement == .readingDetail }
    private var showsRecentFiles: Bool {
        showsFileResults && model.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    private var loading: AnyPublisher<Bool, Never>? {
        if model.pageID == .root {
            return model.searchesFilesHere ? model.fileSearch.$isSearching.eraseToAnyPublisher() : nil
        }
        return page?.loading
    }

    @State private var fileType = "all"
    @State private var nearFileEnd = false
    private enum Menu { case application, actions, filter, sort }
    @State private var menu: Menu?
    @State private var inlineEmojiTarget: (query: String, range: NSRange)?
    private var actions: Bool { menu == .actions }
    private var appMenu: Bool { menu == .application }
    private var filterOpen: Bool { menu == .filter || menu == .sort }
    private var sortBinding: Binding<Bool> {
        Binding(get: { menu == .sort }, set: { open in
            closeMenus()
            if open { menu = .sort }
        })
    }
    private var filterBinding: Binding<Bool> {
        Binding(get: { menu == .filter }, set: { open in
            closeMenus()
            if open { menu = .filter }
        })
    }
    @State private var mainSearchQuery = ""
    @State private var mainSearchSelection = LauncherResultSelection()
    @State private var mainSearchExpanded = false
    @State private var actionQuery = ""
    @State private var actionSelectionID: String?
    @State private var menuContext: LauncherPagePresentation.ActionContext?
    @State private var focusToken = 0
    @State private var rootQuerySelection: SearchFieldSelectionRequest?
    @State private var submenus = LauncherActionSelection.SubmenuPath()
    private var submenuPath: [String] { submenus.ids }
    @State private var submenuCloseCallbacks: [String: () -> Void] = [:]
    @State private var argumentTarget: LauncherAction.ArgumentForm?
    @State private var argumentFocusRequest = 0
    @State private var editingArguments: InlineTarget?
    @State private var inlineDraft = InlineArgumentDraft()
    @State private var argumentText = ""
    @State private var argumentPickerOpen = false
    @FocusState private var argumentsFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    init(model: Model) {
        self.model = model
        _observation = StateObject(wrappedValue: ViewObservation([
            ViewObservation.changes(model.aiInteraction.$rootTab),
            ViewObservation.changes(model.aiInteraction.$rootFallback),
            ViewObservation.changes(model.aiSettings.$state),
            ViewObservation.changes(model.$pageID),
            ViewObservation.changes(model.$query),
            ViewObservation.changes(model.scripts.$rootArgumentScript),
            ViewObservation.changes(model.$appearance),
            ViewObservation.changes(model.$interfaceSize),
            ViewObservation.changes(model.$windowMode),
            ViewObservation.changes(model.$compactExpanded),
            ViewObservation.changes(model.footerFeedback.$current),
            ViewObservation.changes(model.$favorites),
            ViewObservation.changes(model.$favoriteOrder),
            ViewObservation.changes(model.$aliases),
            ViewObservation.changes(model.$bindings),
            ViewObservation.changes(model.$usage),
            ViewObservation.changes(model.$excluded),
            ViewObservation.changes(model.$runningPaths),
            ViewObservation.changes(model.$navigation),
            ViewObservation.changes(model.$rootSearchSensitivity),
            ViewObservation.changes(model.$rootFileContentSearch),
            ViewObservation.changes(model.$fileResults),
            ViewObservation.changes(model.fileSearch.$isSearching),
            ViewObservation.changes(model.fileSearch.$namesReady),
            ViewObservation.changes(model.fileSearch.$hasMoreFiles),
            ViewObservation.changes(model.fileSearch.$browsingDirectory),
            ViewObservation.changes(model.fileSearch.$directorySort),
            ViewObservation.changes(model.$fileSearchStatus),
            ViewObservation.changes(model.fileSearch.$options.map { [$0.enabled, $0.searchFromLauncher] })
        ]))
    }

    private var rows: [Entry] {
        if showsFileResults { return model.fileEntries(ofType: fileType) }
        return model.pageID == .root && launcherVisible ? model.displayedRootCommands : []
    }
    // A sparse filter may leave no scrollable rows to request the next page.
    private var filePageDemand: Int? {
        guard showsFileResults, launcherVisible, model.fileSearch.hasMoreFiles,
              nearFileEnd || (fileType != "all" && !model.fileSearch.isSearching && rows.count < 20) else { return nil }
        return model.fileResults.count
    }

    private var selectionIsCurrent: Bool {
        presentation.page == model.pageID && selectionQuery == model.query
    }

    private var rootScriptArguments: ScriptCommand? {
        model.pageID == .root ? model.scripts.rootArgumentScript : nil
    }

    private func selectionIndex(in results: [Entry]) -> Int? {
        guard selectionIsCurrent else { return nil }
        return selection.index(in: results, identifiedBy: \.commandID)
    }

    private func actionable(_ row: Entry) -> Bool {
        row.detail != "File" || model.fileSearch.canActivateFile(row.id, for: model.query)
    }

    private func firstSelectable(_ results: [Entry]) -> CommandID? {
        guard let first = results.first, actionable(first) else { return nil }
        return first.commandID
    }

    private func resetResultSelection(to restored: LauncherResultSelection = .init()) {
        selectionQuery = model.query
        selection = restored
        selection.selectDefault(firstSelectable(rows))
    }

    private func activateResult(_ id: CommandID, selectOnly: Bool = false) {
        guard selectionIsCurrent, let row = rows.first(where: { $0.commandID == id }), actionable(row) else { return }
        endInline()
        if rootScriptArguments != nil { model.scripts.cancelRootArguments() }
        selection.id = id
        if !selectOnly { performRootEntry(row) }
    }

    private var launcherSurface: some View {
        let results = rows
        let selectedIndex = selectionIndex(in: results)
        let showsSearchBar = argumentTarget == nil && page?.contentPlacement != .form && page?.contentPlacement != .conversation
        let typeFilterAvailable = showsSearchBar && showsTypeFilter
        let resize = model.launcherResize
        let compactSurface = resize.isCompactSurface
        let compactMode = model.windowMode == "compact"
        let scale = model.interfaceScale
        let split = compactSurface && model.isCompact
        let isRoot = model.pageID == .root && launcherVisible
        let waiting = results.isEmpty && !model.query.isEmpty && (model.rootSearchPending ||
            (model.searchesFilesHere && (model.fileSearch.isSearching || model.fileSearch.lastPublishedQuery != model.query)))
        let preview = isRoot && (waiting || (compactMode && compactSurface && model.query.isEmpty))
        let previous = preview && !model.query.isEmpty ? model.lastDisplayedRootMatch : nil
        let showingFiles = showsFileResults && launcherVisible
        let fileQueryPending = (isRoot || showingFiles) && model.searchesFilesHere &&
            ((model.fileSearch.isSearching && !model.fileSearch.namesReady) || model.fileSearch.lastPublishedQuery != model.query)
        let retained = isRoot && fileQueryPending ? model.lastDisplayedRootMatch : nil
        let displayRows = preview ? (previous?.rows ?? model.rootSuggestions) : (retained?.rows ?? results)
        let showingPriorFiles = showingFiles && model.fileSearch.lastPublishedQuery != model.query
        let displayIndex: Int?
        if preview {
            displayIndex = lastHighlightedResultID.flatMap { id in displayRows.firstIndex { $0.commandID == id } } ?? displayRows.indices.first
        } else if (showingFiles || isRoot), fileQueryPending, selectedIndex == nil {
            displayIndex = lastHighlightedResultID.flatMap { id in results.firstIndex { $0.commandID == id } } ?? results.indices.first
        } else if (isRoot || showingFiles) && (!selectionIsCurrent || selection.id == nil), firstSelectable(results) != nil {
            displayIndex = results.indices.first
        } else {
            displayIndex = selectedIndex
        }
        let rootRow = (isRoot || showingFiles) ? displayIndex.map { displayRows[$0] } : nil
        return ZStack(alignment: .top) {
            Group {
                if let target = argumentTarget { argumentEditor(target) }
                else if model.pageID == .root && launcherVisible {
                    rootCommandList(displayRows, selectedIndex: displayIndex,
                                    previewQuery: preview ? (previous?.query ?? "") : nil,
                                    retainedFiles: retained?.retainedCount ?? 0, retainedQuery: retained?.fileQuery)
                        .frame(height: VisualStyle.launcherExpandedHeight, alignment: .top)
                        .opacity(compactSurface ? 0 : 1)
                        .allowsHitTesting(!preview && !compactSurface)
                        .accessibilityHidden(preview || compactSurface)
                }
                else if compactSurface { Color.clear }
                else {
                    if showsFileResults {
                        ResultDetailLayout(hasResults: !results.isEmpty) {
                            commandList(results, selectedIndex: displayIndex,
                                        previewQuery: fileQueryPending ? model.fileSearch.lastPublishedQuery : nil)
                                .allowsHitTesting(!showingPriorFiles)
                                .accessibilityHidden(showingPriorFiles)
                        } detail: {
                            FileSearchDetail(url: displayIndex.map { URL(fileURLWithPath: results[$0].id) })
                        } emptyState: {
                            if model.fileSearch.isSearching || (fileType != "all" && model.fileSearch.hasMoreFiles) {
                                Text(showsRecentFiles ? "正在载入最近使用的文件…" : "正在搜索文件…")
                                    .font(VisualStyle.rowText).foregroundStyle(.secondary)
                            } else {
                                VStack(spacing: 12) {
                                    let filtered = fileType != "all" && !model.fileResults.isEmpty
                                    ResultDetailEmptyState(title: showsRecentFiles ? "最近使用" : "没有匹配结果",
                                                           message: filtered ? "没有符合当前类型的文件。" : model.fileSearchStatus)
                                    if !filtered {
                                        Button("选择搜索文件夹…", systemImage: "folder") {
                                            model.chooseFileSearchFolder(returnToLauncher: true)
                                        }.buttonStyle(ContentActionButtonStyle())
                                    }
                                }
                            }
                        }
                    } else if let page, let content = page.content {
                        Group {
                            switch page.contentPlacement {
                            case .underChrome: content()
                            case .readingDetail:
                                ScrollView {
                                    content()
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.horizontal, 20)
                                        .padding(.bottom, VisualStyle.launcherEdgeInset)
                                }
                                .launcherScrollInsets()
                                .launcherScrollEdgeFade()
                            case .form, .conversation:
                                content()
                                    .environment(\.conversationInputEnabled, menu == nil)
                                    .environment(\.conversationInputFocusToken, focusToken)
                            case .inset, .fileResults:
                                content().padding(.top, VisualStyle.launcherTopInset).padding(.bottom, VisualStyle.launcherBottomInset)
                            }
                        }.id(moduleActivation?.id)
                    }
                }
            }
            .launcherResultsFade(resize)
            if !compactSurface && page?.fullBleed != true { VStack(spacing: 0) {
                if showsSearchBar {
                    ChromeBlur().frame(height: VisualStyle.launcherTopInset)
                        .mask(LinearGradient(stops: [.init(color: .black.opacity(0.85), location: 0),
                                                     .init(color: .black.opacity(0.7), location: 0.48),
                                                     .init(color: .clear, location: 1)],
                                             startPoint: .top, endPoint: .bottom))
                }
                Spacer(minLength: 0)
                ChromeBlur().frame(height: 78)
                    .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black.opacity(0.55), location: 0.5), .init(color: .black.opacity(0.8), location: 1)], startPoint: .top, endPoint: .bottom))
                    .launcherViewportBottom(resize)
            }.launcherFrameFade(resize).allowsHitTesting(false) }
            // Keep the search field interactive while the blur's full-window spacer is inert.
            if showsSearchBar { VStack(spacing: 0) {
                launcherSearchBar(compactSurface: compactSurface)
                Spacer(minLength: 0)
            } }
            if actions || appMenu || filterOpen { Color.clear.contentShape(Rectangle()).onTapGesture { closeMenus() } }
            if resize.showsFooter {
                footer(rootRow: rootRow, preview: preview || (rootRow?.detail == "File" && fileQueryPending)).frame(maxHeight: .infinity, alignment: .bottom)
                    .launcherViewportBottom(resize)
                    .launcherFrameFade(resize)
            }
            if typeFilterAvailable {
                typeFilter.frame(maxWidth: .infinity, alignment: .topTrailing)
                    .padding(VisualStyle.launcherEdgeInset)
                    .launcherFrameLayer(resize) { content, geometry in
                        // Keep the filter inactive until the shortcuts have merged and the filter is fully visible.
                        let opacity = !compactMode ? 1 : geometry.merge < 1 ? 0
                            : min(1, Model.launcherBackdropOpacity(at: geometry.height) * 2)
                        return content.opacity(opacity).allowsHitTesting(opacity == 1).accessibilityHidden(opacity < 1)
                    }
            }
            if let insertion = inlineEmojiTarget {
                Color.clear.contentShape(Rectangle()).onTapGesture { closeMenus() }
                EmojiInlinePicker(controller: model.emoji, navigation: model.navigation, choose: { glyph in
                    if model.query == insertion.query, let target = Range(insertion.range, in: model.query) {
                        model.query.replaceSubrange(target, with: glyph)
                    }
                    closeMenus()
                }, dismiss: closeMenus)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .padding(.leading, 48)
                .padding(.top, VisualStyle.launcherTopInset)
            }
        }
        .modifier(LauncherSwipeOffset(motion: pageSwipeMotion))
        .opacity(pageSwipeAwaitingContent ? 1 - pageSwipePreviewOpacity : 1)
        .overlay(alignment: .topLeading) {
            if let pageSwipeNeighbor {
                pageSwipePreview(pageSwipeNeighbor)
                    .frame(width: VisualStyle.launcherWidth, height: VisualStyle.launcherExpandedHeight)
                    .modifier(LauncherSwipeOffset(motion: pageSwipeMotion,
                                                  spacing: CGFloat(pageSwipeDirection) * pageSwipeStride,
                                                  isSettled: pageSwipeAwaitingContent))
                    .opacity(pageSwipePreviewOpacity)
            }
        }
        .frame(width: VisualStyle.launcherWidth, height: VisualStyle.launcherExpandedHeight, alignment: .top)
        .clipped()
        .overlay(alignment: .top) {
            if launcherVisible, argumentTarget == nil, let loading {
                WindowLoadingIndicator(loading: loading).id(model.pageID)
            }
        }
        .overlay(alignment: .bottomLeading) {
            if page?.contentPlacement == .conversation, menu == nil, let feedback = model.footerFeedback.current {
                LauncherFooterFeedbackControl(feedback: feedback, presenter: model.footerFeedback, title: feedback.label) {
                    model.footerFeedback.clear()
                }
                .frame(width: LauncherFooterFeedbackLabel.width(for: feedback),
                       height: VisualStyle.launcherControlDiameter)
                .modifier(LauncherMenuSurface(open: false, tint: feedback.style.color.opacity(0.16)))
                .padding(.horizontal, VisualStyle.launcherEdgeInset)
                .padding(.bottom, VisualStyle.launcherBottomInset + 6)
                .launcherViewportBottom(resize)
            }
        }
        .background {
            if !compactSurface { LauncherBackgroundHitTarget() }
        }
        .modifier(CreationPickerMenuHost())
        .launcherFrameLayer(resize) { content, geometry in
            content.background(alignment: .top) {
                LauncherGlassSurface(separation: split ? 1 : 1 - geometry.merge,
                                     interactive: split, height: geometry.height)
                    .animation(compactBarSpring(split: split), value: split)
            }
        }
        .scaleEffect(scale)
        .frame(width: VisualStyle.launcherWidth * scale, height: VisualStyle.launcherExpandedHeight * scale)
        .scrollIndicators(.visible, axes: .vertical)

        .animation(reduceMotion ? nil : .smooth(duration: 0.20), value: actions)
        .animation(reduceMotion ? nil : .smooth(duration: 0.20), value: appMenu)
        .background {
            if rootScriptArguments == nil {
                Button("") { toggleMenu(application: false) }.keyboardShortcut("k", modifiers: .command).hidden().accessibilityHidden(true)
                Button("") { closeMenus(); model.runCommand(.init(rawValue: "settings"), origin: .menu) }.keyboardShortcut(",", modifiers: .command).hidden().accessibilityHidden(true)
            }
            if let page {
                ForEach(LauncherPage.ReturnKey.allCases, id: \.self) { key in
                    if page.returnBindings.contains(key), key != .plain || menu == nil {
                        Button("") { submitReturn(key, on: page.id) }
                            .keyboardShortcut(key.shortcut)
                            .hidden().accessibilityHidden(true)
                    }
                }
            }
            if rootScriptArguments == nil {
                pageMenuShortcuts
                ForEach(0..<(preview ? 0 : min(10, results.count)), id: \.self) { index in
                    Button("") { activateResult(results[index].commandID) }.keyboardShortcut(KeyEquivalent(Character(String((index + 1) % 10))), modifiers: .command).hidden().accessibilityHidden(true)
                }
            }
        }
        .modifier(LauncherFilterAvailability(available: typeFilterAvailable, open: filterOpen,
                                             dismiss: closeMenus))
        .onChange(of: rootRow?.commandID, initial: true) { _, id in
            if !preview { lastHighlightedResultID = id }
        }
        .onChange(of: firstSelectable(results), initial: true) { _, first in
            if selectionIsCurrent {
                selection.selectDefault(first)
                if isRoot {
                    selection.preferCommand(over: Set(results.filter { $0.rankingKind == .file }.map(\.commandID)), first: first)
                }
            }
        }
        .onChange(of: results.first?.isFallback == true ? results.map(\.commandID) : []) { _, _ in
            // An async match or a settings change may replace the selected fallback.
            if selectionIsCurrent, selectionIndex(in: results) == nil {
                selection.id = firstSelectable(results)
            }
        }
        .onChange(of: showsRecentFiles ? results.map(\.commandID) : []) { _, ids in
            if showsRecentFiles, selectionIsCurrent, let selected = selection.id, !ids.contains(selected) {
                selection.id = firstSelectable(results)
            }
        }
        .keylaneTheme(backgroundOpacity: 0)
        .preferredColorScheme(model.colorScheme)
        .environment(\.launcherScrollTopRequest, model.launcherScrollTopRequest)
    }

    private var observedSurface: some View {
        Group {
            if surfaceMounted {
                launcherSurface
            } else {
                Color.clear
            }
        }
        .task(id: launcherVisible ? model.pageID : nil) {
            guard launcherVisible, !showsFileResults else { return }
            let files = await model.fileSearch.recentForLauncherSwipe()
            if !Task.isCancelled { swipeFiles = files }
        }
        .task(id: launcherVisible && !model.isCompact) {
            guard launcherVisible, !model.isCompact else { return }
            let clips = await model.clipboard.recentForLauncherSwipe()
            if !Task.isCancelled { swipeClips = clips }
        }
        .task(id: launcherVisible) {
            guard !launcherVisible, surfaceMounted, model.pageID == .root || showsFileResults else { return }
            // Keep fast hotkey toggles warm. The outer view retains query,
            // selection and page state independently of the rendered surface.
            do { try await Task.sleep(for: .seconds(2)) }
            catch { return }
            // Secondary pages keep their own scroll and editing state.
            guard !launcherVisible, model.pageID == .root || showsFileResults else { return }
            surfaceMounted = false
        }
        .task(id: pageSwipeReadyToReveal ? pageSwipeTransition : nil) {
            guard pageSwipeReadyToReveal, let transition = pageSwipeTransition else { return }
            // Give the result selection update a turn before revealing the active page.
            await Task.yield()
            guard !Task.isCancelled, pageSwipeTransition == transition, pageSwipeReadyToReveal else { return }
            withAnimation(.easeOut(duration: 0.08), completionCriteria: .logicallyComplete) {
                pageSwipePreviewOpacity = 0
            } completion: {
                if pageSwipeTransition == transition { clearPageSwipe() }
            }
        }
        .onReceive(model.clipboard.$searching.combineLatest(model.clipboard.$loadingDetail)) { _ in
            if pageSwipeAwaitingContent, pageSwipeNeighbor == model.pageID { pageRevision &+= 1 }
        }
        .onAppear {
            updatePresentation(visible: (NSApp.delegate as? Delegate)?.window?.isVisible == true)
            focusToken += 1
            ((NSApp.delegate as? Delegate)?.window as? LauncherPanel)?.cancelWithoutFocusedView = {
                guard launcherVisible else { return false }
                escape()
                return true
            }
        }
        .onChange(of: model.windowMode) { _, _ in focusToken += 1 }
        .onDisappear {
            ((NSApp.delegate as? Delegate)?.window as? LauncherPanel)?.cancelWithoutFocusedView = nil
            updatePresentation(visible: false)
        }
        .onExitCommand { if !SearchField.isComposing { escape() } }
        .onReceive(model.extensionStore.commandForms) { form in
            closeMenus()
            argumentText = form.choices.first?.value ?? ""
            argumentPickerOpen = false
            argumentTarget = .init(title: form.title, singleValueLabel: form.singleValueLabel,
                           allowsEmptyValue: form.allowsEmptyValue, argumentHint: form.argumentHint, choices: form.choices) { values in
                dismissArgumentEditor()
                form.submit(values)
            }
        }
        .onReceive(model.launcherPageSwipes, perform: handlePageSwipe)
        .onReceive(page?.actionMenuRequests ?? Empty().eraseToAnyPublisher()) { requestedID in
            guard menu == nil, presentation.page == model.pageID, !SearchField.isComposing,
                  let page, page.id == model.pageID, page.actionMenuRequests != nil,
                  let first = page.resolvedActions.first, first.id == requestedID,
                  first.enabled, first.submenu != nil else { return }
            toggleMenu(application: false)
        }
        .onReceive(model.activePageUpdates) { _ in
            if launcherVisible { pageRevision &+= 1 }
        }
        .onReceive(model.launcherModules?.registrationUpdates ?? Empty().eraseToAnyPublisher()) { _ in
            if presentedModuleActivation != nil || moduleActivation != nil { pageRevision &+= 1 }
        }
        .onReceive(model.rootSearchUpdates.merge(with: model.rootDisplayResultsReady)) { _ in
            if launcherVisible && model.pageID == .root { pageRevision &+= 1 }
        }
        .onReceive(model.launcherModules?.presentationUpdates ?? Empty().eraseToAnyPublisher()) { _ in
            if launcherVisible && model.pageID == .root { pageRevision &+= 1 }
        }
        .onReceive(NotificationCenter.default.publisher(for: .launcherShown)) { _ in
            if launcherVisible && presentation.page == model.pageID { closeMenus() }
            updatePresentation(visible: true)
        }
        .onReceive(NotificationCenter.default.publisher(for: .launcherClearSavedSearch)) { _ in
            mainSearchQuery = ""
            mainSearchSelection = .init()
        }
        .onReceive(NotificationCenter.default.publisher(for: .launcherResetSearch)) { _ in
            endInline()
            pageHistory = .init()
            mainSearchQuery = ""
            mainSearchSelection = .init()
            mainSearchExpanded = false
            if presentation.page == .root { resetResultSelection() }
            dismissArgumentEditor()
            cancelRootScriptArguments()
        }
        .onReceive(NotificationCenter.default.publisher(for: .launcherHidden)) { _ in
            model.cancelRootDisplaySearch()
            clearPageSwipe()
            swipeFiles = nil
            swipeClips = nil
            updatePresentation(visible: false)
        }
    }

    var body: some View {
        let _ = pageRevision
        observedSurface
        .task(id: filePageDemand) {
            guard let count = filePageDemand, !Task.isCancelled else { return }
            model.fileSearch.loadMoreFiles(for: model.query, displayedCount: count)
        }
        .onChange(of: fileType) { _, _ in nearFileEnd = false; resetResultSelection(); focusToken += 1 }
        .onChange(of: model.fileSearch.browsingDirectory) { _, directory in
            if directory == nil && menu == .sort { closeMenus() }
        }
        .onChange(of: model.query) { _, _ in
            endInline()
            nearFileEnd = false
            guard presentation.page == model.pageID else { return }
            if rootScriptArguments != nil { cancelRootScriptArguments() }
            if showsFileResults && FileSearchLocation.typedURL(model.query) != nil { fileType = "all" }
            if launcherVisible { refreshActiveQuery() }
            if selectionQuery != model.query { resetResultSelection() }
        }
        .onChange(of: model.fileSearch.options.enabled) { _, _ in
            if launcherVisible && model.searchesFilesHere { model.searchFiles() } else { model.fileSearch.cancel(); model.fileResults = [] }
        }
        .onChange(of: model.fileSearch.options.searchFromLauncher) { _, _ in
            if model.pageID == .root { if launcherVisible && model.searchesFilesHere { model.searchFiles() } else { model.fileSearch.cancel(); model.fileResults = [] } }
        }
        .onChange(of: model.rootFileContentSearch) { _, _ in
            if launcherVisible && model.pageID == .root && model.searchesFilesHere {
                model.searchFiles()
            }
        }
        .onChange(of: model.rootSearchSensitivity) { _, _ in
            if model.pageID == .root { resetResultSelection() }
        }
        .onChange(of: menuContext == nil ? nil : currentMenuContext) { _, value in
            if menuContext != nil, menuContext != value { closeMenus() }
        }
        .onChange(of: model.pageID) { _, _ in
            if pageSwipeAwaitingContent, pageSwipeNeighbor != model.pageID {
                clearPageSwipe()
            } else if pageSwipeTransition == nil, pageSwipeMotion.offset != 0 {
                settlePageSwipe()
            }
            updatePresentation(visible: launcherVisible)
        }
        .onChange(of: editingArguments == nil ? nil : inlineCandidate) { _, current in
            if let editingArguments, current != editingArguments { endInline() }
        }
        .onChange(of: rootScriptArguments) { _, script in
            // Opening a script must not schedule a competing search-field focus request.
            if script == nil || menu != nil { closeMenus() }
        }
        .onChange(of: moduleActivation?.id) { _, _ in updatePresentation(visible: launcherVisible) }
    }

    private func handlePageSwipe(_ event: Model.LauncherPageSwipe) {
        guard launcherVisible, presentation.page == model.pageID, pageSwipeTransition == nil else { return }
        guard menu == nil, argumentTarget == nil, rootScriptArguments == nil else {
            settlePageSwipe()
            return
        }
        let destinations = model.swipeDestinations
        guard let current = destinations.firstIndex(where: { $0.page == model.pageID }) else { return }
        switch event {
        case let .drag(distance):
            guard !reduceMotion else { return }
            let step = distance < 0 ? 1 : -1
            let next = current + step
            let points = distance / model.interfaceScale
            let neighbor = destinations.indices.contains(next) ? destinations[next].page : nil
            if pageSwipeDirection != step { pageSwipeDirection = step }
            if pageSwipeNeighbor != neighbor { pageSwipeNeighbor = neighbor }
            withTransaction(Transaction(animation: nil)) {
                pageSwipeMotion.offset = neighbor == nil
                    ? points / (4 + abs(points) / 35)
                    : min(pageSwipeStride, max(-pageSwipeStride, points))
            }
        case let .finish(step, velocity):
            guard let step, destinations.indices.contains(current + step) else {
                settlePageSwipe()
                return
            }
            let destination = destinations[current + step]
            if reduceMotion {
                openSwipeDestination(destination)
                return
            }
            let transition = UUID()
            let source = model.pageID
            pageSwipeTransition = transition
            pageSwipeDirection = step
            pageSwipeNeighbor = destination.page
            let target = CGFloat(-step) * pageSwipeStride
            let remaining = abs(target - pageSwipeMotion.offset)
            let releaseSpeed = max(0, velocity / model.interfaceScale * CGFloat(-step))
            let duration = min(0.23, max(0.095, Double(remaining / (3_000 + releaseSpeed * 0.5))))
            let controlY = min(0.82, 0.38 + Double(releaseSpeed) / 6_000)
            withAnimation(.timingCurve(0.25, controlY, 0.42, 1, duration: duration),
                          completionCriteria: .logicallyComplete) {
                pageSwipeMotion.offset = target
            } completion: {
                guard pageSwipeTransition == transition else { return }
                withTransaction(Transaction(animation: nil)) {
                    guard model.pageID == source else { clearPageSwipe(); return }
                    pageSwipeAwaitingContent = true
                    pageSwipeMotion.offset = 0
                    openSwipeDestination(destination)
                    if model.pageID != destination.page { clearPageSwipe() }
                }
            }
        }
    }

    private var pageSwipeReadyToReveal: Bool {
        guard pageSwipeAwaitingContent, launcherVisible,
              let destination = pageSwipeNeighbor, destination == model.pageID,
              presentation.page == destination else { return false }
        switch model.swipeDestinations.first(where: { $0.page == destination })?.command?.rawValue {
        case CompactLauncherShortcut.clipboard.rawValue:
            return !model.clipboard.searching && !model.clipboard.loadingDetail
        case CompactLauncherShortcut.files.rawValue:
            return !model.fileSearch.isSearching || model.fileSearch.namesReady
        default:
            return destination != .root || !model.searchesFilesHere || !model.fileSearch.isSearching
        }
    }

    private func clearPageSwipe() {
        pageSwipeTransition = nil
        pageSwipeNeighbor = nil
        pageSwipeMotion.offset = 0
        pageSwipeAwaitingContent = false
        pageSwipePreviewOpacity = 1
    }

    private var pageSwipeStride: CGFloat { VisualStyle.launcherWidth + 10 }

    private func pageSwipePreview(_ pageID: PageID) -> some View {
        let destination = model.launcherModules?.page(pageID)
        let shortcut = model.swipeDestinations.first(where: { $0.page == pageID })?.command
        let rows: [LauncherSwipePreview.Row]
        let detail: String?
        let emptyTitle: String
        switch shortcut?.rawValue {
        case CompactLauncherShortcut.files.rawValue:
            let files = swipeFiles ?? []
            rows = files.map { .init(id: $0.id, title: $0.name, detail: $0.url.path, symbol: "doc") }
            detail = files.first?.url.path
            emptyTitle = swipeFiles == nil ? "正在载入最近使用的文件…" : "没有最近使用的文件"
        case CompactLauncherShortcut.snippets.rawValue:
            let snippets = model.snippets.entries.prefix(12)
            rows = snippets.map { .init(id: $0.id, title: $0.title, detail: $0.keyword, symbol: $0.icon ?? "text.alignleft") }
            detail = snippets.first?.text
            emptyTitle = "没有文字片段"
        case CompactLauncherShortcut.clipboard.rawValue:
            let clips = swipeClips ?? Array(model.clipboard.items.prefix(12))
            rows = clips.map { .init(id: $0.id, title: $0.preview, detail: $0.source, symbol: "clipboard") }
            detail = clips.first?.preview
            emptyTitle = swipeClips == nil && clips.isEmpty ? "正在载入剪贴板…" : "没有剪贴板记录"
        default:
            let commands = model.commands(in: nil, query: mainSearchQuery, page: .root).prefix(12)
            rows = commands.map { .init(id: $0.id, title: $0.name, detail: $0.detail, symbol: $0.symbol) }
            detail = nil
            emptyTitle = "没有匹配结果"
        }
        return LauncherSwipePreview(title: destination?.placeholder ?? (mainSearchQuery.isEmpty ? "搜索应用、文件和命令…" : mainSearchQuery),
                                    badge: destination?.badge, rows: rows, detail: detail, emptyTitle: emptyTitle)
    }

    private func openSwipeDestination(_ destination: (page: PageID, command: CommandID?)) {
        if let command = destination.command {
            model.runCommand(command, origin: .search, usageKey: command.rawValue)
            if command == CompactLauncherShortcut.files.id, model.pageID == destination.page {
                model.fileSearch.usePreparedRecentsOnNextSearch()
            }
        } else {
            mainSearchExpanded = true
            model.compactExpanded = true
            model.pageID = .root
        }
    }

    private func settlePageSwipe() {
        withAnimation(reduceMotion ? nil : .timingCurve(0.2, 0.72, 0.44, 1, duration: 0.17), completionCriteria: .logicallyComplete) {
            pageSwipeMotion.offset = 0
        } completion: {
            if pageSwipeMotion.offset == 0, pageSwipeTransition == nil { pageSwipeNeighbor = nil }
        }
    }

    private func updatePresentation(visible: Bool) {
        let wasVisible = launcherVisible
        let current = model.pageID
        if !visible || current != presentation.page { endInline() }
        if !visible || current != .root { rootQuerySelection = nil }
        if !visible || current != .root { cancelRootScriptArguments() }
        let activation = moduleActivation
        let previousActivation = presentedModuleActivation
        let change = presentation.update(page: current, visible: visible, activationID: activation?.id)
        let restoredQuery = change.previousPage.flatMap { previous in
            pageHistory.transition(from: previous, to: current, parentOfCurrent: page?.parent, query: model.query)
        }
        presentedModuleActivation = activation
        if wasVisible != visible {
            if visible {
                surfaceMounted = true
                modifiers.start()
                model.launcherModules?.launcherShown()
            } else {
                modifiers.stop()
                model.launcherModules?.launcherHidden()
            }
        }
        if wasVisible != visible || change.previousPage != nil { closeMenus() }
        // An opted-in page remains active across hiding. A page or module change
        // still releases its state even if the window was already hidden.
        let retainedPrevious = change.previousPage.flatMap { previous -> PageID? in
            model.launcherModules?.page(previous, includingInactive: true)?.keepsStateWhenHidden == true ? previous : nil
        }
        if let previous = change.deactivation ?? retainedPrevious {
            dispatchedQuery = nil
            let retainsState = !visible && change.previousPage == nil &&
                model.launcherModules?.page(previous, includingInactive: true)?.keepsStateWhenHidden == true
            if previous == .root {
                model.fileSearch.cancel()
                FilePreview.shared.dismiss()
            } else if !retainsState {
                if let previousActivation {
                    model.leaveRegisteredPage(previous, activation: previousActivation)
                } else if let previousPage = model.launcherModules?.page(previous, includingInactive: true) {
                    previousPage.leave()
                    previousPage.releasePreview?()
                }
            }
        }

        let isOpeningExistingDraft = model.isOpeningExistingDraft(current)
        let opensExistingDraft = visible && isOpeningExistingDraft
        let entryIntent = change.activation == .enter || opensExistingDraft ? model.takePageEntry(for: current) : .standard
        if let previous = change.previousPage {
            dismissArgumentEditor()
            if previous == .root {
                mainSearchQuery = model.query
                mainSearchSelection = selection
                mainSearchExpanded = model.compactExpanded
            }
            if current == .root {
                model.query = mainSearchQuery
                model.compactExpanded = mainSearchExpanded
                if visible, !mainSearchQuery.isEmpty { rootQuerySelection = .init(query: mainSearchQuery) }
            } else if !isOpeningExistingDraft {
                model.query = restoredQuery ?? ""
            }
        }

        if change.activation != nil, let page, let activation {
            model.trackRegisteredPage(page, activation: activation)
        }
        if change.activation == .enter || opensExistingDraft {
            if let seed = entryIntent.resolve(current: model.query, restored: restoredQuery,
                                              pageConsumesEntryQuery: page?.consumesEntryQuery == true,
                                              existingDraft: { page?.entryDraft?() }, enter: { page?.enter?($0) }) {
                if showsFileResults { fileType = "all" }
                model.query = seed
            }
            refreshActiveQuery()
        } else if change.activation == .resume {
            if let resume = page?.resume {
                dispatchedQuery = model.query
                resume()
            } else { refreshActiveQuery() }
        }
        if change.previousPage != nil {
            resetResultSelection(to: current == .root ? mainSearchSelection : .init())
        } else if change.activation != nil, selectionQuery != model.query {
            resetResultSelection()
        }
    }

    private func refreshActiveQuery() {
        guard dispatchedQuery != model.query else { return }
        let recorder = LauncherFrameTimingRecorder.enabled
        let start = recorder?.phaseStart()
        defer { if let start { recorder?.interval(.queryDispatch, from: start, to: CACurrentMediaTime()) } }
        dispatchedQuery = model.query
        if let page { page.queryChanged(model.query) }
        else if model.pageID == .root { model.searchFiles() }
    }
    private func moveSelection(_ delta: Int) {
        if model.isCompact { model.compactExpanded = true; return }
        if actions || appMenu {
            let items = filteredMenu(applicationMenu: appMenu)
            let enabled = items.filter(\.enabled)
            let selectedID = submenus.isExtension ? selectedAction(in: items)?.id : actionSelectionID
            if let current = enabled.firstIndex(where: { $0.id == selectedID }) {
                actionSelectionID = enabled[NavigationBounds.move(current, by: delta, count: enabled.count)].id
            } else {
                actionSelectionID = enabled.first?.id
            }
        }
        else if let move = page?.move { move(delta) }
        else if model.pageID == .root || showsFileResults {
            guard selectionIsCurrent else { return }
            selection.move(by: delta, in: rows, identifiedBy: \.commandID)
        }
    }
    private func escape() {
        if inlineEmojiTarget != nil { closeMenus(); return }
        if !submenuPath.isEmpty { dismissSubmenu(); return }
        if editingArguments != nil { endInline(); return }
        if rootScriptArguments != nil { cancelRootScriptArguments(); return }
        if argumentPickerOpen { argumentPickerOpen = false; return }
        if argumentTarget != nil { dismissArgumentEditor(); focusToken += 1; return }
        if actions || appMenu || filterOpen { closeMenus() }
        else if presentation.page == model.pageID { model.cancelLauncherPage() }
    }

    private func goBack() {
        guard presentation.page == model.pageID else { return }
        model.goBackInLauncher()
    }

    private var showsTypeFilter: Bool { showsFileResults || (page?.typeFilter != nil && page?.typeFilterVisible?() != false) }

    private func launcherSearchBar(compactSurface: Bool) -> some View {
        let split = compactSurface && model.isCompact
        return searchBar.launcherFrameLayer(model.launcherResize) { content, geometry in
            let separation = split ? 1 : 1 - geometry.merge
            return CompactLauncherBar(model: model, separation: separation,
                                      interactive: split) { content }
                .animation(compactBarSpring(split: split), value: split)
        }
    }

    private func compactBarSpring(split: Bool) -> Animation? {
        reduceMotion ? nil : .spring(duration: split ? 0.46 : 0.24, bounce: split ? 0.18 : 0)
    }

    private func target(for row: Entry) -> InlineTarget? {
        guard !row.isFallback else { return nil }
        if let script = model.scripts.command(withID: row.id), let args = script.metadata?.arguments, !args.isEmpty {
            return InlineTarget(id: row.id, symbol: row.symbol, fields: args.map(InlineArgument.init), script: true)
        }
        let fields = model.launcherModules?.inlineFields(for: row) ?? []
        guard (1...3).contains(fields.count) else { return nil }
        return InlineTarget(id: row.id, symbol: row.symbol, fields: fields)
    }

    private var inlineCandidate: InlineTarget? {
        guard menu == nil, argumentTarget == nil, inlineEmojiTarget == nil, presentation.page == model.pageID else { return nil }
        if model.pageID == .root {
            if model.rootSearchPending {
                guard let editingArguments, let row = argumentRow, row.id == editingArguments.id else { return nil }
                return target(for: row)
            }
            return selectedEntry.flatMap(target(for:))
        }
        guard let item = page?.inlineTarget?(), (1...3).contains(item.fields.count) else { return nil }
        return item
    }

    private func focusCommandQuery() {
        focusToken += 1
    }

    private func beginInline(_ item: InlineTarget) {
        guard !SearchField.isComposing else { return }
        argumentFocusRequest += 1
        if editingArguments == item || rootScriptArguments?.id == item.id { return }
        if item.script {
            if let row = argumentRow, row.id == item.id { model.perform(row) }
            return
        }
        inlineDraft = InlineArgumentDraft(values: item.fields.map(\.initial))
        editingArguments = item
    }

    private func endInline() {
        guard editingArguments != nil else { return }
        inlineDraft = InlineArgumentDraft()
        editingArguments = nil
        focusToken += 1
    }

    private func submitInline(_ item: InlineTarget) {
        guard !SearchField.isComposing else { return }
        guard inlineCandidate == item else { endInline(); return }
        var values = inlineDraft.values
        guard item.fields.count == values.count, zip(item.fields, values).allSatisfy({ $0.accepts($1) }) else { return }
        guard editingArguments == item, let request = inlineDraft.begin() else { return }
        let finish: InlineCompletion = { outcome in
            guard inlineDraft.finish(request, success: outcome != .failure) else { return }
            guard outcome != .failure else {
                argumentFocusRequest += 1
                return
            }
            endInline()
            if outcome == .hideLauncher { (NSApp.delegate as? Delegate)?.hideLauncher() }
        }
        if model.pageID == .root {
            guard let row = argumentRow, row.id == item.id, target(for: row) == item else {
                finish(.failure); return
            }
            if model.launcherModules?.declaration(row.commandID) != nil {
                while values.last == "" { values.removeLast() }
                let commandID = row.commandID.rawValue
                if let reviewed = MacOSReviewedRaycastCommand.entry(forCommandID: commandID)
                    ?? model.extensionStore.activeInstallation(commandID: commandID)?.argumentEntry(commandID),
                   reviewed.namedArguments(values) == nil {
                    model.error = reviewed.promptsForLocalText ? "请检查参数数量及内容，每项最多 256 字节。" : "请检查参数内容和长度。"
                    finish(.failure)
                    return
                }
                let admitted = model.runCommand(row.commandID, origin: .search, usageKey: row.id, arguments: values)
                finish(admitted ? .success : .failure)
            } else {
                model.performInline(row.commandID, usageKey: row.id, values: values, completion: finish)
            }
        } else if let submit = page?.inlineSubmit { submit(values, finish) }
        else { finish(.failure) }
    }

    // Only an explicit keystroke may force synchronous resolution of a pending search.
    private var argumentRow: Entry? {
        guard model.pageID == .root, model.rootSearchPending else { return selectedEntry }
        let current = model.commands
        if selectionIsCurrent, let id = selection.id { return current.first { $0.commandID == id } }
        return current.first
    }

    private func enterArguments(_ query: String) -> Bool {
        guard query == model.query, menu == nil, inlineEmojiTarget == nil, !SearchField.isComposing else { return false }
        if editingArguments != nil || rootScriptArguments != nil {
            argumentFocusRequest += 1
            return true
        }
        if model.pageID == .root, model.rootSearchPending {
            guard let row = argumentRow, let item = target(for: row) else { return false }
            selectionQuery = query
            selection.id = row.commandID
            beginInline(item)
            return true
        }
        guard let item = inlineCandidate else { return false }
        beginInline(item)
        return true
    }

    private func spaceForAlias(_ query: String) -> Bool {
        guard !query.isEmpty, query == model.query, let row = argumentRow, let alias = model.aliases[row.id],
              query.compare(alias, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) == .orderedSame,
              let item = target(for: row) else { return false }
        selectionQuery = query
        selection.id = row.commandID
        beginInline(item)
        return true
    }

    @ViewBuilder private func inlineIcon(_ item: InlineTarget) -> some View {
        if let row = selectedEntry, let icon = model.launcherModules?.artwork(for: row) {
            icon.frame(width: 22, height: 22)
        } else { SettingsIcon(symbol: item.symbol, size: 22) }
    }

    private func queryWidth(_ text: String) -> CGFloat {
        let width = (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 19)]).width
        return min(240, max(30, ceil(width) + 6))
    }

    private var searchBar: some View {
        let candidate = inlineCandidate
        return HStack(spacing: 12) {
            if model.pageID != .root {
                LauncherBackButton(action: editingArguments == nil ? goBack : endInline)
            }
            if model.pageID == .root { Image(systemName: "magnifyingglass").font(.system(size: 19, weight: .regular)).foregroundStyle(.secondary) }
            let searchInput = page?.searchInput?()
            switch showsReadingDetail ? .none : (searchInput != nil ? .searchField : (page?.headerInput ?? .searchField)) {
            case let .custom(display):
                display().frame(maxWidth: .infinity, alignment: .leading)
            case .searchField:
                SearchField(text: searchInput?.text ?? Binding(get: { model.query }, set: { model.query = $0 }), placeholder: searchInput?.placeholder ?? (model.pageID == .root ? "搜索应用、文件和命令…" : moduleTitle), focusToken: focusToken, wantsFocus: !actions && !appMenu && !filterOpen && inlineEmojiTarget == nil, navigation: model.navigation, submit: { run() }, move: moveSelection, escape: escape,
                            back: page?.moveHorizontal.map { move in { move(-1) } },
                            forward: page?.moveHorizontal.map { move in { move(1) } },
                            navigateWhileTyping: page?.navigateWhileTyping ?? false,
                            spaceAtEnd: model.pageID == .root ? spaceForAlias : nil,
                            rightAtEnd: candidate == nil ? nil : enterArguments,
                            caretAtEndOnFocus: editingArguments != nil || rootScriptArguments != nil,
                            insertEmoji: openInlineEmoji,
                            tab: model.pageID == .root || candidate != nil ? { enterArguments($0) || openQuickAI($0) } : nil,
                            selectionRequest: model.pageID == .root ? rootQuerySelection : nil)
                    .frame(width: candidate == nil ? nil : (model.query.isEmpty ? 212 : queryWidth(model.query)), height: 30)
                if let item = editingArguments {
                    inlineIcon(item)
                    InlineArgumentBar(focusRequest: argumentFocusRequest, returnToQuery: focusCommandQuery,
                                      fields: item.fields, values: $inlineDraft.values,
                                      submit: { submitInline(item) }, cancel: endInline)
                        .disabled(inlineDraft.pending != nil)
                } else if let script = rootScriptArguments {
                    ScriptArtwork(script: script).frame(width: 22, height: 22)
                    RootScriptArgumentBar(script: script, controller: model.scripts, focusRequest: argumentFocusRequest,
                                          returnToQuery: focusCommandQuery, submit: run).id(script.id)
                } else if let candidate {
                    Button { beginInline(candidate) } label: {
                        HStack(spacing: 8) {
                            inlineIcon(candidate)
                            InlineFieldRow(fields: candidate.fields, values: candidate.fields.map(\.initial)) { index in
                                Text(candidate.fields[index].title).font(.system(size: 18)).foregroundStyle(.secondary)
                                    .lineLimit(1).padding(.horizontal, 8)
                                    .frame(minWidth: 0, maxWidth: .infinity, minHeight: 31, maxHeight: 31)
                                    .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
                            }
                        }
                    }.buttonStyle(.plain).help("按 Tab 填写参数")
                }
            case .none, .backOnly:
                Spacer(minLength: 0)
            }
            if candidate == nil, rootScriptArguments == nil, model.pageID == .root, model.aiInteraction.showsRootHint, quickAIEntryEnabled {
                Button { _ = launchQuickAI(model.query) } label: {
                    HStack(spacing: 6) {
                        Text("Quick AI")
                        if model.aiInteraction.rootTab { Keycap(text: "⇥") }
                    }.font(.system(size: 13)).foregroundStyle(.secondary)
                    .fixedSize()
                }
                .buttonStyle(.plain)
                .help("使用搜索文字询问 AI")
                .accessibilityLabel("询问 Quick AI")
            }
            if let accessory = page?.headerAccessory?() { accessory }
            if showsTypeFilter {
                Color.clear.frame(width: showsFileResults && model.fileSearch.browsingDirectory != nil ? 312 : page?.typeFilterWidth ?? 138, height: 36)
                    .accessibilityHidden(true)
            }
        }.padding(.horizontal, model.pageID == .root ? 19 : VisualStyle.launcherEdgeInset)
            .frame(height: model.pageID == .root ? 61 : VisualStyle.launcherControlDiameter + 2 * VisualStyle.launcherEdgeInset)
            .frame(height: 61, alignment: .top)
    }

    private func openQuickAI(_ query: String) -> Bool {
        guard presentation.page == .root, model.pageID == .root, model.aiInteraction.rootTab,
              menu == nil, inlineEmojiTarget == nil, argumentTarget == nil, rootScriptArguments == nil else { return false }
        return launchQuickAI(query)
    }
    private var quickAIEntryEnabled: Bool {
        model.aiSettings.state.enabled
            && !model.disabledCommands.contains(QuickAILauncher.commandID.rawValue)
            && model.launcherModules?.isCommandModuleEnabled(QuickAILauncher.commandID) == true
    }

    private func launchQuickAI(_ query: String) -> Bool {
        guard quickAIEntryEnabled else { return false }
        guard model.aiSettings.state.connection(for: .quick) != nil else {
            model.openSettings(page: AIModule.models.page)
            return true
        }
        return model.runCommand(QuickAILauncher.commandID, origin: .search, arguments: query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? [] : [query])
    }

    @ViewBuilder private var typeFilter: some View {
        if showsFileResults {
            HStack(alignment: .top, spacing: 8) {
                if let directory = model.fileSearch.browsingDirectory {
                    Button("上一级文件夹", systemImage: "arrow.up") {
                        closeMenus()
                        model.showFileLocation(directory.deletingLastPathComponent(), browse: true)
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .frame(width: 30, height: VisualStyle.launcherControlDiameter)
                    .help("上一级文件夹")
                    ResultTypeFilter(selection: Binding(
                        get: { model.fileSearch.directorySort.rawValue },
                        set: { if let sort = FileDirectorySort(rawValue: $0) { model.fileSearch.setDirectorySort(sort) } }
                    ), options: FileDirectorySort.allCases.map {
                        .init(id: $0.rawValue, title: $0.title, symbol: "arrow.up.arrow.down")
                    }, open: sortBinding, navigation: model.navigation, width: 128, searchPlaceholder: "查找排序方式…")
                }
                ResultTypeFilter(selection: $fileType, options: ResultFilterOption.files, open: filterBinding, navigation: model.navigation)
            }
        } else if showsTypeFilter, let filter = page?.typeFilter { filter(filterBinding) }
    }
    @ViewBuilder private func rootCommandList(_ results: [Entry], selectedIndex: Int?, previewQuery: String?,
                                              retainedFiles: Int, retainedQuery: String?) -> some View {
        let list = commandList(results, selectedIndex: selectedIndex, previewQuery: previewQuery,
                               retainedFiles: retainedFiles, retainedQuery: retainedQuery)
        if let recorder = LauncherFrameTimingRecorder.enabled {
            list.onAppear {
                if let now = recorder.phaseStart() { recorder.interval(.listAppeared, from: now, to: now) }
            }
        } else {
            list
        }
    }

    private func commandList(_ results: [Entry], selectedIndex: Int?, previewQuery: String? = nil,
                             retainedFiles: Int = 0, retainedQuery: String? = nil) -> some View {
        let displayedQuery = previewQuery ?? model.query
        return SelectableResultList(selection: selectedIndex.map { results[$0].commandID },
                             query: displayedQuery, firstResult: results.first?.commandID,
                             revealInitialSelection: true) {
            if results.isEmpty && previewQuery == nil && !showsFileResults && !model.rootSearchPending {
                ResultDetailEmptyState(message: FileSearchLocation.typedURL(model.query) != nil
                    && model.fileSearch.lastPublishedQuery == model.query
                    ? model.fileSearchStatus : "试试应用名称、拼音或计算表达式")
                    .frame(maxWidth: .infinity).padding(.top, 80)
            }
            ForEach(results.enumerated(), id: \.element.commandID) { index, row in
                let retained = (model.pageID == .root && previewQuery != nil) || index >= results.count - retainedFiles
                if row.id == "calculator" {
                    sectionHeader("计算器")
                } else if showsFileResults {
                    if index == 0 && !model.fileSearchStatus.isEmpty { sectionHeader(model.fileSearchStatus) }
                } else if row.detail == "File" {
                    if index == 0 || results[index - 1].detail != "File" { sectionHeader("文件") }
                } else {
                    if index == 0 || results[index - 1].id == "calculator" {
                        sectionHeader(row.isFallback ? "备选命令" : displayedQuery.isEmpty ? "建议" : "搜索结果")
                    }
                    if index == 5 && displayedQuery.isEmpty { sectionHeader("其他") }
                }
                ResultListButton(id: row.commandID, lightweightClick: model.pageID == .root, fileDrag: retained ? nil : fileDragSource(row), action: {
                    if !retained { activateResult(row.commandID, selectOnly: showsFileResults) }
                }) {
                    if row.id == "calculator" {
                        CalculatorResultCard(expression: displayedQuery, result: row.name, selected: index == selectedIndex, conversionDetail: row.detail == "回车复制结果" ? nil : row.detail)
                    } else if showsFileResults {
                        fileResultRow(row, selected: index == selectedIndex, query: displayedQuery)
                    } else {
                        resultRow(row, index: index, selected: index == selectedIndex,
                                  query: retained && row.rankingKind == .file ? (retainedQuery ?? displayedQuery) : displayedQuery,
                                  showsShortcut: !retained)
                    }
                }
                    .allowsHitTesting(!retained)
                    .accessibilityHidden(retained)
                    .contextMenu {
                        if !retained && row.commandID.rawValue.hasPrefix("app:") {
                            Button("使用参数启动…", systemImage: "terminal") {
                                closeMenus()
                                argumentText = ""
                                argumentTarget = .init(title: row.name) { [weak model] arguments in
                                    model?.launch(URL(fileURLWithPath: row.id), arguments: arguments)
                                }
                            }
                        }
                    }
            }
        }
        .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.contentOffset.y > 0 && geometry.contentSize.height - geometry.visibleRect.maxY < 2400
        } action: { _, nearEnd in
            guard showsFileResults, displayedQuery == model.query else { return }
            nearFileEnd = nearEnd
        }
    }
    private func fileDragSource(_ row: Entry) -> ResultFileDrag? {
        guard row.detail == "File" else { return nil }
        return ResultFileDrag(id: AnyHashable(row.commandID), select: { activateResult(row.commandID, selectOnly: true) }) { completion in
            guard selectionIsCurrent, actionable(row), rows.contains(where: { $0.commandID == row.commandID }) else { completion(nil); return }
            do { completion(try model.fileSearch.prepareFileDrag(URL(fileURLWithPath: row.id))) }
            catch { model.fileActionFeedback(error.localizedDescription, style: .failure); completion(nil) }
        }
    }
    private func sectionHeader(_ title: String) -> some View { Text(title).font(VisualStyle.sectionText).foregroundStyle(.secondary).padding(.leading, 14).padding(.top, 5).padding(.bottom, 5).frame(height: 26) }
    private func fileResultRow(_ row: Entry, selected: Bool, query: String) -> some View {
        let url = URL(fileURLWithPath: row.id)
        let isFolder = row.isDirectory
        return ResultListRow(selected: selected, height: isFolder || row.subtitle != nil ? 48 : 40) {
            WorkspaceItemIcon(path: row.id, fallbackSymbol: isFolder ? "folder" : "doc")
        } content: {
            VStack(alignment: .leading, spacing: 3) {
                HighlightedResultText(text: row.name, query: query)
                    .font(VisualStyle.rowText).lineLimit(1).truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let subtitle = row.subtitle {
                    Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                if isFolder {
                    Text(FileDisplayPath.parent(of: row.id))
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
        }.help(url.path)
    }
    private func resultRow(_ row: Entry, index: Int, selected: Bool, query: String, showsShortcut: Bool) -> some View {
        let recorder = LauncherFrameTimingRecorder.enabled
        let start = recorder?.phaseStart()
        defer { if let start { recorder?.interval(.rowConstruction, from: start, to: CACurrentMediaTime()) } }
        return ResultListRow(selected: selected, layout: .root) {
            Group {
                if let artwork = model.launcherModules?.artwork(for: row) { artwork }
                else if row.id.hasSuffix(".app") || row.detail == "File" {
                    WorkspaceItemIcon(path: row.id, fallbackSymbol: row.detail == "File" ? (row.isDirectory ? "folder" : "doc") : "app")
                        // AppKit application icons include transparent margins.
                        .scaleEffect(row.id.hasSuffix(".app") ? 1.2 : 1)
                }
                else { SettingsIcon(symbol: row.symbol, size: 26) }
            }
            .frame(width: 26, height: 26)
            .overlay(alignment: .bottom) {
                if model.runningPaths.contains(row.id) {
                    Circle()
                        .fill(Color.primary.opacity(0.78))
                        .frame(width: 4, height: 4)
                        .offset(y: 6)
                        .accessibilityLabel("正在运行")
                }
            }
        } content: {
            HStack(spacing: ResultListRowLayout.root.horizontalInset) {
                HighlightedResultText(text: row.name, query: query).font(VisualStyle.rowText).lineLimit(1).truncationMode(.middle)
                if let subtitle = row.subtitle, !subtitle.isEmpty {
                    Text(subtitle).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                }
                if row.detail == "File" {
                    Text(FileDisplayPath.parent(of: row.id)).font(.system(size: 11))
                        .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        .help(row.id)
                }
                if row.detail == "AI" { Text("AI").font(.system(size: 12)).foregroundStyle(.secondary) }
                if let alias = model.aliases[row.id], !alias.isEmpty {
                    Text(alias).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 5).padding(.vertical, 2)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 4))
                }
                Spacer(minLength: 8)
                resultAttributeBadge(row, index: index, showsShortcut: showsShortcut)
            }
        }
    }
    private func resultAttributeBadge(_ row: Entry, index: Int, showsShortcut: Bool) -> some View {
        let showingShortcut = showsShortcut && modifiers.commandHeld && index < 10
        let custom = model.launcherModules?.detailView(for: row)
        return Group {
            if let custom { custom }
            else { Text(resultAttribute(row)) }
        }
            .font(.system(size:14,weight:.regular)).foregroundStyle(.secondary).lineLimit(1)
            .frame(width: custom != nil ? 180 : row.detail == SystemSettingsCatalog.resultKind ? 112 : 84, alignment: .trailing)
            // Keep the original attribute in the hierarchy underneath the hint.
            .blur(radius:showingShortcut && !reduceTransparency ? 1.2 : 0)
            .overlay(alignment:.trailing) {
                if showingShortcut {
                    Keycap(text:String((index+1) % 10))
                        .accessibilityElement(children:.ignore).accessibilityLabel("Command + \((index+1) % 10)")
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration:0.16),value:showingShortcut)
    }
    private func resultAttribute(_ row: Entry) -> String {
        if row.detail == "Application" || row.id.hasSuffix(".app") { return "应用" }
        if row.detail == "File" { return "文件" }
        if row.detail == SystemSettingsCatalog.resultKind {
            return SystemSettingsCatalog.prefersChinese() ? "系统设置" : "System Settings"
        }
        if row.id == "calculator" { return "计算结果" }
        if let detail = model.launcherModules?.displayDetail(for: row) { return detail }
        return "命令"
    }
    private static let footerMenuWidth = LauncherActionListPanel.width
    private static let footerMinimumGap: CGFloat = 24

    private func footer(rootRow: Entry?, preview: Bool) -> some View {
        GlassEffectContainer(spacing: 8) {
            HStack(alignment: .bottom, spacing: 0) {
                expandingControl(application: true, rootRow: rootRow, preview: preview)
                Spacer(minLength: Self.footerMinimumGap)
                expandingControl(application: false, rootRow: rootRow, preview: preview)
            }
        }.padding(.horizontal, VisualStyle.launcherEdgeInset).padding(.bottom, VisualStyle.launcherEdgeInset)
    }
    private func expandingControl(application: Bool, rootRow: Entry?, preview: Bool) -> some View {
        let conversation = page?.contentPlacement == .conversation
        let secondary = page?.badge != nil
        let badgeTitle = page?.badgeTitle?() ?? page?.badge?.title ?? ""
        let badgeSymbol = page?.badge?.symbol ?? ""
        let menuTitle = page?.badgeActions == nil ? "Keylane 菜单" : "\(badgeTitle)菜单"
        let feedback = application && !conversation ? model.footerFeedback.current : nil
        let preferredApplicationWidth = conversation ? VisualStyle.launcherControlDiameter
            : feedback.map { LauncherFooterFeedbackLabel.width(for: $0) }
                ?? (secondary ? min(420, SecondaryPageBadge.width(for: badgeTitle)) : 36)
        let showsActions = rootScriptArguments == nil && (page?.contentPlacement != .form || !rootMenuItems(applicationMenu: false).isEmpty)
        let rootResults = (model.pageID == .root || showsFileResults) && argumentTarget == nil && rootScriptArguments == nil
        let actionBar = LauncherFooterActionBar(title: primaryTitle(for: rootResults ? rootRow : selectedEntry),
            keys: (page?.returnBindings.primary ?? .plain).shortcut.launcherKeycaps,
            enabled: rootResults ? rootRow.map { preview || actionable($0) } ?? false : primaryActionEnabled,
            acceptsPrimaryInput: !preview, showsActions: showsActions,
            perform: { if !preview { run() } }, showActions: { toggleMenu(application: false) })
        let actionWidth = conversation ? VisualStyle.launcherControlDiameter : actionBar.width
        let rightWidth = actions ? Self.footerMenuWidth : actionWidth
        let availableApplicationWidth = VisualStyle.launcherWidth - 2 * VisualStyle.launcherEdgeInset
            - Self.footerMinimumGap - rightWidth
        let applicationWidth = min(preferredApplicationWidth, availableApplicationWidth)
        let open = application ? appMenu : actions
        let alignment: Alignment = application ? .bottomLeading : .bottomTrailing
        let items = open ? filteredMenu(applicationMenu: application) : []
        let editor = application ? nil : activeCommandEditor
        let menuHeight = editor?.height ?? LauncherActionListPanel.rowsHeight(items, limit: application ? nil : page?.actionMenuRowLimit) + 87
        return LauncherExpandingMenu(open: open,
            closedSize: CGSize(width: application ? applicationWidth : actionWidth, height: 36),
            menuSize: CGSize(width: Self.footerMenuWidth, height: menuHeight), alignment: alignment,
            tint: open ? nil : feedback?.style.color.opacity(0.16)) {
            if conversation {
                ConversationFooterButton(title: application ? "对话选项" : "操作",
                                         symbol: application ? "plus" : "command") {
                    toggleMenu(application: application)
                }
            } else if let feedback {
                LauncherFooterFeedbackControl(feedback: feedback, presenter: model.footerFeedback,
                    title: feedback.actionTitle == nil ? "\(feedback.message) · 打开\(menuTitle)" : feedback.label) {
                    toggleMenu(application: true)
                }
                .frame(width: applicationWidth, height: 36)
            } else if application && secondary {
                NativeHoverButton(title: "打开\(menuTitle)", action: { toggleMenu(application: true) }) {
                    SecondaryPageBadge(title: badgeTitle, symbol: badgeSymbol,
                                       artwork: page?.badgeArtwork?() ?? model.launcherModules?.module(forPage: model.pageID).flatMap(ModuleArtwork.module))
                }.frame(width: applicationWidth, height: 36)
            } else if application {
                NativeHoverButton(title: "Keylane 菜单", action: { toggleMenu(application: true) }) {
                    Image(systemName: "text.menu").font(.system(size: 16)).frame(width: 36, height: 36)
                }.frame(width: 36, height: 36).clipShape(Circle())
            } else {
                actionBar
            }
        } menu: {
            menuPanel(applicationMenu: application, items: items)
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.20), value: feedback?.message)
    }
    private var shortcutActions: [LauncherAction] {
        let entryActions: [LauncherAction]
        if page?.actionShortcutsEnabled == true {
            entryActions = pageActionSnapshot?.menuActions ?? page?.resolvedActions ?? []
        } else if page == nil, !appMenu, submenuPath.isEmpty, argumentTarget == nil,
                  let entry = selectedEntry, entry.commandID.rawValue.hasPrefix("app:") {
            entryActions = model.applicationResultActions.shortcutActions(for: entry, model: model)
        } else if page == nil, !appMenu, argumentTarget == nil, activeCommandEditor == nil,
                  let entry = selectedEntry, let destination = model.launcherModules?.commandSettingsDestination(for: entry) {
            entryActions = model.commandConfigurationActions(for: entry, destination: destination)
        } else if page == nil, !appMenu, submenuPath.isEmpty, argumentTarget == nil,
                  let entry = selectedEntry, entry.id == CalculatorLauncherModule.resultID.rawValue,
                  entry.detail != CalculatorLauncherModule.colorDetail {
            entryActions = model.launcherModules?.actions(for: entry) ?? []
        } else {
            entryActions = []
        }
        return (page?.badgeActions?() ?? []) + entryActions
    }

    private var pageMenuShortcuts: some View {
        let candidates = shortcutActions
        let context = candidates.isEmpty ? nil : actionContext()
        return ForEach(candidates) { action in
            if let context, let shortcut = action.shortcut, action.enabled, !shortcut.modifiers.isEmpty,
               page?.returnBindings.reserves(shortcut) != true {
                pageMenuShortcut(action, shortcut: shortcut, context: context)
            }
        }
    }

    private func actionContext(tracksSelection: Bool = true) -> LauncherPagePresentation.ActionContext? {
        let selectedID: String?
        if !tracksSelection { selectedID = nil }
        else if model.pageID == .root || showsFileResults { selectedID = selectionIsCurrent ? selection.id?.rawValue : nil }
        else { selectedID = page?.actionSelectionID?() }
        return presentation.actionContext(page: model.pageID, activationID: moduleActivation?.id, selectionID: selectedID)
    }

    private var currentMenuContext: LauncherPagePresentation.ActionContext? {
        actionContext(tracksSelection: !appMenu || page?.badgeActions != nil)
    }

    private func pageMenuShortcut(_ action: MenuAction, shortcut: KeyboardShortcut,
                                  context: LauncherPagePresentation.ActionContext) -> some View {
        Button("") {
            guard actionContext() == context, !SearchField.isComposing,
                  let current = shortcutActions.first(where: { $0.id == action.id }), current.enabled,
                  current.shortcut == shortcut else { return }
            if current.submenu != nil, !actions { toggleMenu(application: false) }
            activate(current, startsAtRoot: true)
        }
        .keyboardShortcut(shortcut)
        .hidden()
        .accessibilityHidden(true)
    }

    private typealias MenuAction = LauncherAction
    private var selectedEntry: Entry? {
        let results = rows
        return selectionIndex(in: results).map { results[$0] }
    }
    private func rootMenuItems(applicationMenu: Bool) -> [MenuAction] {
        if applicationMenu {
            if let badgeActions = page?.badgeActions { return badgeActions() }
            return [
                MenuAction(id: "about", title: "关于 Keylane", icon: "app.badge", perform: { model.openSettings(page: "about") }),
                MenuAction(id: "settings", title: "设置…", icon: "gearshape", shortcut: .init(",", modifiers: .command), perform: { model.runCommand(.init(rawValue: "settings"), origin: .menu) }),
                MenuAction(id: "clipboard", title: "剪贴板历史", icon: "list.clipboard", perform: { model.runCommand(.init(rawValue: "clipboard"), origin: .menu) }),
                MenuAction(id: "hide", title: "隐藏 Keylane", icon: "rectangle.compress.vertical", shortcut: .init(.escape, modifiers: []), perform: { (NSApp.delegate as? Delegate)?.hideLauncher() }),
                MenuAction(id: "quit", title: "退出 Keylane", icon: "rectangle.portrait.and.arrow.right", perform: { NSApp.terminate(nil) })
            ].filter { model.launcherModules?.isCommandModuleEnabled(CommandID(rawValue: $0.id)) != false }
        }
        if let snapshot = pageActionSnapshot { return snapshot.menuActions }
        if let page, !showsFileResults { return page.resolvedActions }
        guard let row = selectedEntry else { return [] }
        if row.isFallback {
            return [
                MenuAction(id: "run-fallback", title: "运行备选命令", icon: "return", shortcut: .init(.return, modifiers: [])) {
                    model.perform(row)
                },
                MenuAction(id: "manage-fallback", title: "管理备选命令…", icon: "gearshape", group: 1) {
                    model.openSettings(page: "launcher")
                }
            ]
        }
        var actions = model.launcherModules?.actions(for: row) ?? [
            MenuAction(id: "open", title: "执行命令", icon: "return", shortcut: .init(.return, modifiers: [])) {
                model.runCommand(row.commandID, origin: .menu, usageKey: row.id)
            },
            model.favoriteAction(for: row)
        ]
        if model.pageID == .root, !row.commandID.rawValue.hasPrefix("app:") {
            actions.append(contentsOf: model.favoriteOrderActions(for: row.id))
            if let destination = model.launcherModules?.commandSettingsDestination(for: row) {
                actions.append(contentsOf: model.commandConfigurationActions(for: row, destination: destination))
            }
        }
        if model.pageID == .root, model.usage[row.id, default: 0] > 0,
           !actions.contains(where: { $0.id == "reset-ranking" }) {
            actions.append(model.resetRankingAction(for: row))
        }
        return actions
    }
    private func currentSubmenu(root: [MenuAction]) -> MenuAction.Submenu? {
        var items = root
        var active: MenuAction.Submenu?
        for id in submenuPath {
            guard let parent = items.first(where: { $0.id == id }), parent.enabled,
                  let submenu = parent.submenu else { return nil }
            active = submenu
            items = submenu.items
        }
        return active
    }

    private var activeCommandEditor: CommandActionEditor? {
        guard actions, let menuContext, menuContext == currentMenuContext, !submenuPath.isEmpty else { return nil }
        return currentSubmenu(root: rootMenuItems(applicationMenu: false))?.commandEditor
    }

    private func dismissSubmenu() {
        guard let entry = submenus.leave() else { return }
        submenuCloseCallbacks.removeValue(forKey: entry.id)?()
        actionQuery = entry.parentQuery ?? ""
        actionSelectionID = entry.parentQuery == nil ? nil : entry.id
        focusToken += 1
    }

    private func activate(_ requested: MenuAction, startsAtRoot: Bool = false) {
        // A rendered button may outlive an availability update without a selection change.
        // Resolve the current definition instead of executing its captured handler.
        let candidates = startsAtRoot ? shortcutActions : filteredMenu(applicationMenu: appMenu)
        guard let item = candidates.first(where: { $0.id == requested.id }), item.enabled else { return }
        if let submenu = item.submenu {
            if !startsAtRoot { currentSubmenu(root: rootMenuItems(applicationMenu: false))?.cancelSearch?() }
            if startsAtRoot { clearSubmenus() }
            submenus.enter(id: item.id, query: startsAtRoot ? "" : actionQuery, filtersLocally: submenu.filtersLocally)
            submenuCloseCallbacks[item.id] = submenu.close
            actionQuery = ""
            actionSelectionID = nil
            focusToken += 1
            submenu.open?()
        } else if item.id == "back", !submenuPath.isEmpty {
            dismissSubmenu()
        } else {
            closeMenus()
            item.invoke()
        }
    }

    private func filteredMenu(applicationMenu: Bool) -> [MenuAction] {
        guard let menuContext, menuContext == currentMenuContext else { return [] }
        let root = rootMenuItems(applicationMenu: applicationMenu)
        let items: [MenuAction]
        if !applicationMenu, !submenuPath.isEmpty {
            let back = MenuAction(id: "back", title: "返回", icon: "chevron.left", perform: dismissSubmenu)
            let children = currentSubmenu(root: root)?.items ?? []
            items = submenuPath.first == CommandActionEditor.configureActionID ? children : [back] + children
        } else {
            items = root
        }
        let submenu = applicationMenu ? nil : currentSubmenu(root: root)
        if submenu?.filtersLocally == true {
            let query = SearchRanker.Query(actionQuery)
            if query.isEmpty { return items }
            return items.filter { $0.id != "back" && SearchRanker.score(SearchRanker.prepareName($0.title), query: query) != nil }
        }
        return LauncherActionListPanel.matching(items, query: actionQuery,
            filtersLocally: submenu?.filtersLocally ?? (submenu?.search == nil))
    }

    private func selectedAction(in items: [MenuAction]) -> MenuAction? {
        if submenus.isExtension {
            let submenu = currentSubmenu(root: rootMenuItems(applicationMenu: false))
            let autoFocusID = submenu.flatMap { menu in
                menu.autoFocusIndex.flatMap { menu.items.indices.contains($0) ? menu.items[$0].id : nil }
            }
            let preferred = submenus.preferredID(in: items, query: actionQuery, selectedID: actionSelectionID,
                                                 filtersLocally: submenu?.filtersLocally == true, autoFocusID: autoFocusID,
                                                 id: \.id, title: \.title, enabled: \.enabled)
            return items.first { $0.id == preferred }
        }
        guard let actionSelectionID else { return items.first(where: \.enabled) }
        return items.first { $0.id == actionSelectionID && $0.enabled }
    }

    private func activateMenuItem(_ id: String, applicationMenu: Bool, focus: Int) {
        guard focusToken == focus, applicationMenu ? appMenu : actions, !SearchField.isComposing,
              let item = filteredMenu(applicationMenu: applicationMenu).first(where: { $0.id == id }) else { return }
        activate(item)
    }

    private func activateSelectedMenuItem(applicationMenu: Bool, focus: Int, requiresSubmenu: Bool = false) {
        guard focusToken == focus, applicationMenu ? appMenu : actions, !SearchField.isComposing,
              let item = selectedAction(in: filteredMenu(applicationMenu: applicationMenu)),
              !requiresSubmenu || item.submenu != nil else { return }
        activate(item)
    }

    @ViewBuilder private func menuPanel(applicationMenu: Bool, items: [MenuAction]) -> some View {
        if !applicationMenu, let editor = activeCommandEditor {
            CommandActionEditorPanel(editor: editor, model: model, back: dismissSubmenu)
                .id(focusToken)
        } else {
            actionListPanel(applicationMenu: applicationMenu, items: items)
        }
    }

    private func actionListPanel(applicationMenu: Bool, items: [MenuAction]) -> some View {
        let configuration = !applicationMenu && submenuPath.first == CommandActionEditor.configureActionID
        let submenu = applicationMenu || submenuPath.isEmpty ? nil : currentSubmenu(root: rootMenuItems(applicationMenu: false))
        let title: String
        if applicationMenu, page?.badgeActions != nil {
            title = page?.badgeTitle?() ?? page?.badge?.title ?? ""
        } else if applicationMenu {
            let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "开发版"
            title = "Keylane " + version
        } else {
            let base = page?.actionContextTitle?() ?? page?.actionTitle ?? selectedEntry?.name ?? "操作"
            title = submenu.map { configuration ? $0.title : base + " › " + $0.title } ?? base
        }
        let focus = focusToken
        let selectedID = selectedAction(in: items)?.id
        return LauncherActionListPanel(title: title, back: configuration ? dismissSubmenu : nil, isLoading: submenu?.isLoading == true,
            items: items, rowLimit: applicationMenu ? nil : page?.actionMenuRowLimit, selectedID: selectedID,
            query: Binding(get: { actionQuery }, set: { query in
                guard focusToken == focus, actionQuery != query else { return }
                actionQuery = query; actionSelectionID = nil
                if !applicationMenu {
                    currentSubmenu(root: rootMenuItems(applicationMenu: false))?.search?(query)
                }
            }), focusToken: focusToken, wantsFocus: actions || appMenu, navigation: model.navigation,
            activate: { activateMenuItem($0, applicationMenu: applicationMenu, focus: focus) },
            highlight: { if focus == focusToken { actionSelectionID = $0 } },
            submit: { activateSelectedMenuItem(applicationMenu: applicationMenu, focus: focus) },
            move: moveSelection, escape: escape,
            forward: { activateSelectedMenuItem(applicationMenu: applicationMenu, focus: focus, requiresSubmenu: true) },
            reconcile: { ids in
                guard focusToken == focus else { return }
                if submenus.isExtension {
                    if let id = actionSelectionID, !ids.contains(id) { actionSelectionID = nil }
                } else {
                    actionSelectionID = LauncherActionSelection.reconcile(actionSelectionID, enabledIDs: ids)
                }
            })

    }
    private func toggleMenu(application: Bool) {
        if rootScriptArguments != nil {
            guard application else { return }
            cancelRootScriptArguments()
        }
        if !application, page?.contentPlacement == .form, rootMenuItems(applicationMenu: false).isEmpty { return }
        model.compactExpanded = true
        let target: Menu = application ? .application : .actions
        let open = menu != target
        closeMenus()
        if open, let context = actionContext(tracksSelection: !application || page?.badgeActions != nil) {
            menuContext = context
            menu = target
        }
    }

    private func openInlineEmoji(_ range: NSRange) -> Bool {
        guard !model.emoji.disablesInlinePicker, model.pageID != EmojiSearchController.pageID,
              model.launcherModules?.isModuleEnabled(.init(rawValue: "keylane.emoji")) == true else { return false }
        closeMenus()
        model.compactExpanded = true
        inlineEmojiTarget = (model.query, range)
        return true
    }

    private func clearSubmenus() {
        for id in submenuPath.reversed() { submenuCloseCallbacks.removeValue(forKey: id)?() }
        submenus = .init()
    }

    private func closeMenus() {
        inlineEmojiTarget = nil
        menu = nil
        clearSubmenus()
        menuContext = nil
        actionQuery = ""
        actionSelectionID = nil
        focusToken += 1
    }
    private var moduleTitle: String { page?.placeholder ?? "设置" }
    private var pageActionSnapshot: LauncherPage.ActionSnapshot? {
        page?.selectionActions?(selectedEntry) ?? page?.actionSnapshot?()
    }

    private var primaryActionEnabled: Bool {
        guard presentation.page == model.pageID else { return false }
        if let target = argumentTarget { return target.singleValueLabel == nil || target.allowsEmptyValue || !argumentText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if rootScriptArguments != nil { return true }
        if let snapshot = pageActionSnapshot { return snapshot.primary.enabled }
        if model.pageID == .root || showsFileResults {
            guard let row = selectedEntry else { return false }
            return actionable(row)
        }
        return page?.primaryEnabled?() != false
    }

    private func primaryTitle(for presentedRow: Entry?) -> String {
        if let target = argumentTarget { return target.singleValueLabel == nil ? "启动新实例" : "运行" }
        if rootScriptArguments != nil { return "运行脚本" }
        if let snapshot = pageActionSnapshot { return snapshot.footerTitle ?? snapshot.primary.title }
        if let title = page?.primaryTitle?() { return title }
        if let row = presentedRow {
            if row.isFallback { return "运行备选命令" }
            if let title = model.launcherModules?.primaryTitle(for: row) { return title }
            if row.id == "calculator" { return "复制结果" }
        }
        return model.pageID == .root || showsFileResults ? "打开" : "返回"
    }
    private func dismissArgumentEditor() {
        argumentTarget = nil
        argumentPickerOpen = false
        argumentText = ""
        argumentsFocused = false
    }

    private func cancelRootScriptArguments() {
        guard model.scripts.rootArgumentScript != nil else { return }
        model.scripts.cancelRootArguments()
        focusToken += 1
    }

    private func argumentEditor(_ target: LauncherAction.ArgumentForm) -> some View {
        LauncherCreationForm(back: {
            dismissArgumentEditor()
            focusToken += 1
        }) {
            Text(target.title).foregroundStyle(.secondary)
        } fields: {
            if !target.choices.isEmpty {
                let label = target.singleValueLabel ?? "启动参数"
                LauncherCreationField(label) {
                    LauncherCreationPicker(label: label, selection: $argumentText, values: target.choices.map(\.value),
                                           open: $argumentPickerOpen,
                                           title: { value in target.choices.first { $0.value == value }?.title ?? value })
                }
            } else {
                argumentTextField(target)
            }
        }
        .task {
            await Task.yield()
            guard !Task.isCancelled, target.choices.isEmpty else { return }
            argumentsFocused = true
        }
    }

    private func argumentTextField(_ target: LauncherAction.ArgumentForm) -> some View {
        LauncherCreationField(target.singleValueLabel ?? "启动参数", detail: target.singleValueLabel == nil ? "参数是否生效取决于目标应用；不会通过 Shell 执行。" : nil) {
            VStack(alignment: .leading, spacing: 8) {
                LauncherCreationControl(focused: argumentsFocused) {
                    TextField(target.singleValueLabel ?? target.argumentHint ?? "例如：--profile \"Work Profile\"", text: $argumentText)
                        .textFieldStyle(.plain)
                        .focused($argumentsFocused)
                        .onSubmit { run() }
                }
                if target.singleValueLabel == nil, let arguments = try? ArgumentParser.parse(argumentText), !arguments.isEmpty {
                    Text(arguments.enumerated().map { "[\($0.offset)] \($0.element)" }.joined(separator: "\n"))
                        .font(.system(.body, design: .monospaced))
                        .textSelection(.enabled)
                }
            }
        }
    }
    private func submitReturn(_ key: LauncherPage.ReturnKey, on pageID: PageID) {
        guard presentation.page == pageID, model.pageID == pageID, let page,
              !SearchField.isComposing else { return }
        if page.returnBindings.primary == key {
            if key == .plain { run() }
            else { performPrimaryAction() }
        } else if let action = page.returnBindings.alternates[key] {
            guard let current = page.action(for: key, selection: selectedEntry), current.enabled else { return }
            if action.dismissMenu { closeMenus() }
            current.invoke()
        }
    }

    private func run() {
        guard presentation.page == model.pageID, !SearchField.isComposing else { return }
        if let item = editingArguments { submitInline(item); return }
        if rootScriptArguments != nil || argumentTarget != nil {
            performPrimaryAction()
            return
        }
        // An explicit Return may arrive before the asynchronous list. Resolve the current query only.
        if model.pageID == .root, !actions, !appMenu, model.rootSearchPending {
            let current = model.commands
            if let row = selection.selectPendingReturnTarget(
                in: current, query: model.query, selectionQuery: &selectionQuery, identifiedBy: \.commandID,
                canActivate: { actionable($0) }
            ) {
                performRootEntry(row)
            }
            return
        }
        if (showsFileResults || selectedEntry?.detail == "File"), selectedEntry.map(actionable) != true { return }
        if actions || appMenu {
            let items = filteredMenu(applicationMenu: appMenu)
            if let item = selectedAction(in: items) { activate(item) }
            return
        }
        performPrimaryAction()
    }

    private func performPrimaryAction() {
        guard primaryActionEnabled else { return }
        if let item = editingArguments { submitInline(item); return }
        if model.pageID != .root, let item = inlineCandidate { beginInline(item); return }
        if rootScriptArguments != nil {
            ScriptCommandsModule.runRootArguments(model)
            return
        }
        if let target = argumentTarget {
            guard !argumentPickerOpen else { return }
            if target.singleValueLabel != nil {
                let value = argumentText.trimmingCharacters(in: .whitespacesAndNewlines)
                target.submit(value.isEmpty ? [] : [value])
                return
            }
            do { target.submit(try ArgumentParser.parse(argumentText)) }
            catch { model.error = "参数引号或转义未完成。" }
            return
        }
        if let action = pageActionSnapshot?.primary { action.invoke(); return }
        if let submit = page?.submit { submit(); return }
        if model.pageID != .root && !showsFileResults { goBack(); return }
        if let row = selectedEntry { performRootEntry(row) }
    }

    private func performRootEntry(_ row: Entry) {
        if row.id == CalculatorLauncherModule.resultID.rawValue, row.detail == CalculatorLauncherModule.colorDetail {
            toggleMenu(application: false)
        } else if model.pageID == .root, let item = target(for: row), !item.script {
            beginInline(item)
        } else {
            model.perform(row)
        }
    }
}

struct LauncherBackButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "chevron.backward")
                .font(.system(size: 15, weight: .medium))
                .frame(width: 24, height: 26)
        }
        .buttonStyle(.glass)
        .tint(nil) // Navigation stays neutral even inside a tinted theme.
        .buttonBorderShape(.circle)
        .controlSize(.large)
        .help("返回")
        .accessibilityLabel("返回")
    }
}

/// Samples the scrolling content in this window, rather than the desktop behind it.
struct ChromeBlur: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.blendingMode = .withinWindow
        view.material = .headerView
        view.state = .active
        return view
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}
