import AppKit

/// The «Tocco» status item icon (`MenuIcon` board and the prototype's menu bar, issue #347): the
/// mortarboard drawn from the board's 24-unit paths as a template image, so macOS tints it for the
/// menu bar's appearance, plus one look per state (`MenuBarIconState`).
///
/// The looks follow the prototype's `.mbt` rules (`app.css`, «icona del Tocco»):
/// - syncing: the cap dims to 30% and a full-strength copy fills it from the bottom, clipped by
///   `inset(calc(75% - p * .542) 0 0 0)`, i.e. from y = 18 (the crown's foot) up to y = 5 (the
///   cap's tip) of the 24-unit grid as `p` goes 0…1 (`fill`). No spinning badge: the prototype
///   dropped it (`.tb-sync{display:none}`);
/// - attention: a filled dot (`.tb-dot`) with a 1.5 px halo cut out of what is behind it, which a
///   template image can only do by clearing pixels (the CSS halo is a white or dark ring);
/// - offline and paused: the cap at 45% (`.mbt.dim .ic`) with the board's slash or pause bars.
///
/// `nonisolated` on purpose: the image's drawing handler runs whenever AppKit renders the status
/// item, from AppKit's own call. Created here, outside any actor, the handler has no isolation
/// to verify, so AppKit never enters main-actor code through it (issues #30, #31).
enum MenuBarIcon {
    /// Fill the actual status bar height with 1 pt of clear space above and below the ink
    /// (#335). Fit the stroked cap, not its padded 24-unit SVG viewBox; keep its aspect ratio.
    nonisolated static let size: NSSize = {
        let height = NSStatusBar.system.thickness
        let scale = inkHeight / (13 + strokeWidth)
        return NSSize(width: ceil((19 + strokeWidth) * scale + 2), height: height)
    }()
    /// The cap's ink height: the tallest neighbouring outline icons measured in the owner's
    /// menu bar are 16–17 pt; the owner chose 13.3 after trying 10.5, 17 and 15 (#335).
    nonisolated static let inkHeight: CGFloat = 13.3
    /// A ~2.2 pt optical stroke in a 22 pt bar, matching neighbouring outline icons without
    /// letting a larger canvas turn the prototype's stroke into an overly heavy glyph.
    nonisolated static let strokeWidth: CGFloat = 1.6
    /// Cap opacity while syncing (`.mbt.syncing .tocw > .ic{opacity:.3}`) and while offline or
    /// paused (`.mbt.dim .ic{opacity:.45}`).
    nonisolated static let syncingCapAlpha: CGFloat = 0.3
    nonisolated static let dimCapAlpha: CGFloat = 0.45
    /// The smallest fill the prototype shows (`syncPct: Math.max(4, …)`).
    nonisolated static let minimumFill: Double = 0.04

    /// The cap's opacity for a state when nothing is animating.
    nonisolated static func restingCapAlpha(for state: MenuBarIconState) -> Double {
        switch state {
        case .syncing: Double(syncingCapAlpha)
        case .offline, .paused: Double(dimCapAlpha)
        case .idle, .attention: 1
        }
    }

    /// Fill (0…1) for a sync fraction: at least `minimumFill`, nil (unknown) shows the minimum.
    nonisolated static func fill(forFraction fraction: Double?) -> Double {
        max(minimumFill, min(1, fraction ?? 0))
    }

    /// The icon for `state`. `capAlpha` and `fill` only matter mid-transition and while syncing;
    /// the defaults are the resting look.
    nonisolated static func image(for state: MenuBarIconState, capAlpha: Double? = nil, fill: Double = 1) -> NSImage {
        let alpha = CGFloat(capAlpha ?? restingCapAlpha(for: state))
        let image = NSImage(size: size, flipped: true) { rect in
            draw(state, in: rect, capAlpha: alpha, fill: fill)
            return true
        }
        image.isTemplate = true
        return image
    }

    /// Draws the board's cap at optical menu bar size, y down as in the SVG. State marks
    /// stay inside the same canvas, including their round stroke caps; no state is rescaled by
    /// AppKit independently, so the fill, dimming and completion pulse keep the same size.
    nonisolated static func draw(_ state: MenuBarIconState, in rect: NSRect, capAlpha: CGFloat? = nil, fill: Double = 1) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        defer { context.restoreGState() }
        let scale = min((rect.width - 2) / (19 + strokeWidth), min(rect.height - 2, inkHeight * rect.height / size.height) / (13 + strokeWidth))
        // Stroked bounds: x 1.7…22.3, y 4.2…18.8. The 13-unit cap height plus its
        // stroke fills the bar minus 2 pt. All state marks (including the halo) fit here too.
        context.translateBy(x: rect.midX - 12 * scale, y: rect.midY - 11.5 * scale)
        context.scaleBy(x: scale, y: scale)
        let alpha = capAlpha ?? CGFloat(restingCapAlpha(for: state))
        NSColor.black.withAlphaComponent(alpha).set()
        for path in capPaths() { stroke(path) }
        if state == .syncing {
            // The full-strength copy, clipped from the crown's foot (y 18) up to the tip (y 5).
            context.saveGState()
            let top = 18 - 13 * CGFloat(max(0, min(1, fill)))
            context.clip(to: CGRect(x: -1, y: top, width: 26, height: 26 - top))
            NSColor.black.set()
            for path in capPaths() { stroke(path) }
            context.restoreGState()
        }
        NSColor.black.set()
        for path in markPaths(state) { stroke(path) }
        if state == .attention {
            // Keep the entire halo within the cap's stroked bounds. Its upper-right position
            // still reads as a badge without forcing every state to shrink to accommodate it.
            context.setBlendMode(.clear)
            NSBezierPath(ovalIn: NSRect(x: 18.5 - 3.6, y: 7.8 - 3.6, width: 7.2, height: 7.2)).fill()
            context.setBlendMode(.normal)
            NSBezierPath(ovalIn: NSRect(x: 18.5 - 2.6, y: 7.8 - 2.6, width: 5.2, height: 5.2)).fill()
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

    /// The board's slash and pause bars, inset into the optical canvas so their strokes
    /// remain whole at the new size. The cap itself keeps the literal board paths.
    nonisolated static func markPaths(_ state: MenuBarIconState) -> [NSBezierPath] {
        switch state {
        case .offline:
            let slash = NSBezierPath()
            slash.move(to: NSPoint(x: 3, y: 5))
            slash.line(to: NSPoint(x: 21.5, y: 18))
            return [slash]
        case .paused:
            let bars = NSBezierPath()
            bars.move(to: NSPoint(x: 19, y: 5)); bars.line(to: NSPoint(x: 19, y: 9.5))
            bars.move(to: NSPoint(x: 21.5, y: 5)); bars.line(to: NSPoint(x: 21.5, y: 9.5))
            return [bars]
        case .idle, .syncing, .attention:
            return []
        }
    }
}

/// Drives the status item's image from icon states pushed by the main actor
/// (`WeBeepAuthenticationController.onMenuBarIconChange`), with the prototype's motion:
/// - the fill rises to each new progress in .32 s on `cubic-bezier(.2,.8,.2,1)` (`.tocfill`
///   `transition: clip-path`);
/// - the cap fades to or from its dimmed opacity in .3 s (`.mbt .ic` `transition: … opacity .3s`);
/// - a finished sync pulses the cap, scale 1 → 1.18 → 1 in .5 s with the spring curve
///   (`@keyframes tocdone`, keyframe 40%).
///
/// Quiet at rest: there is no timer or repeating animation. A transition runs as one short
/// main-actor task that ends itself when every value has reached its target, and the pulse is a
/// single Core Animation animation that composites off the main thread. Frames come from a small
/// cache of template images (the fill is quantised to a quarter of a grid unit, below one device
/// pixel at 2×), so a frame costs a lookup and an `NSImage` assignment, not a redraw.
/// Reduce Motion (the CSS `prefers-reduced-motion` rule drops every animation and transition)
/// jumps straight to the final look and skips the pulse.
///
/// `@MainActor`: only ever called from the main-actor hook and its own task, never from an AppKit
/// callback (AGENTS.md hard rules).
@MainActor
final class MenuBarIconAnimator {
    private weak var button: NSStatusBarButton?
    private var state: MenuBarIconState = .idle
    private var targetFill = 0.0
    /// What is on screen now (and where the running transition started).
    private var shownFill = 0.0, shownAlpha = 1.0
    private var fillFrom = 0.0, alphaFrom = 1.0
    private var fillStart = Date.distantPast, alphaStart = Date.distantPast
    private var targetAlpha = 1.0
    private var driver: Task<Void, Never>?
    private var cache: [Int: NSImage] = [:]

    private static let fillDuration = 0.32, alphaDuration = 0.3, pulseDuration = 0.5
    /// 52 steps over the fill's 13 units: a quarter unit, under one device pixel at 2×.
    private static let fillSteps = 52.0
    private static let alphaSteps = 20.0

    init(button: NSStatusBarButton?) { self.button = button }

    /// Shows `state` with `fill` (0…1, used while syncing). `animated: false` is the first draw.
    func apply(_ state: MenuBarIconState, fill: Double, animated: Bool) {
        let previous = self.state
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        self.state = state
        let oldAlpha = targetAlpha, oldFill = targetFill
        targetAlpha = MenuBarIcon.restingCapAlpha(for: state)
        let newFill = state == .syncing ? fill : 1
        if !animated || reduceMotion {
            driver?.cancel(); driver = nil
            targetFill = newFill; shownFill = newFill; shownAlpha = targetAlpha
            render()
            return
        }
        // The fill starts empty and rises, as the prototype's freshly inserted `.tocfill`.
        if state == .syncing, previous != .syncing { shownFill = 0 }
        let now = Date()
        targetFill = newFill
        if newFill != oldFill || (state == .syncing && previous != .syncing) {
            fillFrom = shownFill; fillStart = now
        }
        if targetAlpha != oldAlpha {
            alphaFrom = shownAlpha; alphaStart = now
        }
        if state == .idle, previous == .syncing { pulse() }
        step()
        startDriverIfNeeded()
    }

    private func startDriverIfNeeded() {
        guard driver == nil, !settled else { return }
        driver = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled, !self.settled {
                try? await Task.sleep(for: .milliseconds(16))
                if Task.isCancelled { return }
                self.step()
            }
            self?.driver = nil
        }
    }

    private var settled: Bool { shownFill == targetFill && shownAlpha == targetAlpha }

    private func step() {
        let now = Date()
        shownFill = Self.eased(from: fillFrom, to: targetFill, since: fillStart, now: now, duration: Self.fillDuration, curve: (0.2, 0.8, 0.2, 1))
        shownAlpha = Self.eased(from: alphaFrom, to: targetAlpha, since: alphaStart, now: now, duration: Self.alphaDuration, curve: (0.25, 0.1, 0.25, 1))
        render()
    }

    private func render() {
        let fillStep = Int((shownFill * Self.fillSteps).rounded())
        let alphaStep = Int((shownAlpha * Self.alphaSteps).rounded())
        let key = (state.hashValue &* 31 &+ fillStep) &* 31 &+ alphaStep
        let image: NSImage
        if let cached = cache[key] { image = cached } else {
            image = MenuBarIcon.image(for: state, capAlpha: Double(alphaStep) / Self.alphaSteps, fill: Double(fillStep) / Self.fillSteps)
            cache[key] = image
        }
        if button?.image !== image { button?.image = image }
    }

    /// `@keyframes tocdone{40%{scale:1.18}}` over .5 s, each segment on the spring curve, about
    /// the button's centre.
    private func pulse() {
        guard let button else { return }
        button.wantsLayer = true
        guard let layer = button.layer else { return }
        let cx = layer.bounds.midX, cy = layer.bounds.midY
        func transform(_ scale: CGFloat) -> NSValue {
            var t = CATransform3DMakeTranslation(cx, cy, 0)
            t = CATransform3DScale(t, scale, scale, 1)
            t = CATransform3DTranslate(t, -cx, -cy, 0)
            return NSValue(caTransform3D: t)
        }
        let animation = CAKeyframeAnimation(keyPath: "transform")
        animation.values = [transform(1), transform(1.18), transform(1)]
        animation.keyTimes = [0, 0.4, 1]
        let spring = CAMediaTimingFunction(controlPoints: 0.34, 1.56, 0.64, 1)
        animation.timingFunctions = [spring, spring]
        animation.duration = Self.pulseDuration
        layer.add(animation, forKey: "tocdone")
    }

    /// `from` → `to` along a CSS cubic-bezier, `0` elapsed meaning not started (the target).
    private static func eased(from: Double, to: Double, since: Date, now: Date, duration: Double, curve: (Double, Double, Double, Double)) -> Double {
        let t = now.timeIntervalSince(since) / duration
        if t >= 1 { return to }
        if t <= 0 { return from }
        return from + (to - from) * bezier(curve, at: t)
    }

    /// y of a CSS cubic-bezier at time fraction `x` (bisection on the x polynomial).
    private static func bezier(_ c: (Double, Double, Double, Double), at x: Double) -> Double {
        func point(_ a: Double, _ b: Double, _ s: Double) -> Double {
            3 * a * s * (1 - s) * (1 - s) + 3 * b * s * s * (1 - s) + s * s * s
        }
        var low = 0.0, high = 1.0
        for _ in 0..<24 {
            let mid = (low + high) / 2
            if point(c.0, c.2, mid) < x { low = mid } else { high = mid }
        }
        return point(c.1, c.3, (low + high) / 2)
    }
}
