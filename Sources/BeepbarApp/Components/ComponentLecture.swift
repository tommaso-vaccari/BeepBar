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
            .componentGlass(LectureMetrics.fullscreenRadius, tint: ComponentTokens.videoBar)
    }
}

#if DEBUG
/// Synthetic slide from the prototype, for fidelity screenshots only. Production always
/// supplies the current video; these equations are never presented as a real recording.
struct ComponentLectureSampleSlide: View {
    var body: some View {
        GeometryReader { proxy in
            VStack(alignment: .leading, spacing: 16) {
                Text(tr("NAML · Lezione 15", "NAML · Lesson 15"))
                    .font(.system(size: 11, weight: .bold)).tracking(0.88)
                    .foregroundStyle(CoursePalette.hues[LectureSample.boardHue].light.color)
                Text("Gradient descent and momentum").font(.system(size: 26, weight: .bold)).tracking(-0.26)
                    .minimumScaleFactor(0.6).lineLimit(1)
                Spacer(minLength: 0)
                HStack(spacing: 20) {
                    Canvas { context, size in
                        let scale = CGAffineTransform(scaleX: size.width / 220, y: size.height / 120)
                        for rect in [CGRect(x: 86, y: 30, width: 126, height: 64), CGRect(x: 102, y: 42, width: 94, height: 40), CGRect(x: 119, y: 52, width: 60, height: 20)] {
                            context.stroke(Path(ellipseIn: rect).applying(scale), with: .color(RGBA(hex: 0xc3c3cf).color), lineWidth: 1)
                        }
                        var zigzag = Path()
                        zigzag.move(to: CGPoint(x: 20, y: 16))
                        for point in [CGPoint(x: 48, y: 110), CGPoint(x: 66, y: 27), CGPoint(x: 91, y: 98), CGPoint(x: 105, y: 40), CGPoint(x: 124, y: 89)] { zigzag.addLine(to: point) }
                        context.stroke(zigzag.applying(scale), with: .color(RGBA(hex: 0xb9b9c5).color), style: StrokeStyle(lineWidth: 1.5, dash: [3, 3]))
                        var path = Path()
                        path.move(to: CGPoint(x: 20, y: 16)); path.addLine(to: CGPoint(x: 52, y: 90)); path.addLine(to: CGPoint(x: 150, y: 70))
                        context.stroke(path.applying(scale), with: .color(CoursePalette.hues[LectureSample.boardHue].light.color), lineWidth: 2.4)
                    }.frame(width: proxy.size.width * 0.36, height: proxy.size.height * 0.3)
                    Text(tr("Con il momentum le oscillazioni lungo le direzioni ripide si smorzano e la discesa accelera lungo la valle.",
                            "With momentum, oscillations along steep directions are damped and descent accelerates along the valley."))
                        .font(.system(size: 13)).foregroundStyle(RGBA(hex: 0x4a4a55).color)
                        .frame(maxWidth: proxy.size.width * 0.46, alignment: .leading)
                }
                Spacer(minLength: 0)
                Text("xₖ₊₁ = xₖ − η ∇f(xₖ) + β (xₖ − xₖ₋₁)").font(.custom("Times New Roman", size: 18).italic())
            }
            .padding(.horizontal, proxy.size.width * 0.09).padding(.top, proxy.size.height * 0.07)
            .padding(.bottom, proxy.size.height * 0.22)
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            .foregroundStyle(RGBA(hex: 0x1d1d24).color)
            .background(LinearGradient(colors: [RGBA(hex: 0xfbfbfd).color, RGBA(hex: 0xeef0f6).color], startPoint: .topLeading, endPoint: .bottomTrailing))
        }
        .accessibilityLabel(tr("Slide dimostrativa: Gradient descent and momentum", "Sample slide: Gradient descent and momentum"))
    }
}
#endif
