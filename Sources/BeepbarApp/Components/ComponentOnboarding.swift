import BeepbarCore
import SwiftUI

/// Page recipe from .obw/.obb/.obf. Metrics live beside their component and are CSS-tested.
nonisolated enum OnboardingMetrics {
    static let width: CGFloat = 640
    static let height: CGFloat = 560
    static let radius: CGFloat = 18
    static let top: CGFloat = 48
    static let horizontal: CGFloat = 56
    static let gap: CGFloat = 14
    static let chooserGap: CGFloat = 8
    static let title: CGFloat = 22
    /// The board is Chrome text: it draws the system font without SwiftUI's size-dependent optical
    /// tracking, so the same `letter-spacing` leaves SwiftUI's heading ~5% narrower. Tracking and the
    /// nudges below were fitted against the 7 Dec boards (title width, glyph rows at 2x).
    /// `.obb h1` letter-spacing (-.01em) and what SwiftUI needs to draw the same width.
    static let titleLetterSpacing: CGFloat = -0.22
    static let titleTracking: CGFloat = titleLetterSpacing + 0.5
    static let paragraphTracking: CGFloat = 0.08
    /// Chrome centres glyphs ~1.5-2 pt higher in the same CSS line box than SwiftUI does.
    static let titleNudge: CGFloat = -1.75
    static let paragraphNudge: CGFloat = -1.5
    static let choiceTitleNudge: CGFloat = -1.5
    static let paragraph: CGFloat = 13
    static let paragraphWidth: CGFloat = 420
    /// `.obb p` line-height; applied with `cssLineHeight`, not as extra `lineSpacing` on top of
    /// the font's own height (that made each line 22.5 pt instead of the board's 19.5).
    static let paragraphLineHeight: CGFloat = 1.5
    static let footerVertical: CGFloat = 16
    static let footerHorizontal: CGFloat = 20
    static let footerFont: CGFloat = 12
    static let hairline: CGFloat = 0.5
    static let folderWidth: CGFloat = 72
    static let folderHeight: CGFloat = 56
    static let folderTop: CGFloat = 12
    static let folderRadius: CGFloat = 12
    static let folderTopRadius: CGFloat = 8
    static let folderTabWidth: CGFloat = 9
    static let folderTabHeight: CGFloat = 5
    static let folderTabOffset: CGFloat = -3
    static let statusSize: CGFloat = 24
    /// `.hi .ic`: the white glyph inside the account rows' 24 pt status disc.
    static let statusGlyph: CGFloat = 10
    /// The step 2 hero's `--c` (`#0a7aff`) and the folder row's (`#8e8e93`), before `.fold`'s mix.
    static let heroFolderBase = RGBA(hex: 0x0a7aff)
    static let rowFolderBase = RGBA(hex: 0x8e8e93)
    static let choiceTextGap: CGFloat = 2
    static let selectedRing: CGFloat = 2
}

/// The onboarding content frame. The body scrolls at large text sizes, keeping actions reachable.
/// The background is static: onboarding adds no timer, task, account lookup or filesystem work.
struct ComponentOnboardingFrame<Content: View, Footer: View>: View {
    @ViewBuilder var content: Content
    @ViewBuilder var footer: Footer
    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: OnboardingMetrics.gap) { content }
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, OnboardingMetrics.horizontal)
                    .padding(.top, OnboardingMetrics.top)
                    .padding(.bottom, OnboardingMetrics.gap)
            }
            footer
                .font(.system(size: OnboardingMetrics.footerFont))
                .padding(.horizontal, OnboardingMetrics.footerHorizontal)
                .padding(.vertical, OnboardingMetrics.footerVertical)
                .overlay(alignment: .top) {
                    Rectangle().fill(BeepbarStyle.Tokens.hair.color).frame(height: OnboardingMetrics.hairline)
                }
        }
        .foregroundStyle(BeepbarStyle.Tokens.label.color)
        .frame(maxWidth: OnboardingMetrics.width, maxHeight: OnboardingMetrics.height)
        .background { ComponentOnboardingBackdrop() }
        .clipShape(RoundedRectangle(cornerRadius: OnboardingMetrics.radius))
    }
}

/// A non-interactive .choice with an explicit trailing action (folder and account rows).
/// Keeping it separate from ComponentChoice avoids nesting a button inside a button.
struct ComponentOnboardingRow<Icon: View, Actions: View>: View {
    let title: String
    let subtitle: String
    var selected = false
    @ViewBuilder var icon: Icon
    @ViewBuilder var actions: Actions
    var body: some View {
        HStack(spacing: ComponentMetrics.choice.gap) {
            icon
            VStack(alignment: .leading, spacing: OnboardingMetrics.choiceTextGap) {
                Text(title).font(.system(size: BeepbarStyle.TypeSize.body, weight: .semibold))
                    .lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                    .cssLineHeight(size: BeepbarStyle.TypeSize.body)
                    .offset(y: OnboardingMetrics.choiceTitleNudge)
                Text(subtitle).font(.system(size: OnboardingMetrics.footerFont))
                    .foregroundStyle(BeepbarStyle.Tokens.secondary.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .cssLineHeight(size: OnboardingMetrics.footerFont)
            }.frame(maxWidth: .infinity, alignment: .leading)
            actions
        }
        .padding(.horizontal, ComponentMetrics.choice.horizontal)
        .padding(.vertical, ComponentMetrics.choice.vertical)
        .background(BeepbarStyle.Tokens.surface.color, in: RoundedRectangle(cornerRadius: ComponentMetrics.choice.radius))
        .overlay(ComponentChoiceRing(selected: selected))
        .motionAnimation(BeepbarStyle.Motion.radio, value: selected)
    }
}

/// `.choice`'s `box-shadow: 0 0 0 .5px var(--hair)` / `0 0 0 2px var(--accent)`: a ring drawn OUTSIDE
/// the card's box. A plain `stroke` is centred on the edge and put half of it inside, which made the
/// selected card read 2 pt smaller than the board's.
struct ComponentChoiceRing: View {
    let selected: Bool
    var body: some View {
        let width = selected ? OnboardingMetrics.selectedRing : OnboardingMetrics.hairline
        RoundedRectangle(cornerRadius: ComponentMetrics.choice.radius + width / 2)
            .stroke(selected ? BeepbarStyle.Tokens.accent.color : BeepbarStyle.Tokens.hair.color, lineWidth: width)
            .padding(-width / 2)
            .allowsHitTesting(false)
    }
}

/// The board's large folder glyph (`.fold` at 72 × 56 with `--c: #0a7aff`): the same
/// `color-mix` as every `.fold` (70% with white, 75% with black in dark) and its 9 × 5 tab with
/// 2 pt top corners, 3 pt above the body.
struct ComponentOnboardingFolder: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let tint = OnboardingMetrics.heroFolderBase.mixed(scheme == .dark ? 0.75 : 0.7, with: scheme == .dark ? .black(1) : .white(1)).color
        UnevenRoundedRectangle(topLeadingRadius: OnboardingMetrics.folderTopRadius,
                               bottomLeadingRadius: OnboardingMetrics.folderRadius,
                               bottomTrailingRadius: OnboardingMetrics.folderRadius,
                               topTrailingRadius: OnboardingMetrics.folderTopRadius)
            .fill(tint)
            .frame(width: OnboardingMetrics.folderWidth, height: OnboardingMetrics.folderHeight)
            .overlay(alignment: .topLeading) {
                UnevenRoundedRectangle(topLeadingRadius: 2, topTrailingRadius: 2).fill(tint)
                    .frame(width: OnboardingMetrics.folderTabWidth, height: OnboardingMetrics.folderTabHeight)
                    .offset(y: OnboardingMetrics.folderTabOffset)
            }
            .padding(.top, OnboardingMetrics.folderTop)
            .accessibilityHidden(true)
    }
}

/// `.hi` at 24 pt in the account step: a filled disc (`--ok` connected, `--ter` otherwise) with
/// the board's 10 pt white glyph, a check (`M6.2 12.9 10 16.7 17.9 8`, stroke 2.8) or the play
/// circle (`r 8.5` ring plus `M10 8.5v7l5.5-3.5z`). SF Symbols' filled circles drew a 24 pt glyph.
struct OnboardingStatusDisc: View {
    let connected: Bool
    var body: some View {
        let g = OnboardingMetrics.statusGlyph
        Circle().fill((connected ? BeepbarStyle.Tokens.ok : BeepbarStyle.Tokens.tertiary).color)
            .frame(width: OnboardingMetrics.statusSize, height: OnboardingMetrics.statusSize)
            .overlay {
                if connected {
                    OnboardingGlyph.Check().stroke(.white, style: StrokeStyle(lineWidth: 2.8 * g / 24, lineCap: .round, lineJoin: .round))
                        .frame(width: g, height: g)
                } else {
                    ZStack {
                        OnboardingGlyph.Ring().stroke(.white, lineWidth: 1.8 * g / 24)
                        OnboardingGlyph.Play().fill(.white)
                    }.frame(width: g, height: g)
                }
            }
            .accessibilityHidden(true)
    }
}

/// The account step's SVG glyphs, in their 24-unit box scaled to the frame.
enum OnboardingGlyph {
    private static func point(_ x: CGFloat, _ y: CGFloat, _ rect: CGRect) -> CGPoint {
        let k = min(rect.width, rect.height) / 24
        return CGPoint(x: rect.minX + x * k, y: rect.minY + y * k)
    }
    struct Check: Shape {
        func path(in rect: CGRect) -> Path {
            var path = Path()
            path.move(to: point(6.2, 12.9, rect)); path.addLine(to: point(10, 16.7, rect)); path.addLine(to: point(17.9, 8, rect))
            return path
        }
    }
    struct Ring: Shape {
        func path(in rect: CGRect) -> Path {
            let k = min(rect.width, rect.height) / 24
            return Path(ellipseIn: CGRect(x: rect.minX + 3.5 * k, y: rect.minY + 3.5 * k, width: 17 * k, height: 17 * k))
        }
    }
    struct Play: Shape {
        func path(in rect: CGRect) -> Path {
            var path = Path()
            path.move(to: point(10, 8.5, rect)); path.addLine(to: point(10, 15.5, rect)); path.addLine(to: point(15.5, 12, rect)); path.closeSubpath()
            return path
        }
    }
}

/// Static onboarding aura (.obw .aura), using the design's four light/dark token pairs.
/// No display link is needed for a setup page; native controls remain responsive at rest.
private struct ComponentOnboardingBackdrop: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                BeepbarStyle.Tokens.window.color
                ForEach(0..<OnboardingPaint.aura.count, id: \.self) { index in
                    let origin = OnboardingPaint.origin(index, in: proxy.size)
                    Ellipse().fill(OnboardingPaint.aura[index].color)
                        .frame(width: OnboardingPaint.blobWidth, height: OnboardingPaint.blobHeight)
                        .offset(x: origin.x, y: origin.y)
                        .blur(radius: OnboardingPaint.blur)
                        .opacity(scheme == .dark ? OnboardingPaint.darkOpacity : OnboardingPaint.lightOpacity)
                }
            }
        }.accessibilityHidden(true).allowsHitTesting(false)
    }
}

/// CSS tokens scoped to the onboarding aura; parity checks cover both appearances.
nonisolated enum OnboardingPaint {
    static let aura: [ColorToken] = [
        ColorToken(light: RGBA(hex: 0xffcdb2), dark: RGBA(hex: 0x6a2c70)),
        ColorToken(light: RGBA(hex: 0xc8b6ff), dark: RGBA(hex: 0x28407f)),
        ColorToken(light: RGBA(hex: 0xa8d1ff), dark: RGBA(hex: 0x3b2468)),
        ColorToken(light: RGBA(hex: 0xb5ead7), dark: RGBA(hex: 0x0f5552))
    ]
    static let blobWidth: CGFloat = 420
    static let blobHeight: CGFloat = 380
    static let blur: CGFloat = 70
    static let lightOpacity = 0.78
    static let darkOpacity = 0.55
    /// .obw overrides only the third blob's left/bottom; the other edges inherit .aura.
    static func origin(_ index: Int, in size: CGSize) -> CGPoint {
        switch index {
        case 0: CGPoint(x: -160, y: -200)
        case 1: CGPoint(x: size.width + 180 - blobWidth, y: -140)
        case 2: CGPoint(x: size.width * 0.12, y: size.height + 220 - blobHeight)
        default: CGPoint(x: size.width * 0.94 - blobWidth, y: size.height + 160 - blobHeight)
        }
    }
}
