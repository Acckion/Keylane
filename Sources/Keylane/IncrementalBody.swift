import Foundation
import CoreServices
import NaturalLanguage
import KeylaneCore

// A query owns its notifications, timer and cached candidates.
final class IncrementalBody {
    private var query: MDQuery?
    // A stopped query is an immutable snapshot. Only extract MDItem attributes
    // as pages are requested, with no live subscription between scrolls.
    private var snapshot: MDQuery?
    private var sortedByDate = false
    var hasNextBatch: Bool { snapshot != nil }
    private(set) var candidateCount = 0
    private(set) var inspectedCount = 0
    private var observations: [NSObjectProtocol] = []
    private var deferred: DispatchWorkItem?
    private var preview: DispatchWorkItem?
    private var next = 0
    private var prefix: [MDItem] = []
    private var hits: [RankedFile] = []
    private var seen: Set<String> = []
    private var sent = 0
    private var previewLimit = 200
    private var scheduled = false
    deinit { stop() }
    private(set) var done = true
    private(set) var gatherMS: Int?
    private(set) var rows: [RankedFile] = []

    #if KEYLANE_FILE_EVENT_TESTING
    var testSearch: ((String, [String], @escaping ([String]) -> Void) -> Void)?
    private var generation = 0
    #endif

    func stop() {
        #if KEYLANE_FILE_EVENT_TESTING
        generation &+= 1
        #endif
        preview?.cancel()
        preview = nil
        deferred?.cancel()
        deferred = nil
        observations.forEach(NotificationCenter.default.removeObserver)
        observations.removeAll()
        if let query { MDQueryStop(query) }
        query = nil
        snapshot = nil
        sortedByDate = false
        candidateCount = 0
        inspectedCount = 0
        done = true
        gatherMS = nil
        scheduled = false
        sent = 0
        rows = []
        resetCandidates()
    }

    private func resetCandidates() {
        next = 0
        prefix = []
        hits = []
        seen = []
    }

    static func predicate(for term: String) -> String? {
        guard FileSearchRules.allowsAutomaticContent(term),
              !term.unicodeScalars.contains(where: { [34, 42, 63, 92].contains($0.value) || $0.value < 32 }) else { return nil }
        let words = FileSearchRules.tokens(term)
        guard !words.isEmpty else { return nil }
        return words.map { word in
            func contains(_ text: String) -> String { "kMDItemTextContent == \"*\(text)*\"cd" }
            var body = contains(word)
            // Spotlight indexes some unspaced CJK compounds as separate words.
            // Keep literal hits and require every component for the tokenized alternative.
            if word.count > 2, word.range(of: #"[\p{sc=Han}\p{sc=Hiragana}\p{sc=Katakana}\p{sc=Hangul}]"#,
                                         options: .regularExpression) != nil {
                let tokenizer = NLTokenizer(unit: .word)
                tokenizer.string = word
                let parts = tokenizer.tokens(for: word.startIndex..<word.endIndex).map { String(word[$0]) }
                if (2...8).contains(parts.count), parts.joined() == word {
                    body = "(\(body) || (\(parts.map(contains).joined(separator: " && "))))"
                }
            }
            // Single-word name hits already come from the local index.
            if words.count == 1 { return body }
            return "(kMDItemFSName == \"*\(word)*\"cd || \(body))"
        }.joined(separator: " && ")
    }

    static func hit(path: String, attribute: (CFString) -> Any?) -> RankedFile {
        let url = URL(fileURLWithPath: path, isDirectory: false)
        let modified = attribute(kMDItemFSContentChangeDate) as? Date
            ?? attribute(kMDItemContentModificationDate) as? Date ?? .distantPast
        return RankedFile(file: .init(url: url, name: url.lastPathComponent, modified: modified, matchesContent: true), score: 100)
    }

    func request(_ term: String, roots: [String], local: [RankedFile], limit: Int = 200, changed: @escaping () -> Void) {
        guard !scheduled, !roots.isEmpty, let predicate = Self.predicate(for: term) else { return }
        scheduled = true
        previewLimit = limit
        let names = local.filter { !$0.file.matchesContent && $0.score > 100 }
        // Only skip when no body result could enter the requested page.
        if names.count >= limit { return }
        done = false
        #if KEYLANE_FILE_EVENT_TESTING
        if let testSearch {
            let ticket = generation
            testSearch(term, roots) { [weak self] paths in
                DispatchQueue.main.async {
                    guard let self, self.generation == ticket else { return }
                    self.rows = paths.map { path in
                        Self.hit(path: path) { _ in
                            try? URL(fileURLWithPath: path).resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                        }
                    }.sorted { $0.precedes($1) }
                    self.done = true
                    changed()
                }
            }
            return
        }
        #endif
        let work = DispatchWorkItem { [weak self] in
            self?.begin(predicate, roots: roots, changed: changed)
        }
        deferred = work
        if names.isEmpty { work.perform() }
        else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.025, execute: work) }
    }

    private func begin(_ predicate: String, roots: [String], changed: @escaping () -> Void) {
        guard let q = MDQueryCreate(nil, predicate as CFString, nil, [kMDItemFSContentChangeDate!, kMDItemPath!] as CFArray) else {
            done = true
            changed()
            return
        }
        query = q
        sortedByDate = MDQuerySetSortOptionFlagsForAttribute(
            q, kMDItemFSContentChangeDate, UInt32(kMDQueryReverseSortOrderFlag.rawValue))
        MDQuerySetSearchScope(q, roots as CFArray, 0)
        MDQuerySetDispatchQueue(q, .main)
        var params = MDQueryGetBatchingParameters(q)
        params.first_max_num = 1
        params.first_max_ms = 1
        params.progress_max_num = 1
        params.progress_max_ms = 12
        MDQuerySetBatchingParameters(q, params)
        let started = ProcessInfo.processInfo.systemUptime
        let finish = Notification.Name(kMDQueryDidFinishNotification as String)
        let progress = Notification.Name(kMDQueryProgressNotification as String)
        for name in [progress, finish] {
            let token = NotificationCenter.default.addObserver(forName:name,object:q,queue:nil) { [weak self] _ in
                guard let self, self.query === q, !self.done else { return }
                let final = name == finish
                let count = MDQueryGetResultCount(q)
                if !final && count >= 4 && MDQueryGetBatchingParameters(q).progress_max_num == 1 {
                    var batch = MDQueryGetBatchingParameters(q)
                    batch.progress_max_num = 64
                    batch.progress_max_ms = 25
                    MDQuerySetBatchingParameters(q, batch)
                }
                // During gathering, only produce previews until the viewport is filled.
                if !final && (self.sent >= self.previewLimit || count <= self.next) { return }
                if final {
                    self.gatherMS = Int((ProcessInfo.processInfo.systemUptime - started) * 1000)
                    self.preview?.cancel()
                    self.observations.forEach(NotificationCenter.default.removeObserver)
                    self.observations.removeAll()
                    self.candidateCount = count
                    if self.sortedByDate {
                        // Gathering can reorder the entire prefix. Re-read the
                        // final first page before trusting any provisional order.
                        MDQueryStop(q)
                        self.query = nil
                        self.snapshot = q
                        self.resetCandidates()
                        self.rows = []
                        self.done = true
                        self.readNextBatch()
                        changed()
                    } else {
                        self.finish(q, count: count, changed: changed)
                    }
                    return
                }
                self.consume(q, count:count, final:false)
                if !final && self.sent > 0 && self.hits.count < self.previewLimit {
                    if self.preview == nil {
                        let pending = DispatchWorkItem { [weak self] in
                            guard let self, self.query === q, !self.done else { return }
                            self.preview = nil
                            self.rows = self.hits.sorted { $0.precedes($1) }
                            self.sent = self.rows.count
                            changed()
                        }
                        self.preview = pending
                        DispatchQueue.main.asyncAfter(deadline:.now() + 0.016, execute:pending)
                    }
                    return
                }
                self.preview?.cancel()
                self.preview = nil
                if !self.hits.isEmpty {
                    self.rows = self.hits.sorted { $0.precedes($1) }
                    self.sent = self.rows.count
                    changed()
                }
            }
            observations.append(token)
        }
        if !MDQueryExecute(q,0) { stop(); changed() }
    }

    // The system may have delivered the next batch before the user scrolled.
    // Consume it now without waiting for another progress or finish notification.
    func extendPreview(to limit: Int) {
        guard let query, !done, !observations.isEmpty, limit > previewLimit else { return }
        previewLimit = limit
        consume(query, count: MDQueryGetResultCount(query), final: false)
        rows = hits.sorted { $0.precedes($1) }
        sent = rows.count
    }

    func readNextBatch(keeping accepted: Set<String>? = nil) {
        guard let snapshot else { return }
        if let accepted {
            // The caller exhausted the previous batch after filtering. Avoid
            // repeating failed owner and ignore checks on every refill.
            hits.removeAll { !accepted.contains($0.file.id) }
        }
        let count = MDQueryGetResultCount(snapshot)
        consume(snapshot, count: count, final: true)
        inspectedCount = next
        rows = hits.sorted { $0.precedes($1) }
        if next >= count { self.snapshot = nil }
    }

    private func finish(_ q: MDQuery, count: Int, changed: @escaping () -> Void) {
        guard query === q else { return }
        consume(q, count: count, final: true)
        prefix = []
        if next < count {
            DispatchQueue.main.async { [weak self] in self?.finish(q, count: count, changed: changed) }
            return
        }
        MDQueryStop(q)
        query = nil
        done = true
        let results = hits
        resetCandidates()
        rows = results.sorted { $0.precedes($1) }
        changed()
    }

    private func consume(_ q: MDQuery, count: Int, final: Bool) {
        // MDQuery may change order. Validate retained item identities before reusing previews.
        if count < next || (final && prefix.enumerated().contains { i, item in
            MDQueryGetResultAtIndex(q,i) != UnsafeRawPointer(Unmanaged.passUnretained(item).toOpaque())
        }) { resetCandidates() }
        let end = min(count, final ? next + 100 : previewLimit)
        while next < end {
            let index = next
            next += 1
            // Sort keys are already held by MDQuery. A separate MDItem fetch
            // for each attribute would add synchronous work to every scroll.
            func cached(_ key: CFString) -> AnyObject? {
                guard let raw = MDQueryGetAttributeValueOfResultAtIndex(q, key, index) else { return nil }
                return Unmanaged<AnyObject>.fromOpaque(raw).takeUnretainedValue()
            }
            if sortedByDate, let path = cached(kMDItemPath) as? String,
               let date = cached(kMDItemFSContentChangeDate) as? Date {
                if seen.insert(path).inserted { hits.append(Self.hit(path: path) { _ in date }) }
                continue
            }
            guard let raw = MDQueryGetResultAtIndex(q,index) else { continue }
            let item = Unmanaged<MDItem>.fromOpaque(raw).takeUnretainedValue()
            if !final && !sortedByDate { prefix.append(item) }
            guard let path = MDItemCopyAttribute(item,kMDItemPath) as? String,
                  seen.insert(path).inserted else { continue }
            hits.append(Self.hit(path: path) { MDItemCopyAttribute(item, $0) })
        }
    }
}
