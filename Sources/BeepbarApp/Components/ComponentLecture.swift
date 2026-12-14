import SwiftUI
import BeepbarCore

/// Page/chrome dimensions from .lect, .video, .lmeta and .pfull. Kept in the component layer
/// so the page contains no independent paint or geometry recipes (#341).
nonisolated enum LectureMetrics {
    static let sidebar: CGFloat = 336
    static let gap: CGFloat = 12
    static let videoRatio: CGFloat = 16 / 9
    static let videoRadius: CGFloat = 14
    static let title: CGFloat = 17
    static let meta: CGFloat = 12
    static let metaGap: CGFloat = 8
    static let titleGap: CGFloat = 4
    static let fullscreenWidth: CGFloat = 860
    static let fullscreenHeight: CGFloat = 52
    static let fullscreenRadius: CGFloat = 26
    static let fullscreenBottom: CGFloat = 24
    static let fullscreenTop: CGFloat = 56
    static let fullscreenHorizontal: CGFloat = 20
    static let slideTop: CGFloat = 64
    static let slideHorizontal: CGFloat = 240
    static let slideBottom: CGFloat = 112
    static let timePadding: CGFloat = 4
    static let videoBackground = RGBA(hex: 0x0b0b10)
    static let fullscreenBackground = RGBA(hex: 0x06060a)
    static let timeInk = RGBA.white(0.9)
}

/// The .video frame accepts the real player's surface, without creating an AVPlayer or
/// taking ownership of its lifetime. Placeholder/sample content is supplied by the caller.
struct ComponentLectureVideo<Video: View, Controls: View>: View {
    let video: Video
    let controls: Controls
    /// The item is not ready to play yet: a spinner stands on the surface instead of a bare black box.
    var loading = false
    var body: some View {
        video.frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(LectureMetrics.videoBackground.color)
            .overlay { if loading { ComponentLectureLoading() } }
            .overlay(alignment: .bottom) { controls.padding(LectureMetrics.gap) }
            .aspectRatio(LectureMetrics.videoRatio, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: LectureMetrics.videoRadius))
            .hairlineRing(cornerRadius: LectureMetrics.videoRadius)
    }
}

/// Small centred spinner for the video surface while the item loads. Shown by the caller only in the
/// loading state (never for failed or paused), so it carries no state of its own.
struct ComponentLectureLoading: View {
    var body: some View {
        ProgressView().progressViewStyle(.circular).controlSize(.regular)
            .environment(\.colorScheme, .dark)
            .accessibilityLabel(tr("Caricamento…", "Loading…"))
            .accessibilityIdentifier("lecture-loading")
    }
}

/// .vt: tabular player timestamps remain legible over both light slides and dark footage.
struct ComponentPlayerTime: View {
    let text: String
    var body: some View {
        ZStack(alignment: .trailing) {
            Text("0:00:00").hidden().accessibilityHidden(true)
            Text(text)
        }.font(BeepbarStyle.font(LectureMetrics.meta)).monospacedDigit()
            .foregroundStyle(LectureMetrics.timeInk.color)
            .padding(.horizontal, LectureMetrics.timePadding).fixedSize()
    }
}

/// .pfull .vctl: the fullscreen variant shares the same controls and video tint as .vctl.
struct ComponentFullscreenPlayerBar<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        HStack(spacing: ComponentMetrics.player.gap) { content }
            .padding(.horizontal, LectureMetrics.gap).frame(height: LectureMetrics.fullscreenHeight)
            .frame(maxWidth: LectureMetrics.fullscreenWidth)
            .environment(\.componentVideoControls, true).environment(\.colorScheme, .dark)
            .videoBarGlass(LectureMetrics.fullscreenRadius)
    }
}

#if DEBUG
/// Synthetic slide from the prototype, for fidelity screenshots only. Production always
/// supplies the current video; these equations are never presented as a real recording.
/// `compact` is `.video .slide` (inline player: padding 5% 8% 76px, gap 10, h3 22, eq 18, art 38%,
/// caption 12); otherwise the bare `.slide` used by `.pfull` and Quick Look (padding 7% 9%, gap 16,
/// h3 26, eq 22, art 44%, caption 13). Percent paddings are relative to the slide WIDTH, as in CSS.
struct ComponentLectureSampleSlide: View {
    var compact = false
    var body: some View {
        GeometryReader { proxy in
            let w = proxy.size.width
            // CSS percent padding resolves against the CONTAINING BLOCK's width. Inline (.video .slide, inset 0)
            // that is the slide itself; in `.pfull` the slide is inset 240 pt each side of the full-width
            // overlay, so 7%/9% are of the overlay (slide + 480), which is wider than the slide.
            let basis = compact ? w : w + 2 * LectureMetrics.slideHorizontal
            let side = basis * (compact ? 0.08 : 0.09)
            let contentWidth = max(0, w - 2 * side)
            let artWidth = contentWidth * (compact ? 0.38 : 0.44)
            let hue = CoursePalette.hues[LectureSample.boardHue].light.color
            VStack(alignment: .leading, spacing: compact ? 10 : 16) {
                Text(tr("NAML · Lezione 15", "NAML · Lesson 15"))
                    .font(.system(size: 11, weight: .bold)).tracking(0.88)
                    .foregroundStyle(hue)
                Text("Gradient descent and momentum").font(.system(size: compact ? 22 : 26, weight: .bold)).tracking(compact ? -0.22 : -0.26)
                HStack(spacing: 20) {
                    Canvas { context, size in
                        let k = size.width / 220
                        let scale = CGAffineTransform(scaleX: k, y: k)
                        let rotate = CGAffineTransform(translationX: 150, y: 80).rotated(by: -18 * .pi / 180).translatedBy(x: -150, y: -80)
                        for (rx, ry) in [(66.0, 26.0), (46.0, 17.0), (26.0, 9.0)] {
                            let ellipse = Path(ellipseIn: CGRect(x: 150 - rx, y: 80 - ry, width: 2 * rx, height: 2 * ry))
                            context.stroke(ellipse.applying(rotate).applying(scale), with: .color(RGBA(hex: 0xc9c9d6).color), lineWidth: 1 * k)
                        }
                        func line(_ points: [(CGFloat, CGFloat)]) -> Path {
                            var path = Path()
                            path.move(to: CGPoint(x: points[0].0, y: points[0].1))
                            for point in points.dropFirst() { path.addLine(to: CGPoint(x: point.0, y: point.1)) }
                            return path.applying(scale)
                        }
                        context.stroke(line([(30, 40), (58, 118), (74, 52), (98, 104), (112, 66), (128, 92), (140, 76), (150, 80)]),
                                       with: .color(RGBA(hex: 0xb9b9c6).color), style: StrokeStyle(lineWidth: 1.6 * k, dash: [3 * k, 3 * k]))
                        context.stroke(line([(30, 40), (62, 96), (96, 86), (124, 82), (142, 80), (150, 80)]),
                                       with: .color(hue), style: StrokeStyle(lineWidth: 2.4 * k, lineCap: .round, lineJoin: .round))
                        context.fill(Path(ellipseIn: CGRect(x: (150 - 3.5) * k, y: (80 - 3.5) * k, width: 7 * k, height: 7 * k)), with: .color(hue))
                    }.frame(width: artWidth, height: artWidth * 150 / 220)
                    Text(tr("Con il momentum le oscillazioni lungo le direzioni ripide si smorzano e la discesa accelera lungo la valle.",
                            "With momentum, oscillations along steep directions are damped and descent accelerates along the valley."))
                        .font(.system(size: compact ? 12 : 13)).foregroundStyle(RGBA(hex: 0x4a4a55).color)
                        .frame(maxWidth: contentWidth * 0.46, alignment: .leading)
                }
                Text("xₖ₊₁ = xₖ − η ∇f(xₖ) + β (xₖ − xₖ₋₁)").font(.custom("Times New Roman", size: compact ? 18 : 22).italic())
            }
            .padding(.horizontal, side).padding(.top, basis * (compact ? 0.05 : 0.07))
            .padding(.bottom, compact ? 76 : basis * 0.07)
            .frame(width: w, height: proxy.size.height, alignment: .leading)
            .foregroundStyle(RGBA(hex: 0x1d1d24).color)
            .background(LinearGradient(colors: [RGBA(hex: 0xfbfbfd).color, RGBA(hex: 0xeef0f6).color], startPoint: UnitPoint(x: 0.28, y: 0), endPoint: UnitPoint(x: 0.72, y: 1)))
        }
        .accessibilityLabel(tr("Slide dimostrativa: Gradient descent and momentum", "Sample slide: Gradient descent and momentum"))
    }
}
#endif
