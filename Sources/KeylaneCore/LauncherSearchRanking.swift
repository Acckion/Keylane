import Foundation

/// Query-specific ranking policy shared by launcher command providers.
public struct LauncherSearchRanking {
    public enum Kind: Equatable { case command, file, calculator, systemSetting }

    public enum Sensitivity: String, CaseIterable {
        case low, medium, high

        fileprivate var minimumScore: Int {
            switch self {
            case .low: 0
            case .medium: 600
            case .high: 800
            }
        }
    }

    private static let explicitMatchPriority = 4

    private let query: SearchRanker.Query
    private let typo: LauncherTypoQuery?
    private let trimmedQuery: String
    private let settingsQuery: SearchRanker.Query
    private let hasSettingsQuery: Bool
    private let aliases: [String: String]
    private let favorites: Set<String>
    private let usage: [String: Int]
    private let sensitivity: Sensitivity
    private let history: SearchUsageHistory
    private let queryKey: String?
    private let now: Date
    private let rankFile: (String) -> Int

    public init(query: String, aliases: [String: String], favorites: Set<String>, usage: [String: Int], sensitivity: Sensitivity = .low,
                history: SearchUsageHistory = .init(), now: Date = .now) {
        self.query = SearchRanker.Query(query)
        typo = sensitivity == .high ? nil : LauncherTypoQuery(self.query.compact)
        trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let settingsText = SystemSettingsCatalog.pageQuery(query)
        settingsQuery = SearchRanker.Query(settingsText)
        hasSettingsQuery = !settingsText.isEmpty
        self.aliases = aliases
        self.favorites = favorites
        self.usage = usage
        self.sensitivity = sensitivity
        self.history = history
        self.now = now
        queryKey = SearchUsageHistory.queryKey(query)
        rankFile = FileSearchRules.ranker(for: query)
    }

    public func match(id: String, title: String, names: [String] = [], kind: Kind = .command,
                      prepareName: (String) -> SearchRanker.Name = SearchRanker.prepareName) -> SearchResultRank? {
        let score: Int
        let priority: Int
        switch kind {
        case .calculator:
            score = 2000
            priority = Self.explicitMatchPriority
        case .file:
            score = rankFile(title)
            priority = 0
        case .command, .systemSetting:
            let alias = aliases[id] ?? ""
            let namesQuery = kind == .systemSetting ? settingsQuery : query
            // Preserve the original scores and prepare each name only once.
            // A corrected title must not outrank a literal keyword or alias.
            var correction = 0
            func match(_ name: String, _ query: SearchRanker.Query, correctionScore: Int) -> Int {
                if query.isEmpty { return 0 }
                guard !name.isEmpty else { return -1 }
                let prepared = prepareName(name)
                let score = SearchRanker.score(prepared, query: query) ?? -1
                if kind == .command, score < 600, correction < correctionScore,
                   let typo, typo.matches(prepared) {
                    correction = correctionScore
                }
                return score
            }

            let aliasScore = match(alias, query, correctionScore: 450)
            let titleScore = match(title, namesQuery, correctionScore: 500)
            let keywordScore = names.reduce(-1) { max($0, match($1, namesQuery, correctionScore: 450)) }
            let best = max(aliasScore, titleScore, keywordScore)
            if best < 600, correction > 0 {
                return result(id: id, title: title, score: correction, priority: 0, groupCloseMatches: false)
            }
            guard best >= 0 else { return nil }
            let minimum = kind == .systemSetting && hasSettingsQuery ? 600
                : kind == .command && !trimmedQuery.isEmpty ? sensitivity.minimumScore : 0
            guard best >= minimum else { return nil }

            let aliasOptions: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
            let matchesAlias = !query.isEmpty && !alias.isEmpty
            if matchesAlias && alias.compare(trimmedQuery, options: aliasOptions) == .orderedSame {
                score = 1500
                priority = 3
            } else if matchesAlias && alias.range(of: trimmedQuery, options: aliasOptions.union(.anchored)) != nil {
                score = 1400
                priority = 2
            } else if titleScore >= minimum && titleScore > 0 && (typo == nil || titleScore >= 600) {
                score = titleScore
                priority = 1
            } else {
                // Compare weak subsequences, corrections and literal keywords by score.
                // A weak title must neither outrank a correction nor mask a stronger keyword.
                score = best
                priority = 0
            }
        }
        return result(id: id, title: title, score: score, priority: priority, groupCloseMatches: kind == .command)
    }

    public func explicitResult(id: String, title: String, score: Int) -> SearchResultRank {
        result(id: id, title: title, score: score, priority: Self.explicitMatchPriority, groupCloseMatches: false)
    }

    private func result(id: String, title: String, score: Int, priority: Int, groupCloseMatches: Bool) -> SearchResultRank {
        let activity = history.scores(for: id, queryKey: queryKey, at: now)
        let count = max(0, usage[id, default: 0])
        // A small capped contribution keeps legacy usage useful while recent selections decay.
        let legacyWeight = min(0.75, log2(1 + Double(count)) / 8)
        let band = groupCloseMatches && (1...300).contains(score) ? (score - 1) / 20 * 20 + 1 : score
        return SearchResultRank(score: score, favorite: favorites.contains(id), uses: count,
                                title: title, id: id, priority: priority, relevanceBand: band,
                                queryUsage: activity.query, overallUsage: activity.overall + legacyWeight)
    }
}

/// Match one edit at a word or transliteration prefix. After the first mismatch
/// the remaining suffix must agree exactly, so no edit-distance matrix is needed.
private struct LauncherTypoQuery {
    private let letters: [UInt8]

    init?(_ compact: String) {
        guard (3...64).contains(compact.utf8.count), compact.utf8.allSatisfy(Self.isLetter) else { return nil }
        letters = Array(compact.utf8)
    }

    private static func isLetter(_ byte: UInt8) -> Bool { (97...122).contains(byte) }

    func matches(_ name: SearchRanker.Name) -> Bool {
        matches(name.plain) || (name.latin != name.plain && matches(name.latin, wordStarts: name.latinWordStarts))
    }

    private func matches(_ text: String, wordStarts: [Int] = []) -> Bool {
        text.utf8.withContiguousStorageIfAvailable { matches($0, wordStarts: wordStarts) }
            ?? Array(text.utf8).withUnsafeBufferPointer { matches($0, wordStarts: wordStarts) }
    }

    private func matches(_ bytes: UnsafeBufferPointer<UInt8>, wordStarts: [Int]) -> Bool {
        let count = letters.count
        guard bytes.count >= count - 1 else { return false }
        var boundaries = wordStarts.makeIterator()
        var nextBoundary = boundaries.next()
        for start in 0...(bytes.count - count + 1) {
            let followsSpace = start == nextBoundary
            if followsSpace { nextBoundary = boundaries.next() }
            guard Self.isLetter(bytes[start]),
                  start == 0 || followsSpace || !Self.isLetter(bytes[start - 1]) else { continue }
            let available = bytes.count - start
            var i = 0
            while i < count && i < available && letters[i] == bytes[start + i] { i += 1 }
            guard i < count else { return true }
            func suffix(_ queryIndex: Int, _ nameIndex: Int) -> Bool {
                let length = count - queryIndex
                guard nameIndex + length <= available else { return false }
                for offset in 0..<length where letters[queryIndex + offset] != bytes[start + nameIndex + offset] {
                    return false
                }
                return true
            }
            // Three letters are ambiguous. Only correct swaps of a complete word.
            if i + 1 < count, i + 1 < available,
               letters[i] == bytes[start + i + 1], letters[i + 1] == bytes[start + i],
               suffix(i + 2, i + 2),
               count > 3 || available == count || !Self.isLetter(bytes[start + count]) { return true }
            guard count >= 4 else { continue }
            if i < available && Self.isLetter(bytes[start + i]) {
                if suffix(i + 1, i + 1) || suffix(i, i + 1) { return true }
            }
            if suffix(i + 1, i) { return true }
        }
        return false
    }
}
