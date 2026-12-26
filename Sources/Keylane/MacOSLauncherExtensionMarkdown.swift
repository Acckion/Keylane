import AppKit
import KeylaneCore
import SwiftUI

struct ExtensionPageMarkdown: View {
    let markdown: String
    let access: MacOSReviewedViewSession.ArtworkAccess?
    let cache: ExtensionPageImageCache
    let link: (URL) -> Bool

    private struct Block: Identifiable {
        let id: Int
        var text: String
        var source: String? = nil
    }

    private var blocks: [Block] {
        var result: [Block] = []
        var images = 0
        for line in markdown.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if images < 12, trimmed.hasPrefix("!["), trimmed.hasSuffix(")"),
               let open = trimmed.range(of: "](") {
                let alt = String(trimmed[trimmed.index(trimmed.startIndex, offsetBy: 2)..<open.lowerBound])
                let uri = trimmed[open.upperBound..<trimmed.index(before: trimmed.endIndex)]
                if !uri.isEmpty, uri.utf8.count <= 2048 {
                    result.append(.init(id: result.count, text: alt, source: String(uri)))
                    images += 1
                    continue
                }
            }
            if let last = result.indices.last, result[last].source == nil { result[last].text += "\n" + line }
            else { result.append(.init(id: result.count, text: line)) }
        }
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(blocks) { block in
                if let source = block.source { DocumentImage(source: source, alt: block.text, access: access, cache: cache) }
                else if !block.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    ReleaseNotesBody(notes: block.text, textScale: 1, openLink: link).font(.system(size: 14))
                }
            }
        }
    }

    private struct DocumentImage: View {
        let source: String
        let alt: String
        let access: MacOSReviewedViewSession.ArtworkAccess?
        let cache: ExtensionPageImageCache
        @State private var decoded: (String, NSImage)?

        var body: some View {
            Group {
                if let (key, image) = decoded, key == source {
                    Image(nsImage: image).resizable().scaledToFit().frame(maxWidth: 256, maxHeight: 256)
                        .accessibilityLabel(alt)
                } else if !alt.isEmpty { Label(alt, systemImage: "photo").foregroundStyle(.secondary) }
            }.task(id: source) {
                guard let access, let image = await cache.image(source, access: access), !Task.isCancelled else { return }
                decoded = (source, image)
            }
        }
    }
}
