import Foundation

extension MacOSReviewedViewSession {
    /// Bounded values only. Functions remain in the current guest revision.
    package struct Artwork: Decodable, Equatable, Hashable, Sendable {
        package let source: String
        package let darkSource: String?
        package let fallback: String?
        package let tintColor: String?
        package let darkTintColor: String?
        package let mask: String?
        var valid: Bool {
            !source.isEmpty && source.utf8.count <= 2048 && (fallback?.utf8.count ?? 0) <= 256
                && bounded(darkSource, 2048, required: darkSource != nil)
                && bounded(tintColor, 64) && bounded(darkTintColor, 64)
                && (mask == nil || mask == "circle" || mask == "roundedRectangle")
        }
    }

    package struct Metadata: Decodable, Equatable, Sendable {
        package enum Kind: String, Decodable, Sendable { case label, link, separator, tags }
        package struct Tag: Decodable, Equatable, Sendable {
            package let text: String
            package let color: String?
            package let darkColor: String?
            package let icon: Artwork?
            package let actionID: String?
            var valid: Bool {
                bounded(text, 256, required: icon == nil) && bounded(color, 32) && bounded(darkColor, 32) && icon?.valid != false
                    && bounded(actionID, 96, required: actionID != nil)
            }
        }
        package let kind: Kind
        package let title: String?
        package let text: String?
        package let dateMilliseconds: Double?
        package let color: String?
        package let darkColor: String?
        package var labelDate: Date? {
            guard kind == .label, let dateMilliseconds, abs(dateMilliseconds) <= 8.64e15 else { return nil }
            return Date(timeIntervalSince1970: dateMilliseconds / 1_000)
        }
        package let target: String?
        package let icon: Artwork?
        package let tags: [Tag]?
        var valid: Bool {
            guard bounded(title, 256, required: kind != .separator), bounded(text, 2048),
                  bounded(target, 2048), icon?.valid != false else { return false }
            if kind != .label, dateMilliseconds != nil || color != nil || darkColor != nil { return false }
            if dateMilliseconds != nil, labelDate == nil || text == nil { return false }
            if color != nil || darkColor != nil {
                guard text != nil, dateMilliseconds == nil, bounded(color, 32), bounded(darkColor, 32) else { return false }
            }
            switch kind {
            case .separator: return title == nil && text == nil && icon == nil && target == nil && tags == nil
            case .label: return target == nil && tags == nil
            case .link: return icon == nil && tags == nil && bounded(target, 2048, required: true)
            case .tags: return text == nil && target == nil && icon == nil
                && tags.map { $0.count <= 16 && $0.allSatisfy(\.valid) } == true
            }
        }
    }

    package struct Document: Decodable, Equatable, Sendable {
        package let markdown: String
        package let metadata: [Metadata]
        package let isLoading: Bool?
        var valid: Bool { bounded(markdown, 24 * 1024) && Self.validMetadata(metadata) }
        static func validMetadata(_ items: [Metadata]) -> Bool {
            let ids = items.flatMap { $0.tags?.compactMap(\.actionID) ?? [] }
            return items.count <= 32 && items.allSatisfy(\.valid) && Set(ids).count == ids.count
        }
    }

    package struct ListSnapshot: Decodable, Equatable, Sendable {
        package struct Row: Decodable, Equatable, Identifiable, Sendable {
            package struct Accessory: Decodable, Equatable, Sendable {
                package let text: String?
                package let tag: String?
                private let dateMilliseconds: Double?
                private let tagDateMilliseconds: Double?
                package let color: String?
                package let darkColor: String?
                package let tagColor: String?
                package let tagDarkColor: String?
                package let tooltip: String?
                package let icon: Artwork?

                package var date: Date? { Self.date(from: dateMilliseconds) }
                package var tagDate: Date? { Self.date(from: tagDateMilliseconds) }

                private static func date(from milliseconds: Double?) -> Date? {
                    guard let milliseconds, abs(milliseconds) <= 8.64e15 else { return nil }
                    return Date(timeIntervalSince1970: milliseconds / 1_000)
                }

                var valid: Bool {
                    bounded(text, 256) && bounded(tag, 256) && bounded(color, 32) && bounded(darkColor, 32)
                        && bounded(tagColor, 32) && bounded(tagDarkColor, 32)
                        && (dateMilliseconds == nil || date != nil)
                        && (tagDateMilliseconds == nil || (tagDate != nil && tag == nil))
                        && bounded(tooltip, 256) && icon?.valid != false
                }
            }
            package let id: String
            package let glyph: String?
            package let color: String?
            package let darkColor: String?
            package let gridTitle: String?
            package let gridTooltip: String?
            package let title: String
            package let subtitle: String?
            package let keywords: [String]?
            package let icon: Artwork?
            package let accessories: [Accessory]?
            var valid: Bool {
                bounded(id, 96, required: true) && bounded(title, 512, required: true)
                    && bounded(subtitle, 512) && bounded(glyph, 128) && bounded(color, 64) && bounded(darkColor, 64)
                    && bounded(gridTitle, 512) && bounded(gridTooltip, 256) && icon?.valid != false
                    && (keywords.map { $0.count <= 12 && $0.allSatisfy { bounded($0, 128) } } ?? true)
                    && (accessories.map { $0.count <= 4 && $0.allSatisfy(\.valid) } ?? true)
            }
        }
        package struct Section: Decodable, Equatable, Sendable {
            package let title: String?
            package let subtitle: String?
            package let rows: [Row]
            package let grid: Grid?
            var valid: Bool { bounded(title, 256) && bounded(subtitle, 256) && grid?.valid != false && rows.allSatisfy(\.valid) }
        }
        package struct Dropdown: Decodable, Equatable, Sendable {
            package struct Option: Decodable, Equatable, Sendable {
                package let value: String
                package let title: String
                package let keywords: [String]?
                package let icon: Artwork?
                var valid: Bool {
                    bounded(value, 96, required: true) && bounded(title, 256, required: true) && icon?.valid != false
                        && (keywords.map { $0.count <= 12 && $0.allSatisfy { bounded($0, 128) } } ?? true)
                }
            }
            package struct Section: Decodable, Equatable, Sendable {
                package let title: String?
                package let options: [Option]
                var valid: Bool { bounded(title, 256) && options.allSatisfy(\.valid) }
            }
            package let sections: [Section]
            package let value: String?
            package let unmatchedTitle: String?
            package let tooltip: String?
            package let placeholder: String?
            package let observesQuery: Bool?
            package let filtering: Bool?
            package let isLoading: Bool?
            package let throttle: Bool?
            package var options: [Option] { sections.flatMap(\.options) }
            var valid: Bool {
                let values = options.map(\.value)
                return sections.count <= 16 && values.count <= 100 && Set(values).count == values.count
                    && sections.allSatisfy(\.valid) && bounded(tooltip, 256) && bounded(placeholder, 256)
                    && (value.map(values.contains) ?? true)
                    && bounded(unmatchedTitle, 96) && (unmatchedTitle == nil || value == nil)
            }
        }
        package struct Empty: Decodable, Equatable, Sendable {
            package let title: String?
            package let description: String?
            package let icon: Artwork?
            var valid: Bool { bounded(title, 256) && bounded(description, 1024) && icon?.valid != false }
        }

        package struct Grid: Decodable, Equatable, Sendable {
            package let columns: Int
            package let inset: String
            package let fit: String
            package let aspectRatio: Double

            private enum CodingKeys: String, CodingKey { case columns, inset, fit, aspectRatio }

            package init(from decoder: any Decoder) throws {
                let fields = try decoder.container(keyedBy: CodingKeys.self)
                columns = try fields.decode(Int.self, forKey: .columns)
                inset = try fields.decode(String.self, forKey: .inset)
                fit = try fields.decode(String.self, forKey: .fit)
                if let ratio = try? fields.decode(Double.self, forKey: .aspectRatio) {
                    aspectRatio = ratio
                } else {
                    // Signed bundles already in use can forward the SDK's raw
                    // string enum. Normalize at the host boundary so they don't
                    // need a new build or authorization to render.
                    let literal = try fields.decode(String.self, forKey: .aspectRatio)
                    switch literal {
                    case "1": aspectRatio = 1
                    case "3/2": aspectRatio = 3.0 / 2
                    case "2/3": aspectRatio = 2.0 / 3
                    case "4/3": aspectRatio = 4.0 / 3
                    case "3/4": aspectRatio = 3.0 / 4
                    case "16/9": aspectRatio = 16.0 / 9
                    case "9/16": aspectRatio = 9.0 / 16
                    default: throw DecodingError.dataCorruptedError(forKey: .aspectRatio, in: fields,
                        debugDescription: "Unsupported grid aspect ratio")
                    }
                }
            }

            var valid: Bool {
                (1...16).contains(columns) && ["zero", "sm", "md", "lg"].contains(inset)
                    && ["contain", "fill"].contains(fit) && (0.25...4).contains(aspectRatio)
            }
        }
        package let grid: Grid?
        package let sections: [Section]
        package let placeholder: String?
        package let searchText: String?
        package let filtering: Bool
        package let observesQuery: Bool
        package let throttle: Bool?
        package let selectedID: String?
        package let requestedSelection: String?
        package let dropdown: Dropdown?
        package let empty: Empty?
        package let detail: Document?
        package let showsDetail: Bool
        package let hasMore: Bool
        package let pageSize: Int?
        package var rows: [Row] { sections.flatMap(\.rows) }

        var valid: Bool {
            let ids = rows.map(\.id)
            return grid?.valid != false && (grid == nil || !showsDetail) && sections.count <= 64 && ids.count <= 180 && Set(ids).count == ids.count
                && sections.allSatisfy(\.valid) && (selectedID.map(ids.contains) ?? true)
                && bounded(requestedSelection, 96) && bounded(placeholder, 256) && bounded(searchText, 256)
                && (pageSize.map { (1...30).contains($0) } ?? true)
                && dropdown?.valid != false && empty?.valid != false && detail?.valid != false
                && (detail == nil || (selectedID != nil && showsDetail))
        }
    }

    private static func bounded(_ value: String?, _ max: Int, required: Bool = false) -> Bool {
        guard let value else { return !required }
        return (!required || !value.isEmpty) && value.utf8.count <= max
    }
}

extension MacOSReviewedViewSession {
    /// Native artwork does not use URLSession, WebKit, or the app's file system.
    package actor ArtworkAccess {
        private let ticket: StoreGuestRunTicket
        private let network: MacOSReviewedHTTP?
        private var used = Set<String>()
        private var inFlight = 0
        private var waiting: [CheckedContinuation<Void, Never>] = []

        private nonisolated let applicationPaths: Set<String>

        package nonisolated func applicationIconPath(_ source: String) -> String? {
            guard source.hasPrefix("app-icon:"), ticket.allowsEffect("desktop.applications.read") else { return nil }
            let path = String(source.dropFirst("app-icon:".count))
            return applicationPaths.contains(path) ? path : nil
        }

        init(ticket: StoreGuestRunTicket, network: MacOSReviewedHTTP?, applicationPaths: Set<String> = []) {
            self.applicationPaths = applicationPaths
            self.ticket = ticket
            self.network = network
        }

        package nonisolated var isCurrent: Bool { ticket.allowsEffect(MacOSReviewedViewSession.capability) }

        package func image(_ source: String) async -> Data? {
            guard !Task.isCancelled, isCurrent, !source.isEmpty, source.utf8.count <= 2048 else { return nil }
            if source.hasPrefix("https://") || source.hasPrefix("http://") {
                guard let network, ticket.allowsEffect(MacOSReviewedHTTP.capability),
                      used.count < 24, used.insert(source).inserted else { return nil }
                if inFlight < 4 { inFlight += 1 }
                else { await withCheckedContinuation { waiting.append($0) } }
                defer {
                    if waiting.isEmpty { inFlight -= 1 }
                    else { waiting.removeFirst().resume() }
                }
                guard !Task.isCancelled, ticket.allowsEffect(MacOSReviewedHTTP.capability) else { return nil }
                guard let result = try? await network.fetch(.init(url: source, method: "GET", headers: ["accept": "image/*"])),
                      (200..<300).contains(result.status),
                      result.headers["content-type"]?.lowercased().hasPrefix("image/") == true,
                      !Task.isCancelled, ticket.allowsEffect(MacOSReviewedHTTP.capability) else { return nil }
                return result.body
            }
            guard ticket.allowsEffect(MacOSReviewedRaycastAssets.capability) else { return nil }
            let key: String
            if source.hasPrefix("file:///assets/") { key = String(source.dropFirst(7)) }
            else if source.hasPrefix("/assets/") { key = source }
            else if !source.hasPrefix("/") { key = "/assets/" + source }
            else { return nil }
            return ticket.launchContext.packagedAssets?[key]
        }

        /// Only called for a native, visible link activation. No guest file,
        /// custom scheme, or automatic operating-system navigation.
        package nonisolated func link(_ target: String) -> URL? {
            guard isCurrent else { return nil }
            return Self.webLink(target)
        }

        package nonisolated static func webLink(_ target: String) -> URL? {
            guard target.utf8.count <= 2048, !target.contains("\\"),
                  !target.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
                  let parts = URLComponents(string: target), let scheme = parts.scheme?.lowercased(),
                  ["https", "http"].contains(scheme), let host = parts.host, !host.isEmpty,
                  parts.user == nil, parts.password == nil else { return nil }
            return parts.url
        }
    }
}

extension MacOSReviewedViewSession.ListSnapshot {
    package func matchingSections(_ query: String) -> [Section] {
        let nonempty = sections.filter { !$0.rows.isEmpty }
        guard filtering else { return nonempty }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
        let tokens = query.folding(options: options, locale: nil).split(whereSeparator: \.isWhitespace)
        guard !tokens.isEmpty else { return nonempty }
        return nonempty.compactMap { section in
            let rows = section.rows.filter { row in
                let searchable = ([grid == nil ? row.title : row.gridTitle, row.subtitle].compactMap { $0 } + (row.keywords ?? []))
                    .map { $0.folding(options: options, locale: nil) }
                return tokens.allSatisfy { token in
                    searchable.contains { text in
                        if text.contains(token) { return true }
                        var needle = token.makeIterator()
                        guard var expected = needle.next() else { return true }
                        for character in text where character == expected {
                            guard let next = needle.next() else { return true }
                            expected = next
                        }
                        return false
                    }
                }
            }
            return rows.isEmpty ? nil : .init(title: section.title, subtitle: section.subtitle, rows: rows, grid: section.grid)
        }
    }
}
