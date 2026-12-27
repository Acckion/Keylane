import AppKit
import ImageIO
import KeylaneCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class ExtensionPageImageCache {
    private let images = NSCache<NSString, NSImage>()
    private var pending: [String: Task<NSImage?, Never>] = [:]
    private var unavailable = Set<String>()
    private var generation = 0

    init() { images.totalCostLimit = 4 * 1024 * 1024 }

    func reset() {
        generation += 1
        pending.values.forEach { $0.cancel() }
        pending.removeAll()
        unavailable.removeAll()
        images.removeAllObjects()
    }

    func image(_ source: String, access: MacOSReviewedViewSession.ArtworkAccess) async -> NSImage? {
        guard access.isCurrent, !unavailable.contains(source) else { return nil }
        if let image = images.object(forKey: source as NSString) { return image }
        if let task = pending[source] { return await task.value }
        guard pending.count < 32 else { return nil }
        let generation = generation
        let task = Task {
            guard let bytes = await access.image(source), !Task.isCancelled else { return nil as NSImage? }
            let thumbnail = await Task.detached(priority: .utility) { Self.thumbnail(bytes) }.value
            guard let thumbnail, !Task.isCancelled, access.isCurrent else { return nil }
            return NSImage(cgImage: thumbnail, size: NSSize(width: thumbnail.width, height: thumbnail.height))
        }
        pending[source] = task
        let image = await task.value
        guard self.generation == generation, access.isCurrent else { return nil }
        pending[source] = nil
        if let image {
            images.setObject(image, forKey: source as NSString, cost: Int(image.size.width * image.size.height) * 4)
        } else if unavailable.count < 180 {
            unavailable.insert(source)
        }
        return image
    }

    private nonisolated static func thumbnail(_ data: Data) -> CGImage? {
        guard data.count <= 512 * 1024, let source = CGImageSourceCreateWithData(data as CFData,
                  [kCGImageSourceShouldCache: false] as CFDictionary),
              let type = CGImageSourceGetType(source) as String?,
              [UTType.png.identifier, UTType.jpeg.identifier, UTType.gif.identifier, UTType.ico.identifier].contains(type),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              (1...4096).contains(width), (1...4096).contains(height) else { return nil }
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                       kCGImageSourceCreateThumbnailWithTransform: true,
                       kCGImageSourceThumbnailMaxPixelSize: 256,
                       kCGImageSourceShouldCacheImmediately: true] as [CFString: Any]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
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
    @State private var decoded: (String, NSImage)?
    @Environment(\.colorScheme) private var scheme
    private var source: String? { scheme == .dark ? artwork?.darkSource ?? artwork?.source : artwork?.source }
    private var tint: Color? {
        let light = Self.color(artwork?.tintColor)
        let dark = Self.color(artwork?.darkTintColor)
        return scheme == .dark ? dark ?? light : light ?? dark
    }

    var body: some View {
        Group {
            if let source, let (key, image) = decoded, key == source {
                Image(nsImage: image).renderingMode(tint == nil ? .original : .template)
                    .resizable().aspectRatio(contentMode: fill ? .fill : .fit)
                    .foregroundStyle(tint ?? .secondary)
            } else {
                Image(systemName: Self.symbol(source) ?? Self.symbol(artwork?.fallback) ?? fallback)
                    .font(.system(size: (size.isFinite ? size : 42) * 0.73))
                    .foregroundStyle(tint ?? .secondary)
            }
        }
        .frame(width: size.isFinite ? size : nil, height: size.isFinite ? size : nil)
        .frame(maxWidth: size.isFinite ? nil : .infinity, maxHeight: size.isFinite ? nil : .infinity)
        .clipped()
        .clipShape(RoundedRectangle(cornerRadius: artwork?.mask == "circle" ? (size.isFinite ? size / 2 : 128) : artwork?.mask == "roundedRectangle" ? 4 : 0))
        .accessibilityHidden(true)
        .task(id: source) {
            guard let source, Self.symbol(source) == nil, let access else { return }
            if let image = await cache.image(source, access: access), !Task.isCancelled {
                decoded = (source, image)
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
        if let color = named[value.lowercased()] { return color }
        guard let color = ClipboardColor(value) else { return nil }
        return Color(.sRGB, red: color.red, green: color.green, blue: color.blue, opacity: color.alpha)
    }
}
