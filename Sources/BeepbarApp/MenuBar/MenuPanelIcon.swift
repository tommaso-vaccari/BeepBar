import AppKit

/// Draws the icon as a vector template image. Every number comes from
/// docs/new-ui/design/assets/menubar-icon/*.svg (24×18 pt canvas, y grows downwards).
enum MenuBarIcon {
    /// Owner exception to the mockup (#335): cap ink stays 13.3 pt instead of 11.1 pt.
    /// Scale the geometry and 1.35 pt stroke uniformly; a fixed canvas contains the
    /// exterior badge and 1.18× pop, independent of status-bar/notch height.
    nonisolated static let inkHeight: CGFloat = 13.3
    private nonisolated static let scale = inkHeight / 11.1
    nonisolated static let size = NSSize(width: ceil(24 * scale + 2), height: 22)

    /// Preserve the reference corner angle while retaining a 1.5 pt ink-to-ink gap (#335).
    /// Both badges have outer radius 2.5 in the reference; the cap corner adds 0.675 stroke.
    private nonisolated static var badgeCenter: NSPoint {
        let dx: CGFloat = 2.375, dy: CGFloat = -4.025
        let distance = hypot(dx, dy)
        let ratio = (3.175 + 1.5 / scale) / distance
        return NSPoint(x: 19.125 + dx * ratio, y: 7.525 + dy * ratio)
    }

    /// The cap, drawn in its 24-unit design grid and placed with translate(3, 0.4) · scale(0.75).
    private nonisolated static func makeCap() -> NSBezierPath {
        let p = NSBezierPath()
        // Board (diamond)
        p.move(to: NSPoint(x: 12, y: 5)); p.line(to: NSPoint(x: 21.5, y: 9.5))
        p.line(to: NSPoint(x: 12, y: 14)); p.line(to: NSPoint(x: 2.5, y: 9.5)); p.close()
        // Skull cap
        p.move(to: NSPoint(x: 6.5, y: 11.6)); p.line(to: NSPoint(x: 6.5, y: 15.8))
        p.curve(to: NSPoint(x: 12, y: 18), controlPoint1: NSPoint(x: 8, y: 17.3), controlPoint2: NSPoint(x: 9.9, y: 18))
        p.curve(to: NSPoint(x: 17.5, y: 15.8), controlPoint1: NSPoint(x: 14.1, y: 18), controlPoint2: NSPoint(x: 16, y: 17.3))
        p.line(to: NSPoint(x: 17.5, y: 11.6))
        // Tassel
        p.move(to: NSPoint(x: 21.5, y: 9.5)); p.line(to: NSPoint(x: 21.5, y: 14.5))
        // x' = 0.75·x + 3, y' = 0.75·y + 0.4 (written out to avoid any doubt about concatenation order)
        p.transform(using: AffineTransform(m11: 0.75, m12: 0, m21: 0, m22: 0.75, tX: 3, tY: 0.4))
        p.lineWidth = 1.35              // 1.8 in the grid × 0.75
        p.lineCapStyle = .round
        p.lineJoinStyle = .round
        return p
    }

    /// Vertical extent of the cap including the stroke, used by the fill.
    nonisolated static let fillTop: CGFloat = 3.475, fillBottom: CGFloat = 14.575

    /// - fill: 0...1, only for `.syncing` (pass the animated value, not the raw progress).
    /// - pop: scale of the cap around the image center; 1 except during the end-of-sync pop.
    nonisolated static func image(for state: MenuBarIconState, fill: CGFloat = 0, pop: CGFloat = 1) -> NSImage {
        let image = NSImage(size: size, flipped: true) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let cap = makeCap() // Each drawing owns its mutable AppKit path; no actor crossing.
            let ink = NSColor.black                      // template: only alpha matters

            ctx.saveGState()
            defer { ctx.restoreGState() }
            ctx.translateBy(x: (size.width - 24 * scale) / 2, y: (size.height - 18 * scale) / 2)
            ctx.scaleBy(x: scale, y: scale)
            ctx.saveGState()
            if pop != 1 {
                ctx.translateBy(x: 12, y: 9); ctx.scaleBy(x: pop, y: pop); ctx.translateBy(x: -12, y: -9)
            }
            switch state {
            case .syncing, .cancelling:
                ink.withAlphaComponent(0.3).setStroke(); cap.stroke()
                let top = fillBottom - (fillBottom - fillTop) * max(0, min(1, fill))
                ctx.saveGState()
                ctx.clip(to: CGRect(x: 0, y: top, width: 24, height: 18 - top))
                ink.setStroke(); cap.stroke()
                ctx.restoreGState()
            case .dimmed:
                ink.withAlphaComponent(0.4).setStroke(); cap.stroke()
            case .idle, .needsYou, .retrying:
                ink.setStroke(); cap.stroke()
            }
            ctx.restoreGState()

            // Badge: outside the cap, never on it (1.5 pt clear gap from the board's corner).
            switch state {
            case .needsYou:
                ink.setFill(); NSBezierPath(ovalIn: NSRect(x: badgeCenter.x - 2.5, y: badgeCenter.y - 2.5, width: 5, height: 5)).fill()
            case .retrying:
                let ring = NSBezierPath(ovalIn: NSRect(x: badgeCenter.x - 2, y: badgeCenter.y - 2, width: 4, height: 4))
                ring.lineWidth = 1; ink.setStroke(); ring.stroke()
            case .idle, .syncing, .cancelling, .dimmed: break
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = state.accessibilityText
        return image
    }
}

/// Owns the status item's image. Main actor only; fed from the main actor
/// (via `onMenuBarIconChange`), never from an AppKit callback.
@MainActor final class MenuBarIconAnimator {
    private weak var button: NSStatusBarButton?
    private var state: MenuBarIconState = .idle
    private var shownFill: CGFloat = 0
    /// While the last bit of fill completes after the sync ended, keep drawing the fill.
    private var drawAs: MenuBarIconState?
    private var animation: Task<Void, Never>?

    init(button: NSStatusBarButton?) {
        self.button = button
        button?.imagePosition = .imageOnly
        render(fill: 0)
    }

    /// The study timer's sentence (#951), after the icon's own in the tooltip and the VoiceOver label.
    var timerDescription: String? {
        didSet { if timerDescription != oldValue { describe() } }
    }

    private func describe() {
        let text = [state.accessibilityText, timerDescription].compactMap { $0 }.joined(separator: "\n")
        button?.toolTip = text
        button?.setAccessibilityLabel(text)
    }

    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// Success is carried separately: returning to ready/starting after an abort must never pop.
    func update(_ new: MenuBarIconState, successfulCompletion: Bool = false, animated: Bool = true) {
        let old = state
        state = new
        describe()

        guard animated, !reduceMotion else {
            stop(); drawAs = nil
            if case .syncing(let p) = new { shownFill = target(p) } else { shownFill = 0 }
            render(fill: shownFill)
            return
        }
        // A ready snapshot can arrive before the cancellation drain ends. Keep that drain;
        // problems or another run still interrupt it immediately.
        if old == .cancelling, new == .idle, animation != nil { return }
        drawAs = nil
        switch new {
        case .syncing(let p):
            if case .syncing = old {} else { shownFill = 0 }
            animateFill(to: target(p))
        case .cancelling:
            drawAs = .cancelling
            animateFill(to: 0) { [weak self] in
                self?.drawAs = .idle
                self?.render(fill: 0)
            }
        case .idle:
            if case .syncing = old, successfulCompletion {
                drawAs = .syncing(progress: 1)
                animateFill(to: 1) { [weak self] in self?.drawAs = nil; self?.pop() }
            } else {
                stop(); shownFill = 0; render(fill: 0)
            }
        case .needsYou, .retrying, .dimmed:
            stop(); shownFill = 0; render(fill: 0)
        }
    }

    /// Before the total is known show a 4% sliver, so the user sees that something started.
    private func target(_ p: Double?) -> CGFloat { p.map { max(0, min(1, CGFloat($0))) } ?? 0.04 }

    private func render(fill: CGFloat, pop: CGFloat = 1) {
        button?.image = MenuBarIcon.image(for: drawAs ?? state, fill: fill, pop: pop)
    }

    private func animateFill(to goal: CGFloat, then done: (@MainActor @Sendable () -> Void)? = nil) {
        stop()
        guard !reduceMotion, shownFill != goal else { shownFill = goal; render(fill: goal); done?(); return }
        let from = shownFill, start = Date(), duration = BeepbarStyle.Motion.iconFillDuration
        animation = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(33))
                guard !Task.isCancelled, let self else { return }
                let k = self.reduceMotion ? 1 : min(1, Date().timeIntervalSince(start) / duration)
                self.shownFill = from + (goal - from) * CGFloat(BeepbarStyle.Motion.Curve.ease.value(k))
                self.render(fill: self.shownFill)
                if k >= 1 { self.stop(); done?() }
            }
        }
    }

    /// End of sync: the full cap pops to 1.18× at 40% of 0.5 s, then settles (spring-like).
    private func pop() {
        stop()
        shownFill = 0
        guard !reduceMotion else { render(fill: 0); return }
        let start = Date(), duration = BeepbarStyle.Motion.iconPopDuration
        animation = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(33))
                guard !Task.isCancelled, let self else { return }
                let k = self.reduceMotion ? 1 : min(1, Date().timeIntervalSince(start) / duration)
                let s = BeepbarStyle.Motion.keyframes(k, BeepbarStyle.Motion.Frames.iconPop, curve: .spring)
                self.render(fill: 0, pop: CGFloat(s))
                if k >= 1 { self.stop(); self.render(fill: 0) }
            }
        }
    }

    private func stop() { animation?.cancel(); animation = nil }

}
