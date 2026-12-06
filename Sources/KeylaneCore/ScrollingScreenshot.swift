import CoreGraphics
import Foundation

/// Original implementation: bounded vertical overlap matching for screen frames.
/// Capture only the scrolling body, excluding fixed toolbars and sidebars.
public struct ScrollingScreenshot {
    public enum Update: Equatable { case first, appended(Int), unchanged, unmatched, limit }
    public private(set) var height = 0
    public private(set) var count = 0
    private var previous: CGImage?
    private var strips: [CGImage] = []
    private let pixelLimit: Int
    public init(pixelLimit: Int = 40_000_000) { self.pixelLimit = pixelLimit }

    public mutating func append(_ image: CGImage) -> Update {
        guard image.width > 0, image.height >= 40, image.height <= 30_000, image.width <= pixelLimit / image.height else { return .limit }
        guard let previous else {
            self.previous = image; strips = [image]; height = image.height; count = 1
            return .first
        }
        guard previous.width == image.width, previous.height == image.height,
              let a = Self.gray(previous), let b = Self.gray(image) else { return .unmatched }
        let w = a.width, h = a.height
        func error(_ shift: Int) -> Double {
            var sum = 0, n = 0
            for y in stride(from: max(4, h / 10), to: min(h - shift - 4, h * 9 / 10), by: max(3, h / 120)) {
                for x in stride(from: w / 10, to: w * 9 / 10, by: 3) {
                    sum += abs(Int(a.data[(y + shift) * w + x]) - Int(b.data[y * w + x])); n += 1
                }
            }
            return n > 0 ? Double(sum) / Double(n) : 255
        }
        if error(0) < 0.6 { return .unchanged }
        let candidates = (1...max(1, h * 2 / 3)).map { ($0, error($0)) }.sorted { $0.1 < $1.1 }
        guard let best = candidates.first, best.1 < 4,
              let rival = candidates.first(where: { abs($0.0 - best.0) > 3 }), rival.1 > best.1 + 1.5 else { return .unmatched }
        // Refine in original pixels so Retina rounding does not lose rows at seams.
        let estimated = Int((Double(best.0) * Double(image.height) / Double(h)).rounded())
        let radius = max(2, Int(ceil(Double(image.height) / Double(h))) * 2)
        guard let fullA = Self.gray(previous, width: min(96, image.width), height: image.height),
              let fullB = Self.gray(image, width: min(96, image.width), height: image.height) else { return .unmatched }
        var winner = estimated, minimum = Double.infinity
        for shift in max(1, estimated - radius)...min(image.height * 3 / 4, estimated + radius) {
            var sum = 0, samples = 0
            for y in stride(from: image.height / 10, to: min(image.height - shift, image.height * 9 / 10), by: 3) {
                for x in stride(from: 8, to: fullA.width - 8, by: 3) {
                    sum += abs(Int(fullA.data[(y + shift) * fullA.width + x]) - Int(fullB.data[y * fullB.width + x])); samples += 1
                }
            }
            let score = samples > 0 ? Double(sum) / Double(samples) : 255
            if score < minimum { minimum = score; winner = shift }
        }
        guard minimum < 4 else { return .unmatched }
        guard count < 100, height + winner <= 30_000, height + winner <= pixelLimit / image.width else { return .limit }
        guard let strip = image.cropping(to: CGRect(x: 0, y: image.height - winner, width: image.width, height: winner)) else { return .unmatched }
        // A cropped CGImage may retain its full source provider. Materialize only
        // the new rows so the pixel budget also bounds retained frame memory.
        guard let buffer = CGContext(data: nil, width: strip.width, height: strip.height, bitsPerComponent: 8,
                                     bytesPerRow: strip.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return .limit }
        buffer.draw(strip, in: CGRect(x: 0, y: 0, width: strip.width, height: strip.height))
        guard let ownedStrip = buffer.makeImage() else { return .limit }
        strips.append(ownedStrip); height += winner; count += 1; self.previous = image
        return .appended(winner)
    }

    public func image() -> CGImage? {
        guard let first = strips.first,
              let context = CGContext(data: nil, width: first.width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: first.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        var y = height
        for strip in strips {
            y -= strip.height
            context.draw(strip, in: CGRect(x: 0, y: y, width: strip.width, height: strip.height))
        }
        return context.makeImage()
    }

    private static func gray(_ image: CGImage, width: Int = 96, height: Int? = nil) -> (data: [UInt8], width: Int, height: Int)? {
        let w = min(width, image.width), h = height ?? image.height
        var pixels = [UInt8](repeating: 0, count: w * h)
        let ok = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let c = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            c.interpolationQuality = .low
            c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h)); return true
        }
        return ok ? (pixels, w, h) : nil
    }
}
