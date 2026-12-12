import AppKit

/// Only flat geometry reaches the bitmap context. Never hand extension XML to an image loader.
enum ExtensionInlineSVG {
    @MainActor static func image(_ source: String) -> NSImage? {
        guard source.utf8.count <= 2048, let comma = source.firstIndex(of: ",") else { return nil }
        let payload = String(source[source.index(after: comma)...])
        let bytes: Data?
        switch source[..<comma].lowercased() {
        case "data:image/svg+xml", "data:image/svg+xml;charset=utf-8", "data:image/svg+xml;utf8":
            bytes = payload.removingPercentEncoding.map { Data($0.utf8) }
        case "data:image/svg+xml;base64", "data:image/svg+xml;charset=utf-8;base64":
            bytes = Data(base64Encoded: payload)
        default: return nil
        }
        // Before XML parsing, exclude alternate encodings, declarations, entities and instructions.
        guard let bytes, bytes.count <= 1800,
              bytes.allSatisfy({ (32...126).contains($0) || [9, 10, 13].contains($0) }),
              !bytes.contains(38), !bytes.contains(33), !bytes.contains(63) else { return nil }
        let parser = XMLParser(data: bytes)
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        let drawing = Drawing()
        parser.delegate = drawing
        guard parser.parse(), parser.parserError == nil, drawing.depth == 0,
              !drawing.shapes.isEmpty, let box = drawing.box,
              let context = CGContext(data: nil, width: drawing.width, height: drawing.height,
                                      bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let size = CGSize(width: drawing.width, height: drawing.height)
        let scale = min(size.width / box.width, size.height / box.height)
        context.translateBy(x: size.width / 2, y: size.height / 2)
        context.scaleBy(x: scale, y: -scale)
        context.translateBy(x: -box.midX, y: -box.midY)
        for shape in drawing.shapes {
            context.addPath(shape.path)
            context.setFillColor(shape.fill)
            context.setStrokeColor(shape.stroke)
            context.setLineWidth(shape.weight)
            context.drawPath(using: .fillStroke)
        }
        guard let bitmap = context.makeImage() else { return nil }
        return NSImage(cgImage: bitmap, size: size)
    }

    private struct Shape {
        let path: CGPath
        let fill: CGColor
        let stroke: CGColor
        let weight: CGFloat
    }

    private final class Drawing: NSObject, XMLParserDelegate {
        var box: CGRect?
        var width = 0, height = 0, depth = 0
        var shapes: [Shape] = []

        func parser(_ parser: XMLParser, foundCharacters text: String) {
            if !text.allSatisfy(\.isWhitespace) { parser.abortParsing() }
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            depth -= 1
        }

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName: String?, attributes a: [String: String]) {
            guard a.allSatisfy({ $0.value.utf8.count <= ($0.key == "d" ? 512 : 64) }) else {
                return parser.abortParsing()
            }
            if depth == 0, box == nil, name == "svg", viewport(a) {
                depth += 1
            } else if depth == 1, shapes.count < 64, let shape = shape(name, a) {
                shapes.append(shape)
                depth += 1
            } else {
                parser.abortParsing()
            }
        }

        private func number(_ value: String) -> CGFloat? {
            guard value.utf8.count <= 12, value.wholeMatch(of: #/-?(?:[0-9]+(?:\.[0-9]+)?|\.[0-9]+)/#) != nil,
                  let n = Double(value), abs(n) <= 4096 else { return nil }
            return n
        }

        private func viewport(_ a: [String: String]) -> Bool {
            guard Set(a.keys).isSubset(of: ["xmlns", "width", "height", "viewBox"]),
                  a["xmlns"] == "http://www.w3.org/2000/svg" else { return false }
            if let raw = a["viewBox"] {
                let parts = raw.split(whereSeparator: { $0.isWhitespace || $0 == "," })
                let v = parts.compactMap { number(String($0)) }
                guard parts.count == 4, v.count == 4, v[2] >= 1, v[3] >= 1 else { return false }
                box = CGRect(x: v[0], y: v[1], width: v[2], height: v[3])
            }
            if let box, a["width"] == nil, a["height"] == nil {
                let factor = 256 / max(box.width, box.height)
                width = max(1, Int((box.width * factor).rounded()))
                height = max(1, Int((box.height * factor).rounded()))
            } else {
                guard let w = number(a["width"] ?? ""), let h = number(a["height"] ?? ""),
                      (1...512).contains(w), (1...512).contains(h) else { return false }
                let factor = min(1, 256 / max(w, h))
                width = max(1, Int((w * factor).rounded()))
                height = max(1, Int((h * factor).rounded()))
                if box == nil { box = CGRect(x: 0, y: 0, width: w, height: h) }
            }
            return true
        }

        private func color(_ value: String) -> CGColor? {
            let names = ["black": "#000", "white": "#fff", "red": "#f00", "green": "#008000", "blue": "#00f"]
            if value == "none" || value == "transparent" { return .clear }
            let hex = names[value] ?? value
            guard hex.first == "#", [4, 7].contains(hex.count), hex.dropFirst().allSatisfy(\.isHexDigit) else { return nil }
            let digits = hex.count == 4 ? hex.dropFirst().map { "\($0)\($0)" }.joined() : String(hex.dropFirst())
            guard let rgb = Int(digits, radix: 16) else { return nil }
            return CGColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat(rgb >> 8 & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: 1)
        }

        private func shape(_ name: String, _ a: [String: String]) -> Shape? {
            var values = a
            guard let fill = color(values.removeValue(forKey: "fill") ?? "black"),
                  let stroke = color(values.removeValue(forKey: "stroke") ?? "none"),
                  let weight = number(values.removeValue(forKey: "stroke-width") ?? "1"),
                  weight > 0, weight <= 64 else { return nil }
            func take(_ key: String) -> CGFloat? { number(values.removeValue(forKey: key) ?? "0") }
            let path = CGMutablePath()
            switch name {
            case "rect":
                guard let x = take("x"), let y = take("y"), let w = take("width"), let h = take("height"),
                      w > 0, h > 0 else { return nil }
                path.addRect(CGRect(x: x, y: y, width: w, height: h))
            case "circle", "ellipse":
                guard let x = take("cx"), let y = take("cy"), let rx = take(name == "circle" ? "r" : "rx"),
                      let ry = name == "circle" ? rx : take("ry"), rx > 0, ry > 0 else { return nil }
                path.addEllipse(in: CGRect(x: x - rx, y: y - ry, width: 2 * rx, height: 2 * ry))
            case "line":
                guard let x = take("x1"), let y = take("y1"), let endX = take("x2"), let endY = take("y2") else { return nil }
                path.move(to: CGPoint(x: x, y: y))
                path.addLine(to: CGPoint(x: endX, y: endY))
            case "path":
                // Explicit, absolute move/line commands only. No implicit repetition or curves.
                guard var rest = values.removeValue(forKey: "d")?[...], rest.first == "M" else { return nil }
                var segments = 0
                while !rest.isEmpty {
                    if rest == "Z" || rest == "z" { path.closeSubpath(); break }
                    guard segments < 64, let match = rest.prefixMatch(of: #/([ML])\s*(-?[0-9.]+)[ ,]+(-?[0-9.]+)\s*/#),
                          let x = number(String(match.2)), let y = number(String(match.3)) else { return nil }
                    let point = CGPoint(x: x, y: y)
                    if match.1 == "M" { path.move(to: point) } else { path.addLine(to: point) }
                    rest = rest[match.range.upperBound...]
                    segments += 1
                }
                guard segments >= 2 else { return nil }
            default: return nil
            }
            guard values.isEmpty else { return nil }
            return Shape(path: path, fill: fill, stroke: stroke, weight: weight)
        }
    }
}
