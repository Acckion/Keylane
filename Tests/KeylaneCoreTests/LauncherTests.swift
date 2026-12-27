import XCTest
@testable import KeylaneCore
final class LauncherTests: XCTestCase {
    func testPageEntryConsumesExplicitQueryOrPreservesRejectedDraft() {
        // Ordinary entry defaults (empty or stale) must not replace a fallback search.
        XCTAssertEqual(LauncherPagePresentation.entryQuery(explicit: "hello", pageResult: "", restored: nil), "hello")
        XCTAssertEqual(LauncherPagePresentation.entryQuery(explicit: "hello", pageResult: "old", restored: nil), "hello")
        XCTAssertEqual(LauncherPagePresentation.entryQuery(explicit: "new", pageResult: "", restored: "saved draft"), "new")
        XCTAssertEqual(LauncherPagePresentation.entryQuery(explicit: nil, pageResult: "seed", restored: nil), "seed")
        XCTAssertNil(LauncherPagePresentation.entryQuery(explicit: nil, pageResult: "", restored: "saved draft"))
    }

    func testQuickAIEntryQueryCanConsumeOnlyAnAcceptedQuestion() {
        XCTAssertEqual(LauncherPagePresentation.entryQuery(explicit: "hello", pageResult: "", restored: nil,
                                                            pageConsumesEntryQuery: true), "")
        XCTAssertEqual(LauncherPagePresentation.entryQuery(explicit: "hello", pageResult: "hello", restored: nil,
                                                            pageConsumesEntryQuery: true), "hello")
        XCTAssertEqual(LauncherPagePresentation.entryQuery(explicit: "hello", pageResult: nil, restored: nil,
                                                            pageConsumesEntryQuery: true), "hello")
        XCTAssertEqual(LauncherPagePresentation.entryQuery(explicit: "new", pageResult: "", restored: "saved draft",
                                                            pageConsumesEntryQuery: true), "")
        XCTAssertNil(LauncherPagePresentation.entryQuery(explicit: nil, pageResult: "", restored: "saved draft",
                                                          pageConsumesEntryQuery: true))
    }

    func testCatalogDiscoversAddedRenamedRemovedAndExcludedBundles() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        func make(_ name: String) throws -> URL {
            let url = root.appendingPathComponent(name + ".app"); let contents = url.appendingPathComponent("Contents")
            try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
            try PropertyListSerialization.data(fromPropertyList: ["CFBundleName":name,"CFBundleIdentifier":"org.keylane.test."+name], format: .xml, options: 0).write(to: contents.appendingPathComponent("Info.plist")); return url
        }
        let first = try make("Alpha")
        XCTAssertEqual(ApplicationCatalog.scan(roots:[root.path,root.path],excluded:[]).count,1)
        let second = try make("Beta")
        XCTAssertEqual(ApplicationCatalog.scan(roots:[root.path],excluded:[]).count,2)
        XCTAssertEqual(ApplicationCatalog.scan(roots:[root.path],excluded:[first.path]).map { $0.url.path },[second.path])
        let renamed = root.appendingPathComponent("Renamed.app"); try FileManager.default.moveItem(at:first,to:renamed)
        XCTAssertTrue(ApplicationCatalog.scan(roots:[root.path],excluded:[]).contains { $0.url.path == renamed.path })
        try FileManager.default.removeItem(at:second)
        XCTAssertEqual(ApplicationCatalog.scan(roots:[root.path],excluded:[]).count,1)
    }
    func testPinyinAndEnglishInitials() {
        XCTAssertNotNil(SearchRanker.score("系统设置",query:"xtsz"))
        XCTAssertNotNil(SearchRanker.score("Visual Studio Code",query:"vsc"))
        XCTAssertNil(SearchRanker.score("系统设置",query:"notanapp"))
    }
    func testChineseNamesPinyinSpacingTraditionalAndWidth() {
        for query in ["系统设置", "设置", "系統設置", "xtsz", "xitongshezhi", "xi tong she zhi", "xì tǒng shè zhì", "ｘｔｓｚ"] {
            XCTAssertNotNil(SearchRanker.score("系统设置", query: query), query)
        }
        XCTAssertNotNil(SearchRanker.score("剪贴板历史", query: "jian tie ban"))
        XCTAssertNotNil(SearchRanker.score("Visual Studio Code", query: "visual studio"))
        XCTAssertNil(SearchRanker.score("AppCleaner", query: "系统设置"))
        XCTAssertNil(SearchRanker.score("AppCleaner", query: "剪贴板"))
    }
    func testLauncherRankingUsesTypedCandidatesAndUserPreferences() throws {
        let ranking = LauncherSearchRanking(query: "  编辑器 ", aliases: ["shortcut": "编辑器"],
                                           favorites: ["shortcut"], usage: ["shortcut": 7])
        let shortcut = try XCTUnwrap(ranking.match(id: "shortcut", title: "Utility"))
        let application = try XCTUnwrap(ranking.match(id: "app", title: "Editor", names: ["编辑器"]))
        let file = try XCTUnwrap(ranking.match(id: "file", title: "编辑器.txt", kind: .file))
        let calculator = try XCTUnwrap(ranking.match(id: "expression", title: "42", kind: .calculator))
        XCTAssertEqual([shortcut.score, application.score, file.score, calculator.score], [1500, 1000, 800, 2000])
        XCTAssertTrue(shortcut.favorite)
        XCTAssertEqual(shortcut.uses, 7)
        XCTAssertNil(ranking.match(id: "unrelated", title: "Calendar"))
    }

    func testSelectionRetainsCommandAcrossAsyncResultChanges() {
        let first = CommandID(rawValue: "first")
        let selected = CommandID(rawValue: "selected")
        let inserted = CommandID(rawValue: "inserted")
        var selection = LauncherResultSelection()
        selection.selectDefault(first)
        selection.move(by: 1, in: [first, selected], identifiedBy: \.self)
        let updated = [inserted, first, selected]
        selection.selectDefault(inserted)
        let activationIndex = selection.index(in: updated, identifiedBy: \.self)
        XCTAssertEqual(activationIndex.map { updated[$0] }, selected)
        XCTAssertNil(selection.index(in: [inserted, first], identifiedBy: \.self))
        selection.move(by: 1, in: [inserted, first], identifiedBy: \.self)
        XCTAssertEqual(selection.id, inserted)
    }

    func testPendingReturnRespectsSelectionWhileCurrentQueryIsRefreshed() {
        let first = CommandID(rawValue: "first")
        let picked = CommandID(rawValue: "picked")
        let next = CommandID(rawValue: "next")
        var selection = LauncherResultSelection()
        var selectionQuery = "initial"
        func target(_ results: [CommandID], current: Bool = true) -> CommandID? {
            selection.selectPendingReturnTarget(in: results, query: current ? selectionQuery : "new",
                                                selectionQuery: &selectionQuery, identifiedBy: \.self,
                                                canActivate: { _ in true })
        }

        XCTAssertNil(target([]))
        XCTAssertEqual(target([first, picked]), first)
        selection.id = picked
        XCTAssertEqual(target([next, first, picked]), picked)
        XCTAssertNil(target([next, first]))
        XCTAssertEqual(selection.id, picked)
        XCTAssertEqual(target([next, picked], current: false), next)
        XCTAssertNil(target([], current: false))
    }

    func testPendingColorReturnBindsMenuSelectionBeforeActivation() throws {
        let old = CommandID(rawValue: "old")
        let calculator = CommandID(rawValue: "calculator")
        let rows = [calculator, old]
        var selection = LauncherResultSelection(id: old)
        var selectionQuery = "previous"
        let query = "#ff0000"
        func activate(_ results: [CommandID], allowed: Bool = true) -> CommandID? {
            selection.selectPendingReturnTarget(in: results, query: query, selectionQuery: &selectionQuery,
                                                identifiedBy: \.self, canActivate: { _ in allowed })
        }
        XCTAssertNil(activate(rows, allowed: false))
        XCTAssertEqual(selectionQuery, "previous")
        XCTAssertEqual(selection.id, old)

        XCTAssertEqual(activate(rows), calculator)
        XCTAssertEqual(selectionQuery, query)
        XCTAssertEqual(rows[try XCTUnwrap(selection.index(in: rows, identifiedBy: \.self))], calculator)
        let formats = try XCTUnwrap(CalculatorColor(selectionQuery)).formats
        XCTAssertEqual(formats.first(where: { $0.title == "Hex" })?.text.lowercased(), "#ff0000")
        XCTAssertTrue(formats.contains { $0.title == "RGBA" })
        selection.selectDefault(old)
        XCTAssertEqual(selection.id, calculator)

        selection.id = old
        XCTAssertNil(activate([calculator]))
        XCTAssertNil(selection.index(in: [calculator], identifiedBy: \.self))
        XCTAssertEqual(selection.id, old)
    }

    func testEscapeBehaviorDependsOnPageAndPreference() {
        let detail = PageID(rawValue: "release-note-detail")
        XCTAssertTrue(LauncherEscapeBehavior.backOrClose.returnsToParent(from: detail))
        XCTAssertFalse(LauncherEscapeBehavior.backOrClose.returnsToParent(from: .root))
        XCTAssertFalse(LauncherEscapeBehavior.closeWindow.returnsToParent(from: detail))
        XCTAssertFalse(LauncherEscapeBehavior.closeWindow.returnsToParent(from: .root))
    }

    func testNestedLauncherPagesRestoreTheirOwnParentQuery() {
        let list = PageID(rawValue: "list")
        let detail = PageID(rawValue: "detail")
        let child = PageID(rawValue: "child")
        var history = LauncherPageHistory()

        XCTAssertNil(history.transition(from: list, to: detail, parentOfCurrent: list, query: "list filter"))
        XCTAssertNil(history.transition(from: detail, to: child, parentOfCurrent: detail, query: "detail filter"))
        XCTAssertEqual(history.transition(from: child, to: detail, parentOfCurrent: list, query: ""), "detail filter")
        XCTAssertEqual(history.transition(from: detail, to: list, parentOfCurrent: nil, query: ""), "list filter")
    }

    func testUnrelatedLauncherEntryDoesNotRestoreAnOldQuery() {
        let list = PageID(rawValue: "list")
        let detail = PageID(rawValue: "detail")
        var history = LauncherPageHistory()

        XCTAssertNil(history.transition(from: list, to: detail, parentOfCurrent: list, query: "old filter"))
        XCTAssertNil(history.transition(from: detail, to: .root, parentOfCurrent: nil, query: ""))
        XCTAssertNil(history.transition(from: .root, to: detail, parentOfCurrent: list, query: "root filter"))
        XCTAssertNil(history.transition(from: detail, to: list, parentOfCurrent: nil, query: ""))
    }

    func testMenuSelectionKeepsAvailableActionOrFallsBackWhenItDisappears() {
        XCTAssertEqual(LauncherActionSelection.reconcile("cancel-script", enabledIDs: ["other", "cancel-script"]), "cancel-script")
        XCTAssertEqual(LauncherActionSelection.reconcile("cancel-script", enabledIDs: ["copy-script-output", "other"]), "copy-script-output")
        XCTAssertEqual(LauncherActionSelection.reconcile(nil, enabledIDs: ["copy-script-output"]), "copy-script-output")
        XCTAssertNil(LauncherActionSelection.reconcile("cancel-script", enabledIDs: []))
    }

    func testActionContextTracksSelectionAndPageVisit() {
        let contacts = PageID(rawValue: "contacts")
        let activation = UUID()
        var presentation = LauncherPagePresentation()
        _ = presentation.update(page: contacts, visible: true, activationID: activation)
        let open = presentation.actionContext(page: contacts, activationID: activation, selectionID: "first")
        XCTAssertNotNil(open)
        XCTAssertNotEqual(open, presentation.actionContext(page: contacts, activationID: activation, selectionID: "second"))
        XCTAssertNil(presentation.actionContext(page: contacts, activationID: UUID(), selectionID: "first"))
        XCTAssertNil(presentation.actionContext(page: .root, activationID: nil, selectionID: "first"))

        _ = presentation.update(page: contacts, visible: false, activationID: activation)
        XCTAssertNil(presentation.actionContext(page: contacts, activationID: activation, selectionID: "first"))
        _ = presentation.update(page: contacts, visible: true, activationID: activation)
        XCTAssertNotEqual(open, presentation.actionContext(page: contacts, activationID: activation, selectionID: "first"))
    }

    func testPageLifecycleDoesNotLeaveHiddenPageTwice() {
        let files = PageID(rawValue: "files")
        let notes = PageID(rawValue: "notes")
        var presentation = LauncherPagePresentation()

        XCTAssertEqual(presentation.update(page: .root, visible: true).activation, .enter)
        let toFiles = presentation.update(page: files, visible: true)
        XCTAssertEqual(toFiles.previousPage, .root)
        XCTAssertEqual(toFiles.deactivation, .root)
        XCTAssertEqual(toFiles.activation, .enter)
        XCTAssertNil(presentation.update(page: files, visible: true).activation)

        XCTAssertEqual(presentation.update(page: files, visible: false).deactivation, files)
        XCTAssertNil(presentation.update(page: files, visible: false).deactivation)
        XCTAssertEqual(presentation.update(page: files, visible: true).activation, .resume)
        XCTAssertEqual(presentation.update(page: files, visible: false).deactivation, files)

        let switchWhileHidden = presentation.update(page: notes, visible: false)
        XCTAssertEqual(switchWhileHidden.previousPage, files)
        XCTAssertNil(switchWhileHidden.deactivation)
        XCTAssertNil(switchWhileHidden.activation)
        XCTAssertEqual(presentation.update(page: notes, visible: true).activation, .enter)
    }

    func testPageReplacementWithSameIDLeavesOldActivationAndEntersNewOne() {
        let page = PageID(rawValue: "extension")
        let old = UUID()
        let replacement = UUID()
        var presentation = LauncherPagePresentation()

        XCTAssertEqual(presentation.update(page: page, visible: true, activationID: old).activation, .enter)
        let change = presentation.update(page: page, visible: true, activationID: replacement)
        XCTAssertEqual(change.deactivation, page)
        XCTAssertEqual(change.activation, .enter)
        XCTAssertNil(presentation.update(page: page, visible: true, activationID: replacement).deactivation)
        XCTAssertEqual(presentation.update(page: page, visible: false, activationID: replacement).deactivation, page)
        XCTAssertNil(presentation.update(page: page, visible: false, activationID: old).deactivation)
        XCTAssertEqual(presentation.update(page: page, visible: true, activationID: old).activation, .enter)
    }

    func testCancellingPasteReleasesLauncherFocusAndRejectsStaleCallbacks() throws {
        var paste = LauncherPaste()
        let clipboard = try XCTUnwrap(paste.begin(keepingLauncherOpen: true))
        XCTAssertTrue(paste.keepsLauncherOpen)
        XCTAssertNil(paste.begin(keepingLauncherOpen: false))

        paste.cancel()
        XCTAssertFalse(paste.isCurrent(clipboard))
        XCTAssertFalse(paste.keepsLauncherOpen)
        let file = try XCTUnwrap(paste.begin(keepingLauncherOpen: true))
        paste.finish(clipboard)
        XCTAssertTrue(paste.isCurrent(file))
        XCTAssertTrue(paste.keepsLauncherOpen)

        paste.cancel()
        XCTAssertFalse(paste.isCurrent(file))
        XCTAssertFalse(paste.keepsLauncherOpen)
        let next = try XCTUnwrap(paste.begin(keepingLauncherOpen: false))
        paste.finish(file)
        XCTAssertTrue(paste.isCurrent(next))
        XCTAssertFalse(paste.keepsLauncherOpen)
        paste.finish(next)
        XCTAssertFalse(paste.isPending)
    }

    func testLauncherReturnDelayIncludesBoundaryAndNever() {
        XCTAssertTrue(LauncherReturnDelay.immediately.shouldReturn(hiddenFor: 0))
        XCTAssertFalse(LauncherReturnDelay.after90Seconds.shouldReturn(hiddenFor: 89.9))
        XCTAssertTrue(LauncherReturnDelay.after90Seconds.shouldReturn(hiddenFor: 90))
        XCTAssertFalse(LauncherReturnDelay.never.shouldReturn(hiddenFor: 10_000))
    }

    func testSearchSensitivityFiltersWeakMatchesAndPreservesAliases() {
        func ranking(_ query: String, _ sensitivity: LauncherSearchRanking.Sensitivity) -> LauncherSearchRanking {
            LauncherSearchRanking(query: query, aliases: ["alias": "bc"], favorites: [], usage: [:],
                                  sensitivity: sensitivity)
        }
        XCTAssertNotNil(ranking("bc", .low).match(id: "fuzzy", title: "Abxdc"))
        // A single word avoids initials becoming an exact alternative.
        XCTAssertNil(ranking("bc", .medium).match(id: "fuzzy", title: "Abxdc"))
        XCTAssertNotNil(ranking("bc", .medium).match(id: "substring", title: "Abcd"))
        XCTAssertNil(ranking("bc", .high).match(id: "substring", title: "Abcd"))
        XCTAssertNotNil(ranking("bc", .high).match(id: "prefix", title: "Bcde"))
        XCTAssertNotNil(ranking("bc", .high).match(id: "alias", title: "Utility"))
        XCTAssertNotNil(ranking("", .high).match(id: "default", title: "Utility"))
    }

    func testLauncherSingleTypingError() throws {
        for sensitivity in [LauncherSearchRanking.Sensitivity.low, .medium] {
            for (typed, title) in [("safrai", "Safari"), ("safzri", "Safari"), ("safri", "Safari"),
                                   ("saffari", "Safari"), ("safair", "Safari"), ("asfari", "Safari"),
                                   ("calucl", "Calculator"), ("clipbaord", "Search Clipboard History"),
                                   ("jiantiebna", "剪贴板历史"), ("ＦＩＮＤＲＥ", "Finder"),
                                   ("visual stduio", "Visual Studio Code"), ("vcs", "VSC")] {
                let rank = LauncherSearchRanking(query: typed, aliases: [:], favorites: [], usage: [:], sensitivity: sensitivity)
                XCTAssertNotNil(rank.match(id: "app", title: title), typed)
            }
        }
    }

    func testLauncherTypoPriorityAndLimits() throws {
        func ranking(_ text: String, _ sensitivity: LauncherSearchRanking.Sensitivity = .medium) -> LauncherSearchRanking {
            .init(query: text, aliases: ["alias": "finder"], favorites: ["typo"], usage: ["typo": 999], sensitivity: sensitivity)
        }
        let rank = ranking("findre")
        let typo = try XCTUnwrap(rank.match(id: "typo", title: "Finder"))
        XCTAssertTrue(try XCTUnwrap(rank.match(id: "exact", title: "Findre")).precedes(typo))
        XCTAssertTrue(try XCTUnwrap(rank.match(id: "prefix", title: "Findre Pro")).precedes(typo))
        XCTAssertTrue(try XCTUnwrap(rank.match(id: "keyword", title: "Utility", names: ["findre"])).precedes(typo))
        XCTAssertNotNil(rank.match(id: "alias", title: "Utility"))
        XCTAssertNotNil(rank.match(id: "keyword", title: "Utility", names: ["finder"]))
        XCTAssertNil(ranking("findre", .high).match(id: "app", title: "Finder"))
        for (text, title) in [("fi", "If"), ("fin", "Fun"), ("fxndzr", "Finder"),
                              ("f1nder", "Finder"), ("f?nder", "Finder"), ("fndre", "Finder")] {
            XCTAssertNil(ranking(text).match(id: "other", title: title), text)
        }
    }

    func testCorrectedTitleOutranksWeakSubsequenceButNotLiteralHits() throws {
        let rank = LauncherSearchRanking(query: "findr", aliases: ["alias": "findr"], favorites: ["weak"], usage: ["weak": 999])
        let finder = try XCTUnwrap(rank.match(id: "finder", title: "Finder"))
        let weak = try XCTUnwrap(rank.match(id: "weak", title: "Friendly Streaming"))
        XCTAssertTrue(finder.precedes(weak))
        for candidate in [rank.match(id: "exact", title: "Findr"), rank.match(id: "prefix", title: "Findr Pro"),
                          rank.match(id: "keyword", title: "Utility", names: ["findr"]),
                          rank.match(id: "both", title: "Friendly Streaming", names: ["findr"]),
                          rank.match(id: "alias", title: "Other")] {
            XCTAssertTrue(try XCTUnwrap(candidate).precedes(finder))
        }
    }

    func testCorrectionStartsAtInteriorWordOnly() {
        for text in ["remote desktpo", "remotedesktpo", "remote desktoop", "remote desktp"] {
            let rank = LauncherSearchRanking(query: text, aliases: [:], favorites: [], usage: [:], sensitivity: .medium)
            XCTAssertNotNil(rank.match(id: "rd", title: "Microsoft Remote Desktop"), text)
            XCTAssertNotNil(rank.match(id: "rd", title: "Remote Desktop"), text)
            XCTAssertNil(rank.match(id: "mid", title: "Microsoft Xremote Desktop"), text)
        }
        let two = LauncherSearchRanking(query: "remtoe desktpo", aliases: [:], favorites: [], usage: [:], sensitivity: .medium)
        XCTAssertNil(two.match(id: "rd", title: "Microsoft Remote Desktop"))
    }

    func testSyntheticTypoRankingWorkload() {
        let names = (0..<1000).map { "Example Suite \($0) Remote Desktop" }
        let prepared = Dictionary(uniqueKeysWithValues: names.map { ($0, SearchRanker.prepareName($0)) })
        var times = [Double]()
        var hits = 0
        for query in ["remote desktpo", "findr", "remtoe desktop", "unrelated", "remote desktop"] {
            let rank = LauncherSearchRanking(query: query, aliases: [:], favorites: [], usage: [:], sensitivity: .medium)
            let start = ProcessInfo.processInfo.systemUptime
            let count = names.reduce(0) { sum, name in
                sum + (rank.match(id: name, title: name, prepareName: { prepared[$0]! }) == nil ? 0 : 1)
            }
            times.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
            hits += count
        }
        print("SYNTHETIC_RANKING 1000 names ms=\(times) hits=\(hits)")
        XCTAssertEqual(hits, 3000)
    }

    func testInvisibleOnlyQueryDoesNotPromoteSystemSettings() {
        let rank = LauncherSearchRanking(query: "\u{200B}", aliases: [:], favorites: [], usage: [:])
        XCTAssertNil(rank.match(id: "settings", title: "系统设置", kind: .systemSetting))
    }

    func testRankingKeepsMatchQualityAheadOfFavoritesAndFrequency() {
        let exact = SearchResultRank(score:1000,favorite:false,uses:0,title:"A",id:"1")
        let fuzzy = SearchResultRank(score:300,favorite:true,uses:999,title:"B",id:"2")
        XCTAssertTrue(exact.precedes(fuzzy)); XCTAssertFalse(fuzzy.precedes(exact))
        XCTAssertTrue(SearchResultRank(score:800,favorite:true,uses:0,title:"B",id:"2").precedes(SearchResultRank(score:800,favorite:false,uses:50,title:"A",id:"1")))
    }
    func testShortcutValidationAndTapSequence() {
        XCTAssertNotNil(ShortcutValidation.conflict(in:["a":.launcher,"b":.launcher]))
        XCTAssertNotNil(ShortcutValidation.conflict(in:["a":Shortcut(key:0,modifiers:0)]))
        XCTAssertNotNil(ShortcutValidation.conflict(in:["a":Shortcut(key:0,modifiers:256)]))
        XCTAssertNil(ShortcutValidation.conflict(in:["a":.launcher]))
        var tap = ModifierTapTracker()
        XCTAssertFalse(tap.update(pressed:true,time:1)); XCTAssertFalse(tap.update(pressed:false,time:1.1))
        XCTAssertFalse(tap.update(pressed:true,time:1.2)); XCTAssertTrue(tap.update(pressed:false,time:1.3))
        tap.cancel(); XCTAssertFalse(tap.update(pressed:true,time:2)); XCTAssertFalse(tap.update(pressed:false,time:2.8))
    }
    func testRealCatalogSearchBaseline() throws {
        let roots = ProcessInfo.processInfo.environment["KEYLANE_TEST_CATALOG_ROOT"].map { [$0] } ?? ApplicationCatalog.defaultRoots
        let apps = ApplicationCatalog.scan(roots: roots, excluded: [], languages: ["zh-Hans-CN"])
        guard !apps.isEmpty else { throw XCTSkip("No installed applications available") }
        var samples: [Double] = []
        for query in ["系统", "System Settings", "xtsz", "Terminal", "vsc", "Safari", "计算器", "Calculator", "设置", "mail", "notes", "finder"] {
            let start = Date()
            let matches = apps.compactMap { $0.identity.score(query: query) }
            samples.append(Date().timeIntervalSince(start))
            if query == "系统" || query == "System Settings" { XCTAssertFalse(matches.isEmpty, "No matches for \(query)") }
        }
        let sorted = samples.sorted()
        print("CORE_SEARCH_BASELINE apps=\(apps.count) p95_ms=\(sorted[min(sorted.count-1, Int(Double(sorted.count)*0.95))]*1000)")
    }
    func testArgumentsAreParsedWithoutShellExpansion() throws {
        XCTAssertEqual(try ArgumentParser.parse("--name 'two words' \"\" x\\ y $(echo)"),["--name","two words","","x y","$(echo)"])
        XCTAssertThrowsError(try ArgumentParser.parse("'unfinished"))
        XCTAssertThrowsError(try ArgumentParser.parse("trailing\\"))
    }
}
