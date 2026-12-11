// Synthetic status projection only: no browser files or application services.
func expect(_ condition: @autoclosure () -> Bool, _ label: String) { precondition(condition(), label); print("PASS " + label) }
func state(_ loading: Bool = false, _ count: Int = 0, _ issues: [BookmarkBrowser: BrowserBookmarkCatalog.Issue] = [:], _ filter: String = "") -> BrowserBookmarkPresentation {
    .init(loading: loading, resultCount: count, issues: issues, filter: filter)
}
expect(state(true, 0, [.safari: .permission]).state == .loading, "loading does not report empty or failure")
expect(state(false, 0, [.safari: .permission]).state == .failure, "permission failure is not no matches")
expect(state(false, 0, [.chrome: .unreadable]).state == .failure, "unreadable source is not no matches")
expect(state(false, 0, [.edge: .encrypted]).state == .failure, "encrypted source is not no matches")
let partial = state(false, 1, [.safari: .permission, .chrome: .unreadable])
expect(partial.state == .results && partial.notices.count == 2, "partial failure retains readable results and notices")
expect(state(true, 1, [.safari: .permission]).state == .results, "refresh retains existing results")
expect(state(false, 0, [.safari: .permission], BookmarkBrowser.chrome.rawValue).state == .empty, "other browser error does not affect selected browser")
expect(state().state == .empty, "successful query without matches is empty")
print("BROWSER_BOOKMARK_STATUS_PASS")
