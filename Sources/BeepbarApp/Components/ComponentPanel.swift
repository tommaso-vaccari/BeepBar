import SwiftUI

/// The menu bar panel's own measures from app.css (wave 4, issue #347). Kept apart from
/// `ComponentMetrics` so the panel slice adds no line to a file other slices edit;
/// `ComponentCSSParityTests.panelDimensionsFollowCSS` reads every value back from the CSS.
nonisolated enum PanelMetrics {
    /// `.pnl`: the glass panel.
    static let panel = ComponentDimensions(width: 380, radius: 26, padding: 10, gap: 8)
    /// `.pnl .hd`: the header row, padded 0 2 0 9.
    static let header = ComponentDimensions(height: 34, gap: 8)
    static let headerPadding = EdgeInsets(top: 0, leading: 9, bottom: 0, trailing: 2)
    /// `.pnl .ht b` / `.pnl .ht small`.
    static let headerTitle = ComponentDimensions(font: 13)
    static let headerSubtitle = ComponentDimensions(gap: 6, font: 12)
    /// `.lb`: «I tuoi corsi» and the layout switch, padded 0 2 0 6.
    static let label = ComponentDimensions(height: 24, gap: 8, font: 11)
    static let labelPadding = EdgeInsets(top: 0, leading: 6, bottom: 0, trailing: 2)
    /// `.pcards`: the cards' column and the grid's gaps.
    static let cards = ComponentDimensions(gap: 8)
    /// `.pca`: the card's name row and its 34 pt tile (`.pca .th`).
    static let cardHead = ComponentDimensions(height: 34, gap: 10)
    static let cardTile = ComponentDimensions(width: 34, height: 34, radius: 9)
    /// `.pca .nm b` / `.pca .nm small`.
    static let cardName = ComponentDimensions(gap: 1, font: 13)
    static let cardMeta = ComponentDimensions(font: 11)
    /// `.rbw` and `.rcw`: the progress row and the action row.
    static let progressRow = ComponentDimensions(height: 18, gap: 10)
    static let actionRow = ComponentDimensions(gap: 6)
    /// `.chev`.
    static let chevron = ComponentDimensions(width: 12, height: 12)
    /// `.pft`: the footer, padded 6 2 0 with a hairline on top.
    static let footer = ComponentDimensions(height: 44, gap: 2)
    static let footerPadding = EdgeInsets(top: 6, leading: 2, bottom: 0, trailing: 2)
    /// `.open`: «Apri BeepBar» with the small logo, padded 0 12 0 4.
    static let open = ComponentDimensions(height: 32, radius: 16, gap: 8)
    static let openPadding = EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 12)
    /// `.grid .mk`: the grid's icon-only «In aula».
    static let compactMark = ComponentDimensions(width: 32)
}

/// .pcard: a course card in the panel, tinted with the course's wash over `fill` (`fill-2` on
/// hover). The content (name row, progress, actions) belongs to the caller.
struct ComponentPanelCard<Content: View>: View {
    var hueIndex = 1
    @ViewBuilder var content: Content
    @State private var hovering = false
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let wash = CoursePalette.hues[hueIndex].tileWash(for: scheme)
        let shape = RoundedRectangle(cornerRadius: ComponentMetrics.card.radius, style: .continuous)
        VStack(alignment: .leading, spacing: ComponentMetrics.card.gap) { content }
            .padding(ComponentMetrics.card.padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            // CSS paints `background-image` (the wash) over `background-color` (the fill). In
            // SwiftUI a later `.background` lies *behind* an earlier one, so the wash comes first:
            // the other way round the grey fill covered the course tint (#347).
            .background(LinearGradient(colors: [wash.0.color, wash.1.color], startPoint: .topLeading, endPoint: .bottomTrailing), in: shape)
            .background((hovering ? BeepbarStyle.Tokens.fill2 : BeepbarStyle.Tokens.fill).color, in: shape)
            .hairlineRing(cornerRadius: ComponentMetrics.card.radius)
            .onHover { hovering = $0 }.motionAnimation(BeepbarStyle.Motion.hover(hovering), value: hovering)
    }
}

/// .calm with its amber dot: the panel's attention banner (`bnTitle · bnSub`, the button word and
/// a chevron). The whole row is the button; the dot is never the only signal (the words say it).
struct ComponentPanelBanner: View {
    let title: String
    let detail: String
    let actionTitle: String
    var action: () -> Void = {}
    @State private var hovering = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: ComponentMetrics.calm.gap) {
                StatusDot(token: BeepbarStyle.Tokens.warn)
                (Text(title).fontWeight(.semibold).foregroundStyle(BeepbarStyle.Tokens.label.color) + Text(" · " + detail))
                    .lineLimit(1).truncationMode(.tail).frame(maxWidth: .infinity, alignment: .leading)
                Text(actionTitle).fontWeight(.semibold).foregroundStyle(BeepbarStyle.Tokens.label.color)
                PanelSVGGlyph.chevron(size: 12)
                    .frame(width: PanelMetrics.chevron.width, height: PanelMetrics.chevron.height)
                    .foregroundStyle(BeepbarStyle.Tokens.tertiary.color).offset(x: hovering ? 2 : 0)
            }.font(.system(size: ComponentMetrics.calm.font)).foregroundStyle(BeepbarStyle.Tokens.secondary.color)
                .padding(.leading, 12).padding(.trailing, 10).frame(minHeight: ComponentMetrics.calm.height)
                .background((hovering ? BeepbarStyle.Tokens.fill2 : BeepbarStyle.Tokens.fill).color,
                            in: RoundedRectangle(cornerRadius: ComponentMetrics.calm.radius))
        }.buttonStyle(ComponentPressStyle(scale: 0.985)).onHover { hovering = $0 }.motionAnimation(BeepbarStyle.Motion.hover(hovering), value: hovering).componentFocus(ComponentMetrics.calm.radius)
            .accessibilityLabel("\(title), \(detail)").accessibilityHint(actionTitle)
    }
}

/// .grid .mk: «In aula» (or «Annulla») as a 32 pt round icon in the grid card, where the word is
/// hidden; `label` is its tooltip and accessibility name, so the meaning is never lost.
struct ComponentCompactMark: View {
    var undo = false
    let label: String
    /// `bb-tick`: the glyph swells to 1.35 at 45 % of .42 s when `ticks` turns true (another card offers «Annulla»).
    var ticks = false
    var action: () -> Void = {}
    @State private var hovering = false
    @State private var swell = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        Button(action: action) {
            (undo ? PanelSVGGlyph.undo(size: 12) : PanelSVGGlyph.check(size: 14))
                .scaleEffect(swell ? 1.35 : 1)
                .onChange(of: ticks) { _, now in
                    guard now, !undo, !reduceMotion else { return }
                    withAnimation(OverlayCurve.spring(0.19)) { swell = true }
                    withAnimation(OverlayCurve.spring(0.23).delay(0.19)) { swell = false }
                }
                .foregroundStyle((undo ? BeepbarStyle.Tokens.label : BeepbarStyle.Tokens.okInk).color)
                .frame(width: PanelMetrics.compactMark.width, height: ComponentMetrics.mark.height)
                .background((undo ? BeepbarStyle.Tokens.fill2 : hovering ? ComponentTokens.markHover : BeepbarStyle.Tokens.okBackground).color, in: Capsule())
        }.buttonStyle(ComponentPressStyle(scale: 0.95)).onHover { hovering = $0 }.motionAnimation(BeepbarStyle.Motion.hover(hovering), value: hovering).componentFocus(ComponentMetrics.mark.radius)
            .help(label).accessibilityLabel(label)
    }
}

/// .cta with the secondary disc and a document glyph: «Mostra i N file nuovi» on a card without
/// lessons (Recordings off). Same geometry as the play CTA (`ComponentPlayButton`).
struct ComponentFilesAction: View {
    let title: String
    var action: () -> Void = {}
    @State private var hovering = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: ComponentMetrics.cta.gap) {
                PanelSVGGlyph.document(size: 10)
                    .frame(width: ComponentMetrics.playDisc.width, height: ComponentMetrics.playDisc.height)
                    .foregroundStyle(.white).background(BeepbarStyle.Tokens.secondary.color, in: Circle())
                    .scaleEffect(hovering ? 1.1 : 1)
                Text(title).font(.system(size: 12)).lineLimit(1)
                Spacer(minLength: 0)
            }.foregroundStyle(BeepbarStyle.Tokens.label.color)
                .padding(ComponentMetrics.ctaPadding).frame(height: ComponentMetrics.cta.height)
                .background((hovering ? ComponentTokens.ctaHover : ComponentTokens.cta).color, in: RoundedRectangle(cornerRadius: ComponentMetrics.cta.radius))
                .overlay(Capsule().strokeBorder(BeepbarStyle.Tokens.hair.color, lineWidth: 0.5))
        }.buttonStyle(ComponentPressStyle(scale: 0.97)).onHover { hovering = $0 }.motionAnimation(BeepbarStyle.Motion.hover(hovering), value: hovering).componentFocus(ComponentMetrics.cta.radius)
    }
}

/// .open: the footer's «Apri BeepBar» with the small logo, which tilts on hover.
struct ComponentOpenAppButton: View {
    let title: String
    var action: () -> Void = {}
    @State private var hovering = false
    var body: some View {
        Button(action: action) {
            // `.pft .open{gap:9px;padding:0 10px 0 5px;font-weight:590}`; `.oa` is the 11 pt arrow
            // that slides in on hover (opacity 0 → 1, translate -3 → 0, margin-left -2).
            HStack(spacing: 9) {
                ComponentBrandTile(small: true).accessibilityHidden(true)
                    .rotationEffect(.degrees(hovering ? -8 : 0)).scaleEffect(hovering ? 1.06 : 1)
                Text(title).font(.system(size: 13, weight: .semibold))
                PanelSVGGlyph.chevron(size: 11).foregroundStyle(BeepbarStyle.Tokens.tertiary.color)
                    .padding(.leading, -2).opacity(hovering ? 1 : 0).offset(x: hovering ? 0 : -3).accessibilityHidden(true)
            }.foregroundStyle(BeepbarStyle.Tokens.label.color)
                .padding(EdgeInsets(top: 0, leading: 5, bottom: 0, trailing: 10)).frame(height: PanelMetrics.open.height)
                .background(hovering ? BeepbarStyle.Tokens.fill2.color : .clear, in: RoundedRectangle(cornerRadius: PanelMetrics.open.radius))
        }.buttonStyle(ComponentPressStyle(scale: 0.97)).onHover { hovering = $0 }.motionAnimation(BeepbarStyle.Motion.hover(hovering), value: hovering).componentFocus(PanelMetrics.open.radius)
    }
}
