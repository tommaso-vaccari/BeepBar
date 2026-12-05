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
    static let titleTracking: CGFloat = -0.22
    static let paragraph: CGFloat = 13
    static let paragraphWidth: CGFloat = 420
    static let paragraphSpacing: CGFloat = 6.5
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
                Text(subtitle).font(.system(size: OnboardingMetrics.footerFont))
                    .foregroundStyle(BeepbarStyle.Tokens.secondary.color)
                    .fixedSize(horizontal: false, vertical: true)
            }.frame(maxWidth: .infinity, alignment: .leading)
            actions
        }
        .padding(.horizontal, ComponentMetrics.choice.horizontal)
        .padding(.vertical, ComponentMetrics.choice.vertical)
        .background(BeepbarStyle.Tokens.surface.color, in: RoundedRectangle(cornerRadius: ComponentMetrics.choice.radius))
        .overlay(RoundedRectangle(cornerRadius: ComponentMetrics.choice.radius)
            .stroke(selected ? BeepbarStyle.Tokens.accent.color : BeepbarStyle.Tokens.hair.color,
                    lineWidth: selected ? OnboardingMetrics.selectedRing : OnboardingMetrics.hairline))
    }
}

/// The board's large folder glyph, with a separate tab rather than an SF Symbol's proportions.
struct ComponentOnboardingFolder: View {
    var body: some View {
        UnevenRoundedRectangle(topLeadingRadius: OnboardingMetrics.folderTopRadius,
                               bottomLeadingRadius: OnboardingMetrics.folderRadius,
                               bottomTrailingRadius: OnboardingMetrics.folderRadius,
                               topTrailingRadius: OnboardingMetrics.folderTopRadius)
            .fill(BeepbarStyle.Tokens.new.color)
            .frame(width: OnboardingMetrics.folderWidth, height: OnboardingMetrics.folderHeight)
            .overlay(alignment: .topLeading) {
                Rectangle().fill(BeepbarStyle.Tokens.new.color)
                    .frame(width: OnboardingMetrics.folderTabWidth, height: OnboardingMetrics.folderTabHeight)
                    .offset(y: OnboardingMetrics.folderTabOffset)
            }
            .padding(.top, OnboardingMetrics.folderTop)
            .accessibilityHidden(true)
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
