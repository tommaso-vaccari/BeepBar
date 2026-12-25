import AppKit
import SwiftUI

/// The aura's blobs as Core Animation layers, so that the render server moves them and the app
/// does nothing between changes.
///
/// Do not go back to a SwiftUI `TimelineView` (or any per-frame view update) here: each step
/// re-ran the SwiftUI graph and a layout pass of the whole window. Measured on an M5 with the
/// window in front and nothing happening: 6.6 % of a core, 17 % GPU and WindowServer at 7.6 %,
/// against 0.02 %, 0 % and 1.6 % with the blobs held still (`ShellAuraTests` checks that the drift
/// is an animation the layers carry, not updates from the app).
///
/// Each blob is a picture of its blurred ellipse, drawn once, then only moved and scaled. The
/// drift is a discrete keyframe animation at `ShellAura.framesPerSecond`, sampled from
/// `ShellAura.drift`, so path, easing, phase and step are those of the design.
///
/// No AppKit callback here reads main-actor state: the two overrides are `nonisolated` constants
/// (#30, #241). Everything comes in from SwiftUI through `apply`.
final class ShellAuraLayersView: NSView {
    static let driftKey = "beepbar.aura.drift"
    static let scaleKey = "beepbar.aura.scale"
    static let fadeKey = "beepbar.aura.colour"

    enum Motion: Equatable {
        /// Moving, in phase with the drift's clock (`ShellAura.elapsed`).
        case drifting
        /// Still, at the pose of this second of the clock.
        case held(at: Double)
    }

    struct Picture: Equatable {
        /// Size of the window the blobs are placed in.
        var window: CGSize
        /// Where this view's top-left corner sits in that window.
        var origin: CGPoint
        /// The four colours, resolved for the appearance.
        var colours: [RGBA]
        var opacity: Double
        /// Blur radius of each ellipse.
        var blur: CGFloat
        /// A Gaussian blur of the window's edges, for the copy seen through the sidebar panel: there
        /// the whole picture is blurred, so the aura also fades out towards the window's edges.
        var edgeBlur: CGFloat
        var motion: Motion
        /// The course hue behind `colours`; a change of hue cross-fades, any other change is at once.
        var hue: CourseHue?
        var fades: Bool

        /// Whether every number can become layer geometry: finite, and no size negative (the
        /// origin may be: the view can start outside the window). Core Animation answers a NaN
        /// or infinite position or bounds with an Objective-C exception (CALayerInvalidGeometry),
        /// the kind of crash suspected behind #30 and #241 (#793).
        var isDrawable: Bool {
            let sizes = [window.width, window.height, blur, edgeBlur, CGFloat(opacity)]
            var numbers = sizes + [origin.x, origin.y]
            if case .held(let time) = motion { numbers.append(CGFloat(time)) }
            return numbers.allSatisfy(\.isFinite) && sizes.allSatisfy { $0 >= 0 } && colours.count == ShellAura.blobs.count
        }
    }

    /// The four blob layers, in `ShellAura.blobs` order.
    let blobLayers: [CALayer] = ShellAura.blobs.map { _ in CALayer() }
    private(set) var picture: Picture?

    var isDrifting: Bool {
        blobLayers.allSatisfy { $0.animation(forKey: Self.driftKey) != nil && $0.animation(forKey: Self.scaleKey) != nil }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        blobLayers.forEach { layer?.addSublayer($0) }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    /// Top-left origin, as the SwiftUI layout the frames come from.
    nonisolated override var isFlipped: Bool { true }
    /// Decoration only: clicks go through.
    nonisolated override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// `now` is on the drift's clock. A picture that is not drawable is ignored, and the last
    /// good one stays.
    func apply(_ new: Picture, now: Double = ShellAura.elapsed()) {
        guard new.isDrawable else { return }
        let old = picture
        picture = new
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let recolours = old?.colours != new.colours || old?.blur != new.blur
        for (index, blob) in ShellAura.blobs.enumerated() {
            let layer = blobLayers[index]
            let frame = blob.frame(in: new.window)
            let pad = new.blur * 2
            layer.bounds = CGRect(x: 0, y: 0, width: frame.width + pad * 2, height: frame.height + pad * 2)
            layer.opacity = Float(new.opacity)
            if recolours {
                let previous = layer.contents
                layer.contents = ShellAuraImages.blob(size: blob.size, colour: new.colours[index], blur: new.blur)
                // `.aura { transition: --a1 .6s, --a2 .6s }`, only for a change of course hue.
                if new.fades, let old, old.hue != new.hue, old.colours[index] != new.colours[index], let previous {
                    let fade = CABasicAnimation(keyPath: "contents")
                    fade.fromValue = previous
                    fade.duration = ShellAura.colourTransition
                    fade.timingFunction = BeepbarStyle.Motion.Curve.css.mediaTimingFunction
                    layer.add(fade, forKey: Self.fadeKey)
                }
            }

            let centre = CGPoint(x: frame.midX - new.origin.x, y: frame.midY - new.origin.y)
            switch new.motion {
            case .held(let time):
                layer.removeAnimation(forKey: Self.driftKey)
                layer.removeAnimation(forKey: Self.scaleKey)
                let drift = ShellAura.drift(blob, at: time)
                layer.position = CGPoint(x: centre.x + drift.offset.width, y: centre.y + drift.offset.height)
                layer.setAffineTransform(CGAffineTransform(scaleX: drift.scale, y: drift.scale))
            case .drifting:
                // The drift is added to the resting position, so a resize moves the blobs without
                // restarting it.
                layer.position = centre
                layer.setAffineTransform(.identity)
                if layer.animation(forKey: Self.driftKey) == nil || layer.animation(forKey: Self.scaleKey) == nil {
                    addDrift(blob, to: layer, elapsed: now)
                }
            }
        }
        applyEdges(new)
    }

    private func addDrift(_ blob: ShellAura.Blob, to layer: CALayer, elapsed: Double) {
        // `alternate`: forwards then backwards, so the animation is two durations long.
        let period = blob.duration * 2
        let steps = Int((period * ShellAura.framesPerSecond).rounded())
        let samples = (0..<steps).map { ShellAura.drift(blob, at: blob.delay + Double($0) / ShellAura.framesPerSecond) }
        let keyTimes = (0...steps).map { NSNumber(value: Double($0) / Double(steps)) }
        // A negative delay starts the blob part way round; `drift` takes the same delay.
        var phase = (elapsed - blob.delay).truncatingRemainder(dividingBy: period)
        if phase < 0 { phase += period }
        func animation(_ keyPath: String, _ values: [Any]) -> CAKeyframeAnimation {
            let animation = CAKeyframeAnimation(keyPath: keyPath)
            animation.values = values
            animation.keyTimes = keyTimes
            animation.calculationMode = .discrete
            animation.duration = period
            animation.timeOffset = phase
            animation.repeatCount = .infinity
            animation.isRemovedOnCompletion = false
            return animation
        }
        let drift = animation("position", samples.map { NSValue(point: NSPoint(x: $0.offset.width, y: $0.offset.height)) })
        drift.isAdditive = true
        layer.add(drift, forKey: Self.driftKey)
        layer.add(animation("transform.scale", samples.map { NSNumber(value: Double($0.scale)) }), forKey: Self.scaleKey)
    }

    private func applyEdges(_ picture: Picture) {
        guard picture.edgeBlur > 0 else {
            layer?.mask = nil
            return
        }
        let mask = layer?.mask ?? CALayer()
        let pad = picture.edgeBlur * 3
        let (image, centre) = ShellAuraImages.edges(blur: picture.edgeBlur)
        mask.contents = image
        mask.contentsScale = ShellAuraImages.scale
        mask.contentsCenter = centre
        mask.frame = CGRect(x: -picture.origin.x - pad, y: -picture.origin.y - pad,
                            width: picture.window.width + pad * 2, height: picture.window.height + pad * 2)
        layer?.mask = mask
    }
}

/// The two kinds of picture the aura is made of, drawn once each. The blur is so wide that half a
/// pixel per point is indistinguishable, and costs a quarter of the memory.
@MainActor enum ShellAuraImages {
    static let scale: CGFloat = 0.5

    private static let cache: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        // Four blobs, two copies, a few course colours.
        cache.countLimit = 24
        return cache
    }()

    /// A blurred ellipse of `size`, with `2 × blur` of room on every side.
    static func blob(size: CGSize, colour: RGBA, blur: CGFloat) -> CGImage? {
        image(key: "\(size.width)x\(size.height) \(colour.red) \(colour.green) \(colour.blue) \(colour.alpha) \(blur)") {
            Ellipse().fill(colour.color).frame(width: size.width, height: size.height).padding(blur * 2).blur(radius: blur)
        }
    }

    /// A blurred rectangle to stretch over the window plus `3 × blur` around it, and the part of
    /// it that stretches.
    static func edges(blur: CGFloat) -> (CGImage?, CGRect) {
        let pad = blur * 3, middle: CGFloat = 2, side = pad * 2
        let total = side * 2 + middle
        let image = image(key: "edges \(blur)") {
            Rectangle().fill(.black).frame(width: total - pad * 2, height: total - pad * 2).padding(pad).blur(radius: blur)
        }
        return (image, CGRect(x: side / total, y: side / total, width: middle / total, height: middle / total))
    }

    private static func image(key: String, _ view: () -> some View) -> CGImage? {
        if let cached = cache.object(forKey: key as NSString) { return cached }
        let renderer = ImageRenderer(content: view())
        renderer.scale = scale
        guard let image = renderer.cgImage else { return nil }
        cache.setObject(image, forKey: key as NSString)
        return image
    }
}

/// `ShellAuraLayersView` in SwiftUI.
struct ShellAuraDrawing: NSViewRepresentable {
    let picture: ShellAuraLayersView.Picture

    func makeNSView(context: Context) -> ShellAuraLayersView { ShellAuraLayersView(frame: .zero) }
    func updateNSView(_ view: ShellAuraLayersView, context: Context) {
        if view.picture != picture { view.apply(picture) }
    }
}
