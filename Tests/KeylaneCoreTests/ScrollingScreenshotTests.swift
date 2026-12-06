import XCTest
import CoreGraphics
@testable import KeylaneCore

final class ScrollingScreenshotTests: XCTestCase {
    private func fixture(width: Int = 160, height: Int = 1600) -> CGImage {
        var data = [UInt8](repeating: 255, count: width * height * 4)
        var state: UInt64 = 123456
        for y in 0..<height { for x in 0..<width {
            state = state &* 6364136223846793005 &+ 1
            let value = UInt8(truncatingIfNeeded: state >> 32)
            let offset = (y * width + x) * 4
            data[offset] = value; data[offset + 1] = value; data[offset + 2] = value
        } }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: CGDataProvider(data: Data(data) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }
    private func pixels(_ image: CGImage) -> [UInt8] {
        var data = [UInt8](repeating: 0, count: image.width * image.height * 4)
        data.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                                    bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return data
    }
    func testAutomaticOverlapAcrossThreeFramesKeepsEveryRowInOrder() throws {
        let full = fixture()
        var stitcher = ScrollingScreenshot()
        let first = full.cropping(to: CGRect(x: 0, y: 0, width: 160, height: 800))!
        XCTAssertEqual(stitcher.append(first), .first)
        XCTAssertEqual(stitcher.append(first), .unchanged)
        XCTAssertEqual(stitcher.append(full.cropping(to: CGRect(x: 0, y: 137, width: 160, height: 800))!), .appended(137))
        XCTAssertEqual(stitcher.append(full.cropping(to: CGRect(x: 0, y: 360, width: 160, height: 800))!), .appended(223))
        let output = try XCTUnwrap(stitcher.image())
        XCTAssertEqual(output.height, 1160)
        XCTAssertEqual(pixels(output), pixels(full.cropping(to: CGRect(x: 0, y: 0, width: 160, height: 1160))!))
    }
    func testNonOverlappingAndResizedFramesNeverCorruptExistingCapture() {
        let full = fixture()
        var stitcher = ScrollingScreenshot()
        _ = stitcher.append(full.cropping(to: CGRect(x: 0, y: 0, width: 160, height: 400))!)
        XCTAssertEqual(stitcher.append(full.cropping(to: CGRect(x: 0, y: 900, width: 160, height: 400))!), .unmatched)
        XCTAssertEqual(stitcher.append(full.cropping(to: CGRect(x: 0, y: 100, width: 150, height: 400))!), .unmatched)
        XCTAssertEqual(stitcher.height, 400)
    }
    func testPixelBudgetRejectsAppendWithoutChangingOutput() {
        let full = fixture()
        var stitcher = ScrollingScreenshot(pixelLimit: 160 * 450)
        _ = stitcher.append(full.cropping(to: CGRect(x: 0, y: 0, width: 160, height: 400))!)
        XCTAssertEqual(stitcher.append(full.cropping(to: CGRect(x: 0, y: 100, width: 160, height: 400))!), .limit)
        XCTAssertEqual(stitcher.height, 400)
    }
    func testRepetitiveContentCannotChooseAnArbitraryOverlap() {
        let tile = fixture(height: 20)
        var data = Data()
        for _ in 0..<80 { data.append(tile.dataProvider!.data! as Data) }
        let full = CGImage(width: 160, height: 1600, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 640,
                           space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                           provider: CGDataProvider(data: data as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        var stitcher = ScrollingScreenshot()
        _ = stitcher.append(full.cropping(to: CGRect(x: 0, y: 0, width: 160, height: 400))!)
        XCTAssertEqual(stitcher.append(full.cropping(to: CGRect(x: 0, y: 7, width: 160, height: 400))!), .unmatched)
        XCTAssertEqual(stitcher.height, 400)
    }

}
