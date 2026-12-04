import AppKit

/// The «Tocco» status item icon (`MenuIcon` board, issue #347): the mortarboard drawn from the
/// board's 24-unit paths as a template image, so macOS tints it for the menu bar's appearance,
/// plus one mark per state in the top-right corner (`MenuBarIconState`).
///
/// `nonisolated` on purpose: the image's drawing handler runs whenever AppKit renders the status
/// item, from AppKit's own call. Created here, outside any actor, the handler has no isolation
/// to verify, so AppKit never enters main-actor code through it (issues #30, #31).
enum MenuBarIcon {
    /// The status item's glyph size in points (`.mbt .ic`: 18 px).
    nonisolated static let size = NSSize(width: 18, height: 18)
    /// The board's stroke width for the menu bar size (`stroke-width` 1.7 on the 24-unit grid).
    nonisolated static let strokeWidth: CGFloat = 1.7

    nonisolated static func image(for state: MenuBarIconState) -> NSImage {
        let image = NSImage(size: size, flipped: true) { rect in
            draw(state, in: rect)
            return true
        }
        image.isTemplate = true
        return image
    }

    /// Draws `state` into `rect` (24-unit grid scaled to fit, y down as in the SVG).
    nonisolated static func draw(_ state: MenuBarIconState, in rect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        defer { context.restoreGState() }
        let scale = min(rect.width, rect.height) / 24
        context.translateBy(x: rect.minX, y: rect.minY)
        context.scaleBy(x: scale, y: scale)
        NSColor.black.set()
        for path in capPaths() + markPaths(state) { stroke(path) }
        switch state {
        case .syncing, .attention:
            NSBezierPath(ovalIn: NSRect(x: 20 - 3.2, y: 4 - 3.2, width: 6.4, height: 6.4)).fill()
            if state == .syncing {
                // The ring inside the badge, cut out of it (`stroke="#eef1f8"` on the board), so
                // the template keeps it whatever the menu bar's colour.
                context.setBlendMode(.clear)
                let arc = syncArc()
                arc.lineWidth = 1.1
                arc.lineCapStyle = .round
                arc.stroke()
                context.setBlendMode(.normal)
            }
        case .idle, .offline, .paused: break
        }
    }

    private nonisolated static func stroke(_ path: NSBezierPath) {
        path.lineWidth = strokeWidth
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        path.stroke()
    }

    /// `M12 5 21.5 9.5 12 14 2.5 9.5z`, `M6.5 11.6v4.2c1.5 1.5 3.4 2.2 5.5 2.2s4-.7 5.5-2.2v-4.2`
    /// and the tassel `M21.5 9.5v5`.
    nonisolated static func capPaths() -> [NSBezierPath] {
        let board = NSBezierPath()
        board.move(to: NSPoint(x: 12, y: 5))
        board.line(to: NSPoint(x: 21.5, y: 9.5))
        board.line(to: NSPoint(x: 12, y: 14))
        board.line(to: NSPoint(x: 2.5, y: 9.5))
        board.close()
        let crown = NSBezierPath()
        crown.move(to: NSPoint(x: 6.5, y: 11.6))
        crown.line(to: NSPoint(x: 6.5, y: 15.8))
        crown.curve(to: NSPoint(x: 12, y: 18), controlPoint1: NSPoint(x: 8, y: 17.3), controlPoint2: NSPoint(x: 9.9, y: 18))
        crown.curve(to: NSPoint(x: 17.5, y: 15.8), controlPoint1: NSPoint(x: 14.1, y: 18), controlPoint2: NSPoint(x: 16, y: 17.3))
        crown.line(to: NSPoint(x: 17.5, y: 11.6))
        let tassel = NSBezierPath()
        tassel.move(to: NSPoint(x: 21.5, y: 9.5))
        tassel.line(to: NSPoint(x: 21.5, y: 14.5))
        return [board, crown, tassel]
    }

    /// The stroked marks: the offline slash `M3 2.5 21.5 21`, the pause bars `M19 1.5v5M22 1.5v5`.
    nonisolated static func markPaths(_ state: MenuBarIconState) -> [NSBezierPath] {
        switch state {
        case .offline:
            let slash = NSBezierPath()
            slash.move(to: NSPoint(x: 3, y: 2.5))
            slash.line(to: NSPoint(x: 21.5, y: 21))
            return [slash]
        case .paused:
            let bars = NSBezierPath()
            bars.move(to: NSPoint(x: 19, y: 1.5)); bars.line(to: NSPoint(x: 19, y: 6.5))
            bars.move(to: NSPoint(x: 22, y: 1.5)); bars.line(to: NSPoint(x: 22, y: 6.5))
            return [bars]
        case .idle, .syncing, .attention:
            return []
        }
    }

    /// `M21.3 3.2a1.5 1.5 0 1 0 .1 1.6`: most of a 1.5-unit circle around the badge's centre,
    /// open on the right like a refresh arrow.
    nonisolated static func syncArc() -> NSBezierPath {
        let arc = NSBezierPath()
        let centre = NSPoint(x: 20, y: 4)
        let start = atan2(3.2 - 4, 21.3 - 20) * 180 / .pi
        let end = atan2(4.8 - 4, 21.4 - 20) * 180 / .pi
        // Flipped image: angles grow clockwise on screen, so the long way round is counter-clockwise.
        arc.appendArc(withCenter: centre, radius: 1.5, startAngle: start, endAngle: end, clockwise: true)
        return arc
    }
}
