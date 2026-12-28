import SwiftUI

/// The menu bar panel's own measures from app.css (wave 4, issue #347). Kept apart from
/// `ComponentMetrics` so the panel slice adds no line to a file other slices edit;
/// `ComponentCSSParityTests.panelDimensionsFollowCSS` reads every value back from the CSS.
nonisolated enum PanelMetrics {
    /// `.pnl`: the glass panel. The 440×516 default board includes the menu bar and desktop;
    /// its panel remains 380 pt wide and sizes to its compact content (466 pt for four rows).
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        Button(action: action) {
            (undo ? PanelSVGGlyph.undo(size: 12) : PanelSVGGlyph.check(size: 14))
                .confirmationPulse(ticks && !undo, amount: 1.35)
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
                PanelBrandTile().accessibilityHidden(true)
                Text(title).font(.system(size: 13, weight: .semibold))
                PanelSVGGlyph.chevron(size: 11).foregroundStyle(BeepbarStyle.Tokens.tertiary.color)
                    .padding(.leading, -2).opacity(hovering ? 1 : 0).offset(x: hovering ? 0 : -3).accessibilityHidden(true)
            }.foregroundStyle(BeepbarStyle.Tokens.label.color)
                .padding(EdgeInsets(top: 0, leading: 5, bottom: 0, trailing: 10)).frame(height: PanelMetrics.open.height)
                .background(hovering ? BeepbarStyle.Tokens.fill.color : .clear, in: RoundedRectangle(cornerRadius: PanelMetrics.open.radius))
        }.buttonStyle(ComponentPressStyle(scale: 0.97)).onHover { hovering = $0 }.motionAnimation(BeepbarStyle.Motion.hover(hovering), value: hovering).componentFocus(PanelMetrics.open.radius)
    }
}

/// The menu bar panel's background: what macOS draws behind its own menus, in light and dark, with no
/// palette tint (owner's decision, 27 Dec: the panel matches the other menu bar menus in every theme).
/// Measured beside a real `NSMenu`: on macOS 26 and later menus are untinted regular glass, which also
/// draws its own rim; earlier systems use the `.menu` material. Both follow Reduce Transparency by
/// themselves, and the shadow is the window's (`MenuPanelController.makePanel`).
struct PanelGlass: ViewModifier {
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: PanelMetrics.panel.radius, style: .continuous)
        if #available(macOS 26, *) {
            content.glassEffect(.regular, in: shape)
        } else {
            content
                .background { MenuMaterial().clipShape(shape) }
                .overlay(shape.strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5))
        }
    }
}

/// The system menu material over what is behind the window. Always active: the panel belongs to a
/// non-activating window, where the default state would draw the greyed inactive look.
private struct MenuMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .menu
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

/// The footer's `.logo.sm`, independent of the app icon proposals: graphite with
/// teal and pink glows, the prototype's 15 pt cap and its quiet top highlight.
private struct PanelBrandTile: View {
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .circular)
        BrandCapGlyph().stroke(.white, style: StrokeStyle(lineWidth: 1.8 * 15 / 24, lineCap: .round, lineJoin: .round))
            .frame(width: 15, height: 15).frame(width: 24, height: 24)
            .background {
                Canvas { context, size in
                    let rect = Path(CGRect(origin: .zero, size: size))
                    context.fill(rect, with: .linearGradient(Gradient(colors: [RGBA(hex: 0x3a3b43).color, RGBA(hex: 0x131317).color]), startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
                    for (x, y, w, h, colour) in [(0.95, 0.0, 0.5, 0.45, RGBA(236, 150, 214, 0.32)), (0.1, 1.0, 0.6, 0.55, RGBA(29, 209, 206, 0.35))] {
                        var layer = context
                        layer.translateBy(x: size.width * x, y: size.height * y)
                        layer.scaleBy(x: size.width * w, y: size.height * h)
                        layer.fill(Path(CGRect(x: -1, y: -1, width: 2, height: 2)), with: .radialGradient(Gradient(stops: [.init(color: colour.color, location: 0), .init(color: colour.with(alpha: 0).color, location: 0.7)]), center: .zero, startRadius: 0, endRadius: 1))
                    }
                }.clipShape(shape)
            }
            .overlay(shape.strokeBorder(.white.opacity(0.12), lineWidth: 0.5))
            .overlay(shape.strokeBorder(.white.opacity(0.22), lineWidth: 1).mask(alignment: .top) { Rectangle().frame(height: 1) })
            .background { shape.inset(by: 6).fill(.black.opacity(0.55)).blur(radius: 8).offset(y: 6) }
    }
}
