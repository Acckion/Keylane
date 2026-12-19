import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Thumbnail-sized raster frames, never the undecoded extension image in the view.
struct ExtensionArtworkRaster: Sendable {
    struct Frame: Sendable {
        let image: CGImage
        let duration: Duration
    }

    let frames: [Frame]
    /// Nil means repeat until the view disappears; a GIF without a loop block plays once.
    let playCount: Int?
    let byteCost: Int
    var poster: CGImage { frames[0].image }

    static func decode(_ data: Data) -> Self? {
        guard data.count <= 512 * 1024,
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let type = CGImageSourceGetType(source) as String?,
              [UTType.png.identifier, UTType.jpeg.identifier, UTType.gif.identifier, UTType.ico.identifier].contains(type),
              let dimensions = dimensions(of: source, at: 0) else { return nil }

        let count = CGImageSourceGetCount(source)
        let pixelWork = dimensions.width * dimensions.height
        let animates = type == UTType.gif.identifier && (2...32).contains(count)
            && pixelWork <= (8 * 1024 * 1024) / count
        let posterSide = 256
        guard let poster = thumbnail(source, at: 0, side: posterSide) else { return nil }
        let single = Self(frames: [.init(image: poster, duration: .zero)], playCount: 1,
                          byteCost: poster.bytesPerRow * poster.height)
        guard animates else { return single }

        let budget = 1024 * 1024
        let frameSide = min(posterSide, Int(sqrt(Double(budget / count / 4))))
        var frames: [Frame] = []
        var cost = 0
        for index in 0..<count {
            guard let dimensions = self.dimensions(of: source, at: index),
                  dimensions.width * dimensions.height <= (8 * 1024 * 1024) / count,
                  let image = thumbnail(source, at: index, side: frameSide) else { return single }
            cost += image.bytesPerRow * image.height
            guard cost <= budget else { return single }
            let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
            let gif = properties?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
            let duration = gif?[kCGImagePropertyGIFUnclampedDelayTime] as? Double
                ?? gif?[kCGImagePropertyGIFDelayTime] as? Double ?? 0.1
            let bounded = duration.isFinite && duration > 0 ? min(10, max(0.05, duration)) : 0.1
            frames.append(.init(image: image, duration: .seconds(bounded)))
        }

        let sourceProperties = CGImageSourceCopyProperties(source, nil) as? [CFString: Any]
        let gif = sourceProperties?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        let repeats = gif?[kCGImagePropertyGIFLoopCount] as? Int
        let playCount = repeats == 0 ? nil : min(max(repeats ?? 0, 0), 65_535) + 1
        return Self(frames: frames, playCount: playCount, byteCost: cost)
    }

    private static func dimensions(of source: CGImageSource, at index: Int) -> (width: Int, height: Int)? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              (1...4096).contains(width), (1...4096).contains(height) else { return nil }
        return (width, height)
    }

    private static func thumbnail(_ source: CGImageSource, at index: Int, side: Int) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, index, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: side,
            kCGImageSourceShouldCacheImmediately: true
        ] as CFDictionary)
    }
}
