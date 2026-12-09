import SwiftUI

struct LauncherMarkdownBody: View {
    enum LinkPolicy {
        case disabled
        case web
        case host((URL) -> Bool)

        enum Decision: Equatable { case discard, system, handled }

        func decision(for url: URL) -> Decision {
            guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
                  let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil else { return .discard }
            switch self {
            case .disabled: return .discard
            case .web: return .system
            case .host(let open): return open(url) ? .handled : .discard
            }
        }
    }

    let text: String?
    var emptyText: String? = nil
    var textScale: Double? = nil
    var links: LinkPolicy = .web

    var body: some View {
        let content = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let lines = content.isEmpty ? (emptyText.map { [$0] } ?? []) : content.components(separatedBy: .newlines)
        VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                if line.isEmpty {
                    Spacer().frame(height: 4)
                } else if line.hasPrefix("#"), let space = line.firstIndex(of: " "),
                          line[..<space].allSatisfy({ $0 == "#" }) {
                    formatted(String(line[line.index(after: space)...])).font(textScale.map { .system(size: 16 * $0, weight: .semibold) } ?? .headline)
                        .accessibilityAddTraits(.isHeader)
                } else if line.hasPrefix("- ") || line.hasPrefix("* ") {
                    HStack(alignment: .firstTextBaseline, spacing: 9) {
                        Text("•").foregroundStyle(.secondary)
                        formatted(String(line.dropFirst(2)))
                    }
                } else {
                    formatted(line)
                }
            }
        }
        .textSelection(.enabled)
        .environment(\.openURL, OpenURLAction { url in
            switch links.decision(for: url) {
            case .discard: return .discarded
            case .system: return .systemAction
            case .handled: return .handled
            }
        })
    }

    private func formatted(_ line: String) -> Text {
        Text((try? AttributedString(markdown: line, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
             ?? AttributedString(line))
    }
}

struct ReleaseNotesBody: View {
    let notes: String?
    var body: some View {
        LauncherMarkdownBody(text: notes, emptyText: "此版本未附更新说明。")
    }
}
