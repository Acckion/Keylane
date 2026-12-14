import AppKit
import KeylaneCore
import SwiftUI

@MainActor
final class ExtensionPageImageCache {
    private final class Entry {
        let artwork: ExtensionArtworkRaster
        init(_ artwork: ExtensionArtworkRaster) { self.artwork = artwork }
    }

    private let images = NSCache<NSString, Entry>()
    private var pending: [String: Task<ExtensionArtworkRaster?, Never>] = [:]
    private var unavailable = Set<String>()
    private var generation = 0
    private var owner: ObjectIdentifier?

    init() { images.totalCostLimit = 4 * 1024 * 1024 }

    func reset() {
        generation += 1
        owner = nil
        pending.values.forEach { $0.cancel() }
        pending.removeAll()
        unavailable.removeAll()
        images.removeAllObjects()
    }

    func image(_ source: String, access: MacOSReviewedViewSession.ArtworkAccess) async -> NSImage? {
        guard let raster = await artwork(source, access: access) else { return nil }
        return posterImage(raster)
    }

    func contains(_ source: String) -> Bool { images.object(forKey: source as NSString) != nil }

    // A menu can display a previously authorized poster without starting another read.
    func cached(_ source: String) -> NSImage? {
        guard let entry = images.object(forKey: source as NSString) else { return nil }
        return posterImage(entry.artwork)
    }

    private func posterImage(_ raster: ExtensionArtworkRaster) -> NSImage {
        let thumbnail = raster.poster
        return NSImage(cgImage: thumbnail, size: NSSize(width: thumbnail.width, height: thumbnail.height))
    }

    func artwork(_ source: String, access: MacOSReviewedViewSession.ArtworkAccess) async -> ExtensionArtworkRaster? {
        guard access.isCurrent, !source.isEmpty, source.utf8.count <= 2048 else { return nil }
        let identity = ObjectIdentifier(access)
        if owner != identity { reset(); owner = identity }
        let generation = generation
        guard !unavailable.contains(source) else { return nil }
        if let entry = images.object(forKey: source as NSString) { return entry.artwork }
        if let task = pending[source] {
            let raster = await task.value
            return self.generation == generation && access.isCurrent ? raster : nil
        }
        guard pending.count < 32 else { return nil }
        let task = Task {
            // Inline artwork is already in the authorized view snapshot. Never
            // reinterpret rejected data URIs as packaged assets or remote URLs.
            guard !Task.isCancelled, access.isCurrent else { return nil as ExtensionArtworkRaster? }
            if source.hasPrefix("app-icon:") {
                guard let path = access.applicationIconPath(source),
                      let poster = NSWorkspace.shared.icon(forFile: path).cgImage(forProposedRect: nil, context: nil, hints: nil),
                      access.isCurrent else { return nil }
                return ExtensionArtworkRaster(frames: [.init(image: poster, duration: .zero)], playCount: 1,
                                              byteCost: poster.bytesPerRow * poster.height)
            }
            if source.prefix(5).lowercased() == "data:" {
                guard let image = ExtensionInlineSVG.image(source),
                      let poster = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
                      (1...256).contains(poster.width), (1...256).contains(poster.height),
                      !Task.isCancelled, access.isCurrent else { return nil }
                return ExtensionArtworkRaster(frames: [.init(image: poster, duration: .zero)], playCount: 1,
                                              byteCost: poster.bytesPerRow * poster.height)
            }
            guard let bytes = await access.image(source), !Task.isCancelled else { return nil }
            let raster = await Task.detached(priority: .utility) { ExtensionArtworkRaster.decode(bytes) }.value
            guard !Task.isCancelled, access.isCurrent else { return nil }
            return raster
        }
        pending[source] = task
        let raster = await task.value
        guard self.generation == generation else { return nil }
        pending[source] = nil
        guard access.isCurrent else { return nil }
        if let raster {
            images.setObject(Entry(raster), forKey: source as NSString, cost: raster.byteCost)
        } else if unavailable.count < 180 {
            unavailable.insert(source)
        }
        return raster
    }
}

struct ExtensionPageIcon: View {
    typealias Artwork = MacOSReviewedViewSession.Artwork
    let artwork: Artwork?
    let access: MacOSReviewedViewSession.ArtworkAccess?
    let cache: ExtensionPageImageCache
    var fallback = "photo"
    var size: CGFloat = 20
    var fill = false
    var animates = false
    private struct LoadKey: Hashable {
        let source: String
        let access: ObjectIdentifier
    }
    @State private var decoded: (LoadKey, ExtensionArtworkRaster)?
    @Environment(\.colorScheme) private var scheme
    private var source: String? { scheme == .dark ? artwork?.darkSource ?? artwork?.source : artwork?.source }
    private var loadKey: LoadKey? {
        guard let source, let access else { return nil }
        return LoadKey(source: source, access: ObjectIdentifier(access))
    }
    private var tint: Color? {
        Self.color(scheme == .dark ? artwork?.darkTintColor ?? artwork?.tintColor : artwork?.tintColor ?? artwork?.darkTintColor)
    }

    var body: some View {
        Group {
            if let (key, image) = decoded, key == loadKey, let access, access.isCurrent {
                ExtensionArtworkPlayback(raster: image, access: access, fills: fill, animates: animates, tint: tint)
                    .id(key)
            } else if !size.isFinite {
                Image(systemName: Self.symbol(source) ?? Self.symbol(artwork?.fallback) ?? fallback)
                    .resizable().scaledToFit().padding(12)
                    .foregroundStyle(tint ?? .secondary)
            } else {
                Image(systemName: Self.symbol(source) ?? Self.symbol(artwork?.fallback) ?? fallback)
                    .font(.system(size: size * 0.73))
                    .foregroundStyle(tint ?? .secondary)
            }
        }
        .frame(width: size.isFinite ? size : nil, height: size.isFinite ? size : nil)
        .frame(maxWidth: size.isFinite ? nil : .infinity, maxHeight: size.isFinite ? nil : .infinity)
        .clipped()
        .clipShape(RoundedRectangle(cornerRadius: artwork?.mask == "circle" ? (size.isFinite ? size / 2 : 128) : artwork?.mask == "roundedRectangle" ? 4 : 0))
        .accessibilityHidden(true)
        .task(id: loadKey) {
            guard let key = loadKey, Self.symbol(key.source) == nil, let access else { return }
            if let image = await cache.artwork(key.source, access: access), !Task.isCancelled {
                decoded = (key, image)
            }
        }
    }

    static func symbol(_ value: String?) -> String? {
        guard let value, !value.isEmpty, value.utf8.count < 64,
              value.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 46 }),
              !value.contains("..") else { return nil }
        let mapped: [String: String] = [
            "link-16": "link", "magnifying-glass-16": "magnifyingglass", "copy-clipboard-16": "doc.on.clipboard",
            "checkmark-16": "checkmark", "document-16": "doc.text", "folder-16": "folder",
            "image-16": "photo", "gear-16": "gearshape", "terminal-16": "terminal", "info-16": "info.circle",
            "circle-filled-16": "circle.fill"
        ]
        let name = mapped[value] ?? (value.hasSuffix("-16") ? String(value.dropLast(3)).replacingOccurrences(of: "-", with: ".") : value)
        return NSImage(systemSymbolName: name, accessibilityDescription: nil) == nil ? nil : name
    }

    static func color(_ value: String?) -> Color? {
        guard let value else { return nil }
        let named: [String: Color] = ["red": .red, "orange": .orange, "yellow": .yellow, "green": .green,
            "blue": .blue, "purple": .purple, "magenta": .pink, "primary": .primary, "secondary": .secondary]
        let normalized = value.lowercased()
        let alias = normalized == "raycast-primary-text" ? "primary"
            : normalized == "raycast-secondary-text" ? "secondary"
            : normalized.hasPrefix("raycast-") ? String(normalized.dropFirst(8)) : normalized
        if let color = named[alias] { return color }
        guard let color = CalculatorColor(value)?.color else { return nil }
        return Color(.sRGB, red: color.red, green: color.green, blue: color.blue, opacity: color.alpha)
    }
}

private struct ExtensionArtworkPlayback: View {
    let raster: ExtensionArtworkRaster
    let access: MacOSReviewedViewSession.ArtworkAccess
    let fills: Bool
    let animates: Bool
    let tint: Color?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var frame = 0
    @State private var retired = false

    private var playing: Bool { animates && !reduceMotion && raster.frames.count > 1 }

    var body: some View {
        Group {
            if !retired {
                Image(decorative: raster.frames[playing ? frame : 0].image, scale: 1)
                    .renderingMode(tint == nil ? .original : .template)
                    .resizable().aspectRatio(contentMode: fills ? .fill : .fit)
                    .foregroundStyle(tint ?? .secondary)
            } else { Color.clear }
        }
        .task(id: playing) {
            frame = 0
            guard playing else { return }
            var completed = 0
            while !Task.isCancelled {
                do { try await Task.sleep(for: raster.frames[frame].duration) }
                catch { return }
                guard !Task.isCancelled else { return }
                guard access.isCurrent else { retired = true; return }
                if frame == raster.frames.count - 1 {
                    if let limit = raster.playCount {
                        completed += 1
                        if completed >= limit { return }
                    }
                    frame = 0
                } else { frame += 1 }
            }
        }
    }
}

/// Grid content reuses the same lease-bound image loader as all other artwork.
struct ExtensionGridItemMedia: View {
    let row: MacOSReviewedViewSession.ListSnapshot.Row
    let access: MacOSReviewedViewSession.ArtworkAccess?
    let cache: ExtensionPageImageCache
    let fills: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let color = scheme == .dark ? row.darkColor ?? row.color : row.color ?? row.darkColor
        if let swatch = ExtensionPageIcon.color(color) {
            Rectangle().fill(swatch)
        } else if let glyph = row.glyph {
            if let symbol = ExtensionPageIcon.symbol(glyph) {
                Image(systemName: symbol).resizable().scaledToFit().padding(12).foregroundStyle(.secondary)
            } else {
                Text(glyph).font(.system(size: 36)).lineLimit(1).minimumScaleFactor(0.3)
            }
        } else {
            ExtensionPageIcon(artwork: row.icon, access: access, cache: cache, size: .infinity, fill: fills, animates: true)
        }
    }
}

/// The reviewed metadata value is data only. The host formats dates and colors
/// using its current environment, without querying the extension or its files.
struct ExtensionMetadataLabelValue: View {
    let row: MacOSReviewedViewSession.Metadata
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if let date = row.labelDate {
            Text(date, format: Date.FormatStyle(date: .abbreviated, time: .shortened))
                .textSelection(.enabled)
        } else if let text = row.text {
            let tint = colorScheme == .dark ? row.darkColor ?? row.color : row.color ?? row.darkColor
            Text(verbatim: text)
                .foregroundStyle(ExtensionPageIcon.color(tint) ?? Color.primary)
                .textSelection(.enabled)
        }
    }
}

/// Shared by standalone and list-item details. The page still owns activation
/// checks and the operating-system effect.
struct ExtensionMetadataLinkValue: View {
    let row: MacOSReviewedViewSession.Metadata
    let open: (String) -> Void

    @ViewBuilder var body: some View {
        if let target = row.target, MacOSReviewedViewSession.ArtworkAccess.webLink(target) != nil {
            Button(row.text ?? target) { open(target) }
                .buttonStyle(.link)
                .help(target)
        } else if let text = row.text ?? row.target {
            Text(verbatim: text).foregroundStyle(.secondary)
        }
    }
}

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
