import AppKit
import CoreText

/// Only validated paths, glyph outlines and local gradients reach the bitmap context. Never hand extension XML to an image loader.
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
              String(data: bytes, encoding: .utf8) != nil,
              bytes.allSatisfy({ $0 >= 32 || [9, 10, 13].contains($0) }),
              !bytes.contains(38), !bytes.contains(33), !bytes.contains(63) else { return nil }
        // Collect only local style rules first so declarations can follow their targets.
        let sheet = Sheet()
        if bytes.range(of: Data("<style".utf8)) != nil {
            let scan = XMLParser(data: bytes)
            scan.externalEntityResolvingPolicy = .never
            scan.shouldResolveExternalEntities = false
            scan.delegate = sheet
            guard scan.parse(), scan.parserError == nil else { return nil }
        }
        let parser = XMLParser(data: bytes)
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        let drawing = Drawing()
        drawing.sheet = sheet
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
                    let options: CGGradientDrawingOptions = [.drawsBeforeStartLocation, .drawsAfterEndLocation]
                    if let radius = paint.radius {
                        context.drawRadialGradient(paint.gradient, startCenter: paint.start, startRadius: 0,
                                                   endCenter: paint.end, endRadius: radius, options: options)
                    } else {
                        context.drawLinearGradient(paint.gradient, start: paint.start, end: paint.end, options: options)
                    }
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
        var fontSize: CGFloat = 16
        var font = "Helvetica" as CFString
        var anchor: CGFloat = 0
        var bold = false
        var rule = CGPathFillRule.winding
    }

    private struct Shape {
        let path: CGPath
        let style: Style
    }

    private struct Gradient {
        let gradient: CGGradient
        let start, end: CGPoint
        var radius: CGFloat? = nil
    }

    private struct Definition {
        let id: String
        let start, end: CGPoint
        var radius: CGFloat? = nil
        var colors: [CGColor] = []
        var offsets: [CGFloat] = []
    }

    // A small presentation-property cascade. No WebView, imports, scripts or remote fonts.
    private final class Sheet: NSObject, XMLParserDelegate {
        private var content: String?
        private var rules: [(selector: String, values: [String: String])] = []

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String]) {
            if name == "style" { content = "" }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { content?.append(string) }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            guard name == "style", let css = content else { return }
            content = nil
            var rest = css[...].drop(while: \.isWhitespace)
            guard !rest.isEmpty else { return parser.abortParsing() }
            while !rest.isEmpty {
                guard rules.count < 24,
                      let m = rest.prefixMatch(of: #/([.#]?[A-Za-z_][A-Za-z0-9_-]*)\s*\{([^{}]+)\}\s*/#),
                      let values = declarations(String(m.2)) else { return parser.abortParsing() }
                rules.append((String(m.1), values))
                rest = rest[m.range.upperBound...]
            }
        }

        private func declarations(_ css: String) -> [String: String]? {
            var result: [String: String] = [:]
            for pair in css.split(separator: ";") {
                if pair.allSatisfy(\.isWhitespace) { continue }
                let parts = pair.split(separator: ":", omittingEmptySubsequences: false)
                guard parts.count == 2 else { return nil }
                let key = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
                let value = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
                guard ["fill", "fill-rule", "stroke", "stroke-width", "stop-color", "stop-opacity",
                       "font-size", "font-weight", "font-family", "text-anchor"].contains(key),
                      (1...64).contains(value.utf8.count),
                      !value.contains("(") || (key == "fill" && value.wholeMatch(of: #/url\(#([a-zA-Z_][a-zA-Z0-9_.-]*)\)/#) != nil)
                else { return nil }
                result[key] = value
            }
            return result.isEmpty ? nil : result
        }

        func resolve(_ name: String, _ attributes: [String: String]) -> [String: String]? {
            var values = attributes
            let classes = (values.removeValue(forKey: "class") ?? "").split(whereSeparator: \.isWhitespace)
            let id = values["id"]
            if name != "linearGradient" && name != "radialGradient" { values["id"] = nil }
            for rule in rules where rule.selector == name { values.merge(rule.values) { $1 } }
            for rule in rules where rule.selector.first == "." && classes.contains(rule.selector.dropFirst()) {
                values.merge(rule.values) { $1 }
            }
            if let id {
                for rule in rules where rule.selector == "#" + id { values.merge(rule.values) { $1 } }
            }
            if let inline = values.removeValue(forKey: "style") {
                guard let props = declarations(inline) else { return nil }
                values.merge(props) { $1 }
            }
            return values
        }
    }

    private final class Drawing: NSObject, XMLParserDelegate {
        var sheet = Sheet()
        private var label: (style: Style, origin: CGPoint, text: String)?
        var box: CGRect?
        var width = 0, height = 0
        var shapes: [Shape] = []
        var stack: [String] = []
        var gradients: [String: Gradient] = [:]
        private var definition: Definition?
        private var groups: [(style: Style, first: Int)] = []

        func parser(_ parser: XMLParser, foundCharacters text: String) {
            if stack.last == "style" { return }
            if stack.last == "text" {
                label?.text.append(text)
                if (label?.text.utf8.count ?? 0) > 256 { parser.abortParsing() }
                return
            }
            if !text.allSatisfy(\.isWhitespace) { parser.abortParsing() }
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            guard stack.popLast() == name else { return parser.abortParsing() }
            if name == "text" {
                guard let label, let path = glyphs(label.text, at: label.origin, style: label.style)
                else { return parser.abortParsing() }
                shapes.append(Shape(path: path, style: label.style))
                self.label = nil
            } else if name == "linearGradient" || name == "radialGradient" {
                guard let d = definition, d.colors.count >= 2,
                      let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                                                colors: d.colors as CFArray, locations: d.offsets) else {
                    return parser.abortParsing()
                }
                gradients[d.id] = Gradient(gradient: gradient, start: d.start, end: d.end, radius: d.radius)
                definition = nil
            } else if name == "g" {
                guard let group = groups.popLast(), group.first < shapes.count else { return parser.abortParsing() }
            }
        }

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName: String?, attributes raw: [String: String]) {
            guard raw.allSatisfy({ $0.value.utf8.count <= ($0.key == "d" ? 512 : $0.key == "style" ? 256 : 64) }),
                  let a = sheet.resolve(name, raw) else {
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
            case ("defs", "radialGradient"):
                guard gradients.count < 8, let id = a["id"], id.wholeMatch(of: #/[a-zA-Z_][a-zA-Z0-9_.-]*/#) != nil,
                      gradients[id] == nil, Set(a.keys).isSubset(of: ["id", "cx", "cy", "r", "fx", "fy"]),
                      let cx = fraction(a["cx"] ?? ".5"), let cy = fraction(a["cy"] ?? ".5"),
                      let fx = fraction(a["fx"] ?? a["cx"] ?? ".5"), let fy = fraction(a["fy"] ?? a["cy"] ?? ".5"),
                      let r = fraction(a["r"] ?? ".5"), hypot(cx - fx, cy - fy) < r else { return parser.abortParsing() }
                definition = Definition(id: id, start: CGPoint(x: fx, y: fy), end: CGPoint(x: cx, y: cy), radius: r)
            case ("svg", "style"), ("defs", "style"):
                guard raw.isEmpty || raw == ["type": "text/css"] else { return parser.abortParsing() }
            case ("svg", "text"), ("g", "text"):
                guard shapes.count < 64, let style = style(&values),
                      let x = number(values.removeValue(forKey: "x") ?? "0"),
                      let y = number(values.removeValue(forKey: "y") ?? "0"), values.isEmpty else { return parser.abortParsing() }
                label = (style, CGPoint(x: x, y: y), "")
            case ("linearGradient", "stop"), ("radialGradient", "stop"):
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

        private func glyphs(_ text: String, at point: CGPoint, style: Style) -> CGPath? {
            let base = CTFontCreateWithName(style.font, style.fontSize, nil)
            let font = style.bold ? CTFontCreateCopyWithSymbolicTraits(base, 0, nil, .boldTrait, .boldTrait) ?? base : base
            let string = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: [.font: font]))
            let x = point.x - style.anchor * CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
            let path = CGMutablePath()
            guard let runs = CTLineGetGlyphRuns(line) as? [CTRun] else { return nil }
            for run in runs {
                let attributes = CTRunGetAttributes(run) as NSDictionary
                guard let face = attributes[kCTFontAttributeName] as? NSFont else { return nil }
                for i in 0..<CTRunGetGlyphCount(run) {
                    let range = CFRange(location: i, length: 1)
                    var glyph = CGGlyph(), position = CGPoint.zero
                    CTRunGetGlyphs(run, range, &glyph)
                    CTRunGetPositions(run, range, &position)
                    if let outline = CTFontCreatePathForGlyph(face as CTFont, glyph, nil) {
                        path.addPath(outline, transform: CGAffineTransform(a: 1, b: 0, c: 0, d: -1,
                                                                         tx: x + position.x, ty: point.y - position.y))
                    }
                }
            }
            return path.isEmpty ? nil : path
        }

        private func fraction(_ text: String) -> CGFloat? {
            let percent = text.hasSuffix("%")
            guard let n = number(percent ? String(text.dropLast()) : text) else { return nil }
            let unit = percent ? n / 100 : n
            return (0...1).contains(unit) ? unit : nil
        }

        private func style(_ values: inout [String: String]) -> Style? {
            var result = groups.last?.style ?? Style()
            if let size = values.removeValue(forKey: "font-size") {
                guard let n = number(size.hasSuffix("px") ? String(size.dropLast(2)) : size),
                      n > 0, n <= 256 else { return nil }
                result.fontSize = n
            }
            if let font = values.removeValue(forKey: "font-family") {
                switch font.lowercased() {
                case "sans-serif", "system-ui", "helvetica", "arial": result.font = "Helvetica" as CFString
                case "serif": result.font = "Times-Roman" as CFString
                case "monospace": result.font = "Menlo" as CFString
                default: return nil
                }
            }
            if let weight = values.removeValue(forKey: "font-weight") {
                guard ["normal", "400", "bold", "700"].contains(weight) else { return nil }
                result.bold = weight == "bold" || weight == "700"
            }
            if let anchor = values.removeValue(forKey: "text-anchor") {
                guard ["start", "middle", "end"].contains(anchor) else { return nil }
                result.anchor = anchor == "start" ? 0 : anchor == "middle" ? 0.5 : 1
            }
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

        // Convert endpoint arcs to a rotated unit circle. Limit each cubic to a
        // quarter turn and keep the final endpoint exact for relative commands.
        private func arc(_ path: CGMutablePath, from start: CGPoint, to end: CGPoint,
                         rx: CGFloat, ry: CGFloat, rotation: CGFloat, large: Bool, sweep: Bool) -> Bool {
            guard rx >= 0, ry >= 0 else { return false }
            if start == end { return true }
            if rx == 0 || ry == 0 { path.addLine(to: end); return true }
            let angle = rotation * .pi / 180
            let c = cos(angle), s = sin(angle)
            let dx = (start.x - end.x) / 2, dy = (start.y - end.y) / 2
            let x = (dx * c + dy * s) / rx, y = (dy * c - dx * s) / ry
            let radius = hypot(x, y)
            guard radius.isFinite, radius > 0 else { return false }
            let scale = max(1, radius)
            let a = rx * scale, b = ry * scale
            guard a <= 4096, b <= 4096 else { return false }
            let shift = sqrt(max(0, 1 - radius * radius)) * (large == sweep ? -1 : 1)
            let u = y / radius * shift, v = -x / radius * shift
            let cx = (start.x + end.x) / 2 + c * a * u - s * b * v
            let cy = (start.y + end.y) / 2 + s * a * u + c * b * v
            let first = atan2(y / scale - v, x / scale - u)
            let small = 2 * asin(min(1, radius))
            let delta = (large ? 2 * .pi - small : small) * (sweep ? 1 : -1)
            let count = max(1, Int(ceil(abs(delta) / (.pi / 2))))
            let step = delta / CGFloat(count)
            let k = 4 / CGFloat(3) * tan(step / 4)
            func point(_ t: CGFloat, tangent: CGFloat) -> CGPoint {
                let px = a * (cos(t) - tangent * sin(t))
                let py = b * (sin(t) + tangent * cos(t))
                return CGPoint(x: cx + c * px - s * py, y: cy + s * px + c * py)
            }
            for i in 0..<count {
                let t = first + CGFloat(i) * step
                let p = i == count - 1 ? end : point(t + step, tangent: 0)
                let p1 = point(t, tangent: k), p2 = point(t + step, tangent: -k)
                guard [p, p1, p2].allSatisfy({ abs($0.x) <= 4096 && abs($0.y) <= 4096 }) else { return false }
                path.addCurve(to: p, control1: p1, control2: p2)
            }
            return true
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
                case "A":
                    func flag() -> Bool? {
                        guard let digit = rest.first, digit == "0" || digit == "1" else { return nil }
                        rest = rest.dropFirst().drop(while: { $0.isWhitespace })
                        if rest.first == "," { rest = rest.dropFirst().drop(while: { $0.isWhitespace }) }
                        return digit == "1"
                    }
                    guard let rx = coordinate(0), let ry = coordinate(0), let rotation = coordinate(0),
                          let large = flag(), let sweep = flag(), let p = point(),
                          arc(path, from: current, to: p, rx: rx, ry: ry, rotation: rotation,
                              large: large, sweep: sweep) else { return false }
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
