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
            guard let image = ExtensionInlineSVG.image(uri) else { fatalError("Failed to render synthetic SVG: \(uri)") }
            return NSBitmapImageRep(cgImage: image.cgImage(forProposedRect: nil, context: nil, hints: nil)!)
        }
        let first = bitmap(prefix + red.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!)
        precondition(first.pixelsWide == 256 && first.colorAt(x: 120, y: 120)!.redComponent > 0.98)
        let second = bitmap("data:image/svg+xml;base64," + Data(blue.utf8).base64EncodedString())
        precondition(second.colorAt(x: 128, y: 128)!.blueComponent > 0.98 && second.colorAt(x: 0, y: 0)!.alphaComponent == 0)
        let triangle = bitmap(prefix + root + "<path d='M0 0L20 0L0 20Z' fill='#0f0'/></svg>")
        precondition(triangle.colorAt(x: 20, y: 20)!.greenComponent > 0.95 && triangle.colorAt(x: 235, y: 235)!.alphaComponent == 0)
        let gradient = "<defs><linearGradient id='fade' x2='100%25'><stop offset='0' stop-color='red'/><stop offset='100%25' stop-color='blue'/></linearGradient></defs>"
        let artwork = "<g transform='translate(5 5)' fill='url(#fade)'><g transform='scale(2)'><path d='M0 0h5v5H0z'/></g></g>"
        let blended = bitmap(prefix + root + artwork + gradient + "</svg>")
        precondition(blended.colorAt(x: 40, y: 110)!.alphaComponent == 0)
        precondition(blended.colorAt(x: 75, y: 110)!.redComponent > 0.8)
        precondition(blended.colorAt(x: 180, y: 110)!.blueComponent > 0.8)
        let curved = bitmap(prefix + root + "<path fill='red' d='m2 10c0-10 16-10 16 0q-8 16-16 0z'/></svg>")
        precondition(curved.colorAt(x: 128, y: 64)!.redComponent > 0.9)
        precondition(curved.colorAt(x: 128, y: 192)!.redComponent > 0.9)
        precondition(curved.colorAt(x: 30, y: 30)!.alphaComponent == 0)
        let rotated = bitmap(prefix + root + "<g transform='rotate(90 10 10)'><path fill-rule='evenodd' d='M0 0 10 0 10 10 0 10z M2 2h6v6h-6z'/></g></svg>")
        precondition(rotated.colorAt(x: 240, y: 16)!.alphaComponent > 0.9)
        precondition(rotated.colorAt(x: 192, y: 64)!.alphaComponent == 0)
        precondition(rotated.colorAt(x: 16, y: 16)!.alphaComponent == 0)
        let badBodies = ["<script/>", "<use href='file:///fake'/>", "<animate/>", "<image href='https://example.invalid'/>",
            "<g transform='translate(1,,2)'>" + rect + "</g>",
            "<g transform='matrix(1 2 2 4 0 0)'>" + rect + "</g>",
            String(repeating: "<g>", count: 7) + circle + String(repeating: "</g>", count: 7),
            "<defs><linearGradient id='p'>" + String(repeating: "<stop offset='0'/>", count: 17) + "</linearGradient></defs>",
            gradient.replacingOccurrences(of: "stop-color='blue'", with: "stop-color='url(file:///fake)'"),
            gradient.replacingOccurrences(of: "stop-color='red'", with: "stop-color='red' onclick='x'"),
            gradient + gradient, gradient.replacingOccurrences(of: "id='fade'", with: "id='fade' href='https://example.invalid'"),
            gradient.replacingOccurrences(of: "offset='100%25'", with: "offset='110%25'"),
            "<g fill='url(https://example.invalid)'>" + circle + "</g>", "<g transform='scale(0)'>" + rect + "</g>",
            "<g transform='scale(64) scale(2)'>" + rect + "</g>", "<path d='M0 0C1 2 3'/>",
            "<path d='M1 1l4096 0'/>", "<path d='M1 1z 1 1'/>", "<path d='M0 0" + String(repeating: "h1", count: 65) + "'/>",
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
        print("PASS: 6 SVG pixel fixtures, \(invalid.count) rejected inputs")
    }
}
