import SwiftUI

/// The mockup's own icons (`Prototipo.dc.html`) drawn from their SVG path data, so the menu bar
/// panel shows the same glyphs as the boards instead of the heavier SF Symbols that stand in for
/// them. Every icon there is a 24-unit grid stroked with round caps and joins at 1.8 units (a
/// layer may override the width); the view scales grid and stroke together to `size`.
///
/// The parser reads the subset the prototype uses: `M m L l H h V v C c S s A a Z z`.
struct PanelSVGGlyph: View {
    struct Layer {
        var d: String
        /// Stroke width in grid units (the prototype's `stroke-width`).
        var width: CGFloat = 1.8
        /// A solid shape (the play triangle) instead of a stroke.
        var filled = false
    }

    let layers: [Layer]
    let size: CGFloat

    init(_ layers: [Layer], size: CGFloat) {
        self.layers = layers
        self.size = size
    }

    init(_ d: String, width: CGFloat = 1.8, filled: Bool = false, size: CGFloat) {
        self.init([Layer(d: d, width: width, filled: filled)], size: size)
    }

    var body: some View {
        let paths = layers.map { PanelSVGPath.path($0.d) }
        Canvas { context, canvasSize in
            let k = min(canvasSize.width, canvasSize.height) / 24
            for (layer, path) in zip(layers, paths) {
                let scaled = path.applying(CGAffineTransform(scaleX: k, y: k))
                if layer.filled { context.fill(scaled, with: .foreground) }
                else { context.stroke(scaled, with: .foreground, style: StrokeStyle(lineWidth: layer.width * k, lineCap: .round, lineJoin: .round)) }
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// The glyphs the panel uses, with the path data copied from the prototype's markup.
extension PanelSVGGlyph {
    /// `.ic.l` trash of the «Dimenticare i dati di studio?» alert.
    static func trash(size: CGFloat) -> PanelSVGGlyph {
        PanelSVGGlyph(["M4.5 6.5h15", "M9.5 6.5V4.5h5v2", "M6.5 6.5l1 13h9l1-13", "M10.2 10.5v5.5M13.8 10.5v5.5"].map { PanelSVGGlyph.Layer(d: $0) }, size: size)
    }
    static func check(size: CGFloat) -> PanelSVGGlyph { PanelSVGGlyph("M6.2 12.9 10 16.7 17.9 8", width: 2.8, size: size) }
    static func chevron(size: CGFloat) -> PanelSVGGlyph { PanelSVGGlyph("m9.5 6 6 6-6 6", width: 2.2, size: size) }
    static func list(size: CGFloat) -> PanelSVGGlyph { PanelSVGGlyph("M4 6h16M4 12h16M4 18h16", width: 2.4, size: size) }
    static func grid(size: CGFloat) -> PanelSVGGlyph {
        PanelSVGGlyph(["M5.5 4h3.5a1.5 1.5 0 0 1 1.5 1.5V9A1.5 1.5 0 0 1 9 10.5H5.5A1.5 1.5 0 0 1 4 9V5.5A1.5 1.5 0 0 1 5.5 4z",
                       "M15 4h3.5A1.5 1.5 0 0 1 20 5.5V9a1.5 1.5 0 0 1-1.5 1.5H15A1.5 1.5 0 0 1 13.5 9V5.5A1.5 1.5 0 0 1 15 4z",
                       "M5.5 13.5H9a1.5 1.5 0 0 1 1.5 1.5v3.5A1.5 1.5 0 0 1 9 20H5.5A1.5 1.5 0 0 1 4 18.5V15a1.5 1.5 0 0 1 1.5-1.5z",
                       "M15 13.5h3.5A1.5 1.5 0 0 1 20 15v3.5a1.5 1.5 0 0 1-1.5 1.5H15a1.5 1.5 0 0 1-1.5-1.5V15A1.5 1.5 0 0 1 15 13.5z"].map { PanelSVGGlyph.Layer(d: $0) }, size: size)
    }
    static func document(size: CGFloat) -> PanelSVGGlyph { PanelSVGGlyph(["M7 3.5h6.5L18 8v12.5H7z", "M13 3.5V8h5"].map { PanelSVGGlyph.Layer(d: $0) }, size: size) }
    static func folder(size: CGFloat) -> PanelSVGGlyph { PanelSVGGlyph("M3.5 7.5a2 2 0 0 1 2-2h3.6l2 2h7.4a2 2 0 0 1 2 2v7a2 2 0 0 1-2 2h-13a2 2 0 0 1-2-2z", size: size) }
    static func gear(size: CGFloat) -> PanelSVGGlyph {
        PanelSVGGlyph(["M12.22 2h-.44a2 2 0 0 0-2 2v.18a2 2 0 0 1-1 1.73l-.43.25a2 2 0 0 1-2 0l-.15-.08a2 2 0 0 0-2.73.73l-.22.38a2 2 0 0 0 .73 2.73l.15.1a2 2 0 0 1 1 1.72v.51a2 2 0 0 1-1 1.74l-.15.09a2 2 0 0 0-.73 2.73l.22.38a2 2 0 0 0 2.73.73l.15-.08a2 2 0 0 1 2 0l.43.25a2 2 0 0 1 1 1.73V20a2 2 0 0 0 2 2h.44a2 2 0 0 0 2-2v-.18a2 2 0 0 1 1-1.73l.43-.25a2 2 0 0 1 2 0l.15.08a2 2 0 0 0 2.73-.73l.22-.39a2 2 0 0 0-.73-2.73l-.15-.08a2 2 0 0 1-1-1.74v-.5a2 2 0 0 1 1-1.74l.15-.09a2 2 0 0 0 .73-2.73l-.22-.38a2 2 0 0 0-2.73-.73l-.15.08a2 2 0 0 1-2 0l-.43-.25a2 2 0 0 1-1-1.73V4a2 2 0 0 0-2-2z",
                       "M15 12a3 3 0 1 1-6 0a3 3 0 1 1 6 0z"].map { PanelSVGGlyph.Layer(d: $0) }, size: size)
    }
    static func power(size: CGFloat) -> PanelSVGGlyph { PanelSVGGlyph(["M12 3.5v8", "M7.2 6.6a7.5 7.5 0 1 0 9.6 0"].map { PanelSVGGlyph.Layer(d: $0) }, size: size) }
    static func person(size: CGFloat) -> PanelSVGGlyph {
        PanelSVGGlyph(["M15.5 8.5a3.5 3.5 0 1 1-7 0a3.5 3.5 0 1 1 7 0z", "M5 20c1.3-3.4 4-5 7-5s5.7 1.6 7 5"].map { PanelSVGGlyph.Layer(d: $0) }, size: size)
    }
    static func undo(size: CGFloat) -> PanelSVGGlyph { PanelSVGGlyph(["M9 14 4 9l5-5", "M4 9h10.5a5.5 5.5 0 0 1 0 11H11"].map { PanelSVGGlyph.Layer(d: $0) }, size: size) }
    static func play(size: CGFloat) -> PanelSVGGlyph {
        PanelSVGGlyph("M8 5.2v13.6a.6.6 0 0 0 .9.5l10.6-6.8a.6.6 0 0 0 0-1L8.9 4.7a.6.6 0 0 0-.9.5z", filled: true, size: size)
    }
}

/// SVG path data to a `Path` on the 24-unit grid. Arcs follow the SVG implementation notes
/// (endpoint to centre conversion) and are emitted as cubic segments.
enum PanelSVGPath {
    static func path(_ d: String) -> Path {
        var scanner = Scanner(d)
        var path = Path()
        var current = CGPoint.zero
        var start = CGPoint.zero
        var lastControl: CGPoint?
        var command: Character = "M"
        while let next = scanner.nextCommand() {
            command = next ?? command
            let relative = command.isLowercase
            let base = relative ? current : .zero
            func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: base.x + x, y: base.y + y) }
            switch command.uppercased() {
            case "M":
                guard let x = scanner.number(), let y = scanner.number() else { return path }
                current = point(x, y); start = current; path.move(to: current); lastControl = nil
                // Further pairs after a move are implicit line-tos.
                command = relative ? "l" : "L"
            case "L":
                guard let x = scanner.number(), let y = scanner.number() else { return path }
                current = point(x, y); path.addLine(to: current); lastControl = nil
            case "H":
                guard let x = scanner.number() else { return path }
                current = CGPoint(x: relative ? current.x + x : x, y: current.y); path.addLine(to: current); lastControl = nil
            case "V":
                guard let y = scanner.number() else { return path }
                current = CGPoint(x: current.x, y: relative ? current.y + y : y); path.addLine(to: current); lastControl = nil
            case "C":
                guard let x1 = scanner.number(), let y1 = scanner.number(), let x2 = scanner.number(), let y2 = scanner.number(),
                      let x = scanner.number(), let y = scanner.number() else { return path }
                let c2 = point(x2, y2)
                let end = point(x, y)
                path.addCurve(to: end, control1: point(x1, y1), control2: c2); lastControl = c2; current = end
            case "S":
                guard let x2 = scanner.number(), let y2 = scanner.number(), let x = scanner.number(), let y = scanner.number() else { return path }
                let c1 = lastControl.map { CGPoint(x: 2 * current.x - $0.x, y: 2 * current.y - $0.y) } ?? current
                let c2 = point(x2, y2)
                let end = point(x, y)
                path.addCurve(to: end, control1: c1, control2: c2); lastControl = c2; current = end
            case "A":
                guard let rx = scanner.number(), let ry = scanner.number(), let rotation = scanner.number(),
                      let large = scanner.flag(), let sweep = scanner.flag(), let x = scanner.number(), let y = scanner.number() else { return path }
                let end = point(x, y)
                addArc(to: &path, from: current, end: end, rx: rx, ry: ry, rotation: rotation, large: large, sweep: sweep)
                current = end; lastControl = nil
            case "Z":
                path.closeSubpath(); current = start; lastControl = nil
            default:
                return path
            }
        }
        return path
    }

    private static func addArc(to path: inout Path, from p0: CGPoint, end p1: CGPoint, rx rx0: CGFloat, ry ry0: CGFloat, rotation: CGFloat, large: Bool, sweep: Bool) {
        var rx = abs(rx0), ry = abs(ry0)
        guard p0 != p1 else { return }
        guard rx > 0, ry > 0 else { path.addLine(to: p1); return }
        let phi = rotation * .pi / 180
        let cosPhi = cos(phi), sinPhi = sin(phi)
        let dx = (p0.x - p1.x) / 2, dy = (p0.y - p1.y) / 2
        let x1 = cosPhi * dx + sinPhi * dy
        let y1 = -sinPhi * dx + cosPhi * dy
        let lambda = (x1 * x1) / (rx * rx) + (y1 * y1) / (ry * ry)
        if lambda > 1 { let s = sqrt(lambda); rx *= s; ry *= s }
        let numerator = rx * rx * ry * ry - rx * rx * y1 * y1 - ry * ry * x1 * x1
        let denominator = rx * rx * y1 * y1 + ry * ry * x1 * x1
        var coefficient = denominator == 0 ? 0 : sqrt(max(0, numerator / denominator))
        if large == sweep { coefficient = -coefficient }
        let cxp = coefficient * rx * y1 / ry
        let cyp = -coefficient * ry * x1 / rx
        let cx = cosPhi * cxp - sinPhi * cyp + (p0.x + p1.x) / 2
        let cy = sinPhi * cxp + cosPhi * cyp + (p0.y + p1.y) / 2
        func angle(_ ux: CGFloat, _ uy: CGFloat, _ vx: CGFloat, _ vy: CGFloat) -> CGFloat {
            let a = atan2(ux * vy - uy * vx, ux * vx + uy * vy)
            return a
        }
        let theta1 = angle(1, 0, (x1 - cxp) / rx, (y1 - cyp) / ry)
        var delta = angle((x1 - cxp) / rx, (y1 - cyp) / ry, (-x1 - cxp) / rx, (-y1 - cyp) / ry)
        if !sweep && delta > 0 { delta -= 2 * .pi }
        if sweep && delta < 0 { delta += 2 * .pi }
        let segments = max(1, Int(ceil(abs(delta) / (.pi / 2))))
        let step = delta / CGFloat(segments)
        let alpha = 4 / 3 * tan(step / 4)
        var theta = theta1
        func ellipse(_ t: CGFloat) -> (point: CGPoint, derivative: CGPoint) {
            let ct = cos(t), st = sin(t)
            let px = cx + rx * ct * cosPhi - ry * st * sinPhi
            let py = cy + rx * ct * sinPhi + ry * st * cosPhi
            let dxt = -rx * st * cosPhi - ry * ct * sinPhi
            let dyt = -rx * st * sinPhi + ry * ct * cosPhi
            return (CGPoint(x: px, y: py), CGPoint(x: dxt, y: dyt))
        }
        for _ in 0..<segments {
            let a = ellipse(theta), b = ellipse(theta + step)
            path.addCurve(to: b.point,
                          control1: CGPoint(x: a.point.x + alpha * a.derivative.x, y: a.point.y + alpha * a.derivative.y),
                          control2: CGPoint(x: b.point.x - alpha * b.derivative.x, y: b.point.y - alpha * b.derivative.y))
            theta += step
        }
    }

    /// A minimal tokenizer over path data.
    private struct Scanner {
        private let chars: [Character]
        private var index = 0
        init(_ text: String) { chars = Array(text) }

        /// The next command letter (`.some(letter)`), `.some(nil)` when numbers continue the
        /// previous command, `nil` at the end.
        mutating func nextCommand() -> Character?? {
            skipSeparators()
            guard index < chars.count else { return nil }
            if chars[index].isLetter { defer { index += 1 }; return .some(chars[index]) }
            return .some(nil)
        }

        private mutating func skipSeparators() { while index < chars.count, chars[index] == " " || chars[index] == "," || chars[index] == "\n" { index += 1 } }

        /// An arc flag: a single `0` or `1`, which the compact syntax may glue to the next number.
        mutating func flag() -> Bool? {
            skipSeparators()
            guard index < chars.count, chars[index] == "0" || chars[index] == "1" else { return nil }
            defer { index += 1 }
            return chars[index] == "1"
        }

        mutating func number() -> CGFloat? {
            skipSeparators()
            let begin = index
            if index < chars.count, chars[index] == "-" || chars[index] == "+" { index += 1 }
            var seenDot = false
            while index < chars.count {
                let c = chars[index]
                if c.isNumber { index += 1 }
                else if c == ".", !seenDot { seenDot = true; index += 1 }
                else { break }
            }
            guard index > begin, let value = Double(String(chars[begin..<index])) else { index = begin; return nil }
            return CGFloat(value)
        }
    }
}
