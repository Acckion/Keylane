// swiftc -parse-as-library Sources/Keylane/ExtensionInlineSVG.swift Tests/Integration/extension-inline-svg-main.swift -o /tmp/keylane-svg-test && /tmp/keylane-svg-test
import AppKit

@main enum SVGTest {
    @MainActor static func main() {
        let prefix = "data:image/svg+xml,"
        let root = "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 20 20'>"
        let rect = "<rect width='20' height='20' fill='#ff0000'/>"
        let circle = "<circle cx='10' cy='10' r='5' fill='#0000ff'/>"
        let red = root + rect + "</svg>"
        let blue = root + circle + "</svg>"
        func bitmap(_ uri: String) -> NSBitmapImageRep {
            let image = ExtensionInlineSVG.image(uri)!
            return NSBitmapImageRep(cgImage: image.cgImage(forProposedRect: nil, context: nil, hints: nil)!)
        }
        let first = bitmap(prefix + red.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!)
        precondition(first.pixelsWide == 256 && first.colorAt(x: 120, y: 120)!.redComponent > 0.98)
        let second = bitmap("data:image/svg+xml;base64," + Data(blue.utf8).base64EncodedString())
        precondition(second.colorAt(x: 128, y: 128)!.blueComponent > 0.98 && second.colorAt(x: 0, y: 0)!.alphaComponent == 0)
        let triangle = bitmap(prefix + root + "<path d='M0 0L20 0L0 20Z' fill='#0f0'/></svg>")
        precondition(triangle.colorAt(x: 20, y: 20)!.greenComponent > 0.95 && triangle.colorAt(x: 235, y: 235)!.alphaComponent == 0)
        let badBodies = ["<script/>", "<use href='file:///fake'/>", "<animate/>", "<image href='https://example.invalid'/>",
            "<svg/>", "<g/>", "<style/>", "<rect width='1' height='1' fill='url(#x)'/>", "<circle r='1' onclick='x'/>",
            "<rect x='NaN'/>", "<circle r='1' unknown='0'/>", "<circle r='50000'/>", "<circle r='1'><circle r='1'/></circle>",
            "<path d='M0 0L1 1" + String(repeating: " ", count: 513) + "'/>", String(repeating: "<circle r='1'/>", count: 64)]
        let invalid = badBodies.map { prefix + root + rect + $0 + "</svg>" } + [
            prefix + "<!DOCTYPE svg>" + red, prefix + "<?xml-stylesheet href='file:///fake'?>" + red,
            prefix + red.replacingOccurrences(of: "20 20", with: "0 0"), prefix + red.replacingOccurrences(of: "viewBox", with: "style"),
            prefix + red + red, prefix + red + "%00", prefix + red + "%GG", prefix + red + String(repeating: " ", count: 1801),
            prefix + red + String(repeating: " ", count: 2449), "data:image/png," + red, "data:image/svg+xml;base64,!!!",
            prefix + root + "</svg>", prefix + red.replacingOccurrences(of: "0 0 20 20", with: "0 0 20 999999")]
        for (index, uri) in invalid.enumerated() {
            precondition(ExtensionInlineSVG.image(uri) == nil, "accepted invalid case \(index)")
        }
        print("PASS: 3 pixel probes, \(invalid.count) rejected inputs")
    }
}
