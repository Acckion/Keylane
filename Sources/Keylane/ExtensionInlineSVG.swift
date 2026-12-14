import AppKit

/// Only validated geometry and local gradients reaches the bitmap context. Never hand extension XML to an image loader.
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
        guard parser.parse(), parser.parserError == nil, drawing.stack.isEmpty,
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
            context.saveGState()
            context.concatenate(shape.style.transform)
            context.addPath(shape.path)
            switch shape.style.fill {
            case .solid(let color):
                context.setFillColor(color)
                context.fillPath(using: shape.style.rule)
            case .gradient(let id):
                guard let paint = drawing.gradients[id] else { return nil }
                let bounds = shape.path.boundingBoxOfPath
                if !bounds.isEmpty {
                    context.saveGState()
                    context.clip(using: shape.style.rule)
                    context.translateBy(x: bounds.minX, y: bounds.minY)
                    context.scaleBy(x: bounds.width, y: bounds.height)
                    context.drawLinearGradient(paint.gradient, start: paint.start, end: paint.end,
                                               options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
                    context.restoreGState()
                } else { context.beginPath() }
            }
            if shape.style.stroke.alpha > 0 {
                context.addPath(shape.path)
                context.setStrokeColor(shape.style.stroke)
                context.setLineWidth(shape.style.weight)
                context.strokePath()
            }
            context.restoreGState()
        }
        guard let bitmap = context.makeImage() else { return nil }
        return NSImage(cgImage: bitmap, size: size)
    }

    private enum Paint {
        case solid(CGColor)
        case gradient(String)
    }

    private struct Style {
        var transform = CGAffineTransform.identity
        var fill = Paint.solid(.black)
        var stroke = CGColor.clear
        var weight: CGFloat = 1
        var rule = CGPathFillRule.winding
    }

    private struct Shape {
        let path: CGPath
        let style: Style
    }

    private struct Gradient {
        let gradient: CGGradient
        let start, end: CGPoint
    }

    private struct Definition {
        let id: String
        let start, end: CGPoint
        var colors: [CGColor] = []
        var offsets: [CGFloat] = []
    }

    private final class Drawing: NSObject, XMLParserDelegate {
        var box: CGRect?
        var width = 0, height = 0
        var shapes: [Shape] = []
        var stack: [String] = []
        var gradients: [String: Gradient] = [:]
        private var definition: Definition?
        private var groups: [(style: Style, first: Int)] = []

        func parser(_ parser: XMLParser, foundCharacters text: String) {
            if !text.allSatisfy(\.isWhitespace) { parser.abortParsing() }
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            guard stack.popLast() == name else { return parser.abortParsing() }
            if name == "linearGradient" {
                guard let d = definition, d.colors.count >= 2,
                      let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                                                colors: d.colors as CFArray, locations: d.offsets) else {
                    return parser.abortParsing()
                }
                gradients[d.id] = Gradient(gradient: gradient, start: d.start, end: d.end)
                definition = nil
            } else if name == "g" {
                guard let group = groups.popLast(), group.first < shapes.count else { return parser.abortParsing() }
            }
        }

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName: String?, attributes a: [String: String]) {
            guard a.allSatisfy({ $0.value.utf8.count <= ($0.key == "d" ? 512 : 64) }) else {
                return parser.abortParsing()
            }
            var values = a
            switch (stack.last, name) {
            case (nil, "svg"):
                guard box == nil, let style = style(&values), viewport(values) else { return parser.abortParsing() }
                groups.append((style, 0))
            case ("svg", "defs"):
                guard a.isEmpty else { return parser.abortParsing() }
            case ("defs", "linearGradient"):
                guard gradients.count < 8, let id = a["id"], id.wholeMatch(of: #/[a-zA-Z_][a-zA-Z0-9_.-]*/#) != nil,
                      gradients[id] == nil, Set(a.keys).isSubset(of: ["id", "x1", "y1", "x2", "y2"]),
                      let x = fraction(a["x1"] ?? "0"), let y = fraction(a["y1"] ?? "0"),
                      let u = fraction(a["x2"] ?? "1"), let v = fraction(a["y2"] ?? "0"),
                      x != u || y != v else { return parser.abortParsing() }
                definition = Definition(id: id, start: CGPoint(x: x, y: y), end: CGPoint(x: u, y: v))
            case ("linearGradient", "stop"):
                guard let d = definition, d.colors.count < 16,
                      Set(a.keys).isSubset(of: ["offset", "stop-color", "stop-opacity"]),
                      let offset = fraction(a["offset"] ?? "0"), offset >= (d.offsets.last ?? 0),
                      let opacity = fraction(a["stop-opacity"] ?? "1"),
                      let base = color(a["stop-color"] ?? "black"),
                      let stop = base.copy(alpha: base.alpha * opacity) else { return parser.abortParsing() }
                definition?.colors.append(stop)
                definition?.offsets.append(offset)
            case ("svg", "g"), ("g", "g"):
                guard groups.count <= 6, let style = style(&values), values.isEmpty else { return parser.abortParsing() }
                groups.append((style, shapes.count))
            case ("svg", _), ("g", _):
                guard shapes.count < 64, let shape = shape(name, a) else { return parser.abortParsing() }
                shapes.append(shape)
            default: return parser.abortParsing()
            }
            stack.append(name)
        }

        private func fraction(_ text: String) -> CGFloat? {
            let percent = text.hasSuffix("%")
            guard let n = number(percent ? String(text.dropLast()) : text) else { return nil }
            let unit = percent ? n / 100 : n
            return (0...1).contains(unit) ? unit : nil
        }

        private func style(_ values: inout [String: String]) -> Style? {
            var result = groups.last?.style ?? Style()
            if let fill = values.removeValue(forKey: "fill") {
                if let match = fill.wholeMatch(of: #/url\(#([a-zA-Z_][a-zA-Z0-9_.-]*)\)/#) {
                    result.fill = .gradient(String(match.1))
                } else if let c = color(fill) { result.fill = .solid(c) }
                else { return nil }
            }
            if let rule = values.removeValue(forKey: "fill-rule") {
                guard rule == "evenodd" || rule == "nonzero" else { return nil }
                result.rule = rule == "evenodd" ? .evenOdd : .winding
            }
            if let stroke = values.removeValue(forKey: "stroke") {
                guard let c = color(stroke) else { return nil }
                result.stroke = c
            }
            if let weight = values.removeValue(forKey: "stroke-width") {
                guard let n = number(weight), n > 0, n <= 64 else { return nil }
                result.weight = n
            }
            if var rest = values.removeValue(forKey: "transform")?[...] {
                repeat {
                    guard let m = rest.prefixMatch(of: #/\s*(translate|scale|rotate|matrix)\s*\(([^()]+)\)\s*/#) else { return nil }
                    guard m.2.split(separator: ",", omittingEmptySubsequences: false).allSatisfy({
                        !$0.allSatisfy(\.isWhitespace)
                    }) else { return nil }
                    let args = m.2.split(whereSeparator: { $0 == "," || $0.isWhitespace })
                    let v = args.compactMap { number(String($0)) }
                    guard v.count == args.count else { return nil }
                    var t = result.transform
                    switch (String(m.1), v.count) {
                    case ("translate", 1...2): t = t.translatedBy(x: v[0], y: v.count == 2 ? v[1] : 0)
                    case ("scale", 1...2): t = t.scaledBy(x: v[0], y: v.last!)
                    case ("rotate", 1), ("rotate", 3):
                        if v.count == 3 { t = t.translatedBy(x: v[1], y: v[2]) }
                        t = t.rotated(by: v[0] * .pi / 180)
                        if v.count == 3 { t = t.translatedBy(x: -v[1], y: -v[2]) }
                    case ("matrix", 6):
                        t = CGAffineTransform(a: v[0], b: v[1], c: v[2], d: v[3], tx: v[4], ty: v[5]).concatenating(t)
                    default: return nil
                    }
                    guard [t.a, t.b, t.c, t.d].allSatisfy({ abs($0) <= 64 }),
                          abs(t.tx) <= 4096, abs(t.ty) <= 4096, abs(t.a * t.d - t.b * t.c) >= 0.000001 else { return nil }
                    result.transform = t
                    rest = rest[m.range.upperBound...]
                } while !rest.isEmpty
            }
            return result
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

        private func draw(_ data: String, into path: CGMutablePath) -> Bool {
            var rest = data[...].drop(while: { $0.isWhitespace })
            guard rest.first == "M" || rest.first == "m" else { return false }
            var command: Character?
            var segments = 0
            var current = CGPoint.zero, start = CGPoint.zero
            func coordinate(_ base: CGFloat) -> CGFloat? {
                guard let match = rest.prefixMatch(of: #/(-?(?:[0-9]+(?:\.[0-9]+)?|\.[0-9]+))\s*/#),
                      let n = number(String(match.1)), abs(n + base) <= 4096 else { return nil }
                rest = rest[match.range.upperBound...]
                if rest.first == "," {
                    rest = rest.dropFirst().drop(while: { $0.isWhitespace })
                    guard let next = rest.first, !next.isLetter else { return nil }
                }
                return n + base
            }
            while !rest.isEmpty {
                guard segments < 64 else { return false }
                if let letter = rest.first, letter.isLetter {
                    command = letter
                    rest = rest.dropFirst().drop(while: { $0.isWhitespace })
                }
                guard let op = command else { return false }
                let base = op.isLowercase ? current : CGPoint.zero
                func point() -> CGPoint? {
                    guard let x = coordinate(base.x), let y = coordinate(base.y) else { return nil }
                    return CGPoint(x: x, y: y)
                }
                switch op.uppercased() {
                case "M":
                    guard let p = point() else { return false }
                    path.move(to: p)
                    start = p
                    command = op == "M" ? "L" : "l"
                case "L":
                    guard let p = point() else { return false }
                    path.addLine(to: p)
                case "H":
                    guard let x = coordinate(base.x) else { return false }
                    path.addLine(to: CGPoint(x: x, y: current.y))
                case "V":
                    guard let y = coordinate(base.y) else { return false }
                    path.addLine(to: CGPoint(x: current.x, y: y))
                case "Q":
                    guard let c = point(), let p = point() else { return false }
                    path.addQuadCurve(to: p, control: c)
                case "C":
                    guard let c1 = point(), let c2 = point(), let p = point() else { return false }
                    path.addCurve(to: p, control1: c1, control2: c2)
                case "Z":
                    path.closeSubpath()
                    command = nil
                default: return false
                }
                current = command == nil ? start : path.currentPoint
                segments += 1
            }
            return segments >= 2
        }

        private func shape(_ name: String, _ a: [String: String]) -> Shape? {
            var values = a
            guard let style = style(&values) else { return nil }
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
                guard let data = values.removeValue(forKey: "d"), draw(data, into: path) else { return nil }
            default: return nil
            }
            guard values.isEmpty else { return nil }
            return Shape(path: path, style: style)
        }
    }
}
