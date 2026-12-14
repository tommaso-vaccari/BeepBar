import SwiftUI
import BeepbarCore

/// The menu bar panel (`.pnl` in the prototype, wave 4, issue #347): header, banner, «I tuoi
/// corsi» with the layout switch, the course cards and the footer. Drawn only from `snapshot`
/// (a `Sendable` value the main actor pushes) and built only from `Components/` and
/// `BeepbarStyle` tokens. It observes no controller: `MenuPanelController` replaces the
/// snapshot when the main actor publishes a new one.
///
/// Every click goes through `dispatch`, which `MenuPanelController.makeDispatcher` builds to do
/// nothing but hop with `Task { @MainActor in … }` (AGENTS.md hard rules, issues #30, #31).
struct MenuPanelView: View {
    let snapshot: MenuPanelSnapshot
    let dispatch: @Sendable (MenuPanelAction) -> Void
    /// The panel's cards scroll past this height, so twenty courses never outgrow the screen.
    var maxCardsHeight: CGFloat = 560
    var artwork: CourseArtworkCache? = nil
    /// Drives the opening and closing motion (`.pnl` `bb-panel` / `bb-panel-out`); the default is
    /// a panel with no motion (the screenshot harness and tests).
    @ObservedObject var presentation: MenuPanelPresentation = .still

    var body: some View {
        // Nothing is built while the panel is closed: no view tree, and no animation left running
        // in a hidden window (quiet at rest).
        Group {
            if presentation.visible { panel } else { Color.clear.frame(width: 1, height: 1) }
        }
            .environment(\.panelEntranceActive, presentation.entering)
            .modifier(PanelOpenEffect(closing: presentation.closing))
            // A new `generation` per opening rebuilds the content so its entrance runs again; a
            // snapshot pushed while the panel is open keeps the generation, so nothing replays.
            .id(presentation.generation)
            .respectReducedMotion()
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: PanelMetrics.panel.gap) {
            header.panelEntrance(delay: 0)
            if let banner = snapshot.banner {
                ComponentPanelBanner(title: banner.title, detail: banner.subtitle, actionTitle: banner.button) { dispatch(banner.action) }
                    .accessibilityIdentifier("menu-panel-banner")
                    .panelEntrance(delay: 0.07)
            }
            if let countdown = snapshot.polimiCountdown {
                Text(countdown).font(.caption).foregroundStyle(BeepbarStyle.Tokens.secondary.color)
                    .accessibilityIdentifier("menu-panel-polimi-countdown")
            }
            labelRow.panelEntrance(delay: 0.07)
            cards
            footer.panelEntrance(delay: 0.21)
        }
        .environment(\.courseArtworkCache, artwork)
        .padding(PanelMetrics.panel.padding)
        .frame(width: PanelMetrics.panel.width)
        // `.lgm`: `--glass-menu` is 82% opaque (near white in light, graphite in dark) over the
        // blurred desktop. Liquid Glass's own tint is far lighter than that, and the panel read
        // as a mid-grey sheet beside the boards' bright one (#347), so the tint is laid as a
        // fill on top of the glass, as the CSS layers it.
        .background(ComponentTokens.glassMenu.color, in: RoundedRectangle(cornerRadius: PanelMetrics.panel.radius, style: .continuous))
        .componentGlass(PanelMetrics.panel.radius, menu: true)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("BeepBar")
    }

    // MARK: Header (.hd)

    private var header: some View {
        HStack(spacing: PanelMetrics.header.gap) {
            statusIcon
            HStack(alignment: .firstTextBaseline, spacing: PanelMetrics.headerSubtitle.gap) {
                Text(snapshot.header.title).font(.system(size: PanelMetrics.headerTitle.font, weight: .semibold))
                    .foregroundStyle(BeepbarStyle.Tokens.label.color).lineLimit(1).cssLineHeight(PanelMetrics.headerTitle.font).layoutPriority(1)
                Text(snapshot.header.subtitle).font(.system(size: PanelMetrics.headerSubtitle.font))
                    .foregroundStyle(BeepbarStyle.Tokens.secondary.color).lineLimit(1).truncationMode(.tail).cssLineHeight(PanelMetrics.headerSubtitle.font)
            }
            // Measured against the boards: Chrome's baseline-aligned pair of different line boxes
            // lands 2 pt above the centre of the 34 pt row, where SwiftUI centres it.
            .offset(y: -2)
            .frame(maxWidth: .infinity, alignment: .leading)
            headerButton
        }
        .padding(PanelMetrics.headerPadding)
        .frame(height: PanelMetrics.header.height)
    }

    /// `.hd .hi`: pops in 140 ms after opening; the syncing ring (`.hi.ring`) fades in and spins.
    @ViewBuilder private var statusIcon: some View {
        if case .syncing = snapshot.header.icon {
            PanelSyncRing().panelFade()
        } else {
            ComponentStatusIcon(kind: statusKind).panelPop(delay: 0.14)
        }
    }

    private var statusKind: ComponentStatusIcon.Kind {
        switch snapshot.header.icon {
        case .ok: .ok
        case .warning: .warning
        case .offline: .offline
        case .syncing(let fraction): .progress(fraction)
        }
    }

    @ViewBuilder private var headerButton: some View {
        switch snapshot.header.button {
        case .sync(let enabled):
            PanelIconButton(glyph: .sync, label: snapshot.header.buttonLabel) { dispatch(.synchronize) }
                .disabled(!enabled).accessibilityIdentifier("menu-panel-sync")
        case .stop:
            PanelIconButton(glyph: .stop, label: snapshot.header.buttonLabel) { dispatch(.stopSync) }
                .accessibilityIdentifier("menu-panel-stop")
        case .primary(let symbol):
            // The same 28 pt round button and 16 pt glyph box as «Sincronizza ora» / «Ferma»; the action
            // states with no glyph in the mockup (retry, sign in, settings, conflicts) pop in like «Ferma».
            PanelIconButton(glyph: .symbol(symbol), label: snapshot.header.buttonLabel) { dispatch(.primary) }
                .accessibilityIdentifier("menu-panel-primary")
        }
    }

    // MARK: Label row (.lb)

    private var labelRow: some View {
        HStack(spacing: PanelMetrics.label.gap) {
            Text(snapshot.sectionTitle).fontWeight(.semibold)
            Spacer(minLength: 0)
            Text(snapshot.sectionDetail).fontWeight(.medium).lineLimit(1)
            ComponentViewToggle(grid: Binding(get: { snapshot.layout == .grid },
                                              set: { dispatch(.setLayout($0 ? .grid : .list)) }))
                .accessibilityLabel(snapshot.layoutLabel)
        }
        .font(.system(size: PanelMetrics.label.font)).foregroundStyle(BeepbarStyle.Tokens.secondary.color)
        .padding(PanelMetrics.labelPadding)
        .frame(height: PanelMetrics.label.height)
    }

    // MARK: Cards (.pcards)

    @ViewBuilder private var cards: some View {
        if snapshot.cards.isEmpty {
            ComponentDoneSummary(title: snapshot.emptyText, muted: true)
        } else {
            // `.rcw:has(.mk.undo)`: once one card offers «Annulla», the other cards' «In aula» glyphs tick.
            let anyUndo = snapshot.cards.contains { if case .undo? = $0.mark { true } else { false } }
            ScrollView(.vertical) {
                Group {
                    if snapshot.layout == .grid {
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: PanelMetrics.cards.gap, alignment: .top), GridItem(.flexible(), spacing: PanelMetrics.cards.gap, alignment: .top)],
                                  spacing: PanelMetrics.cards.gap) {
                            ForEach(Array(snapshot.cards.enumerated()), id: \.element.id) { MenuPanelCardView(card: $1, grid: true, index: $0, undoShown: anyUndo, dispatch: dispatch) }
                        }
                    } else {
                        LazyVStack(spacing: PanelMetrics.cards.gap) {
                            ForEach(Array(snapshot.cards.enumerated()), id: \.element.id) { MenuPanelCardView(card: $1, grid: false, index: $0, undoShown: anyUndo, dispatch: dispatch) }
                        }
                    }
                }
            }
            .scrollIndicators(.never)
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: maxCardsHeight)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Footer (.pft)

    private var footer: some View {
        HStack(spacing: PanelMetrics.footer.gap) {
            ComponentOpenAppButton(title: snapshot.openTitle) { dispatch(.openApp) }.accessibilityIdentifier("menu-panel-open")
            Spacer(minLength: 0)
            ComponentTileButton(symbol: "folder", label: snapshot.folderLabel) { dispatch(.openFolder) }
                .disabled(!snapshot.canOpenFolder).accessibilityIdentifier("menu-panel-folder")
            ComponentTileButton(symbol: "gearshape", label: snapshot.settingsLabel) { dispatch(.openSettings) }
                .accessibilityIdentifier("menu-panel-settings")
            ComponentTileButton(symbol: "power", label: snapshot.quitLabel) { dispatch(.quit) }
                .accessibilityIdentifier("menu-panel-quit")
        }
        .padding(PanelMetrics.footerPadding)
        .frame(height: PanelMetrics.footer.height)
        .overlay(alignment: .top) { Rectangle().fill(BeepbarStyle.Tokens.hair.color).frame(height: BeepbarStyle.hairline) }
    }
}

/// One course card (`.pcard`): the name row opens the course, then the progress row and the
/// action row. List and grid differ only in what `MenuPanelModel.card` left in the card.
struct MenuPanelCardView: View {
    let card: MenuPanelCard
    let grid: Bool
    /// Position in the list: the prototype staggers the first five cards by 35 ms each.
    var index = 0
    /// Some card of the panel shows «Annulla»: the «In aula» glyphs of the others tick.
    var undoShown = false
    let dispatch: @Sendable (MenuPanelAction) -> Void

    /// `.pca:hover .chev{translate:2px 0}`: the row (name, chips, chevron) is hovered.
    @State private var rowHovered = false
    /// `.pcard:has(> .pca:active){scale:.985}`: the whole card, not just the name, gives under the press.
    @State private var namePressed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// `.pcards{--k0:70ms}` plus `:nth-child(n){--k:(n-1)*35ms}`; later cards share the last delay.
    private var delay: Double { 0.14 + 0.05 + 0.035 * Double(min(index, 5)) }

    var body: some View {
        ComponentPanelCard(hueIndex: card.hueIndex) {
            nameRow
            if let progress = card.progress { progressRow(progress) }
            actionRow
        }
        .scaleEffect(namePressed && !reduceMotion ? 0.97 : 1)
        .motionAnimation(namePressed ? BeepbarStyle.Motion.press : BeepbarStyle.Motion.release, value: namePressed)
        .panelEntrance(delay: delay, duration: 0.34)
    }

    private var nameRow: some View {
        HStack(spacing: PanelMetrics.cardHead.gap) {
            Button { dispatch(.openCourse(card.id)) } label: {
                HStack(spacing: PanelMetrics.cardHead.gap) {
                    CourseTileIcon(abbreviation: card.abbreviation, hueIndex: card.hueIndex, courseID: card.id, size: PanelMetrics.cardTile.width,
                                   cornerRadius: PanelMetrics.cardTile.radius, cornerCount: card.cornerCount)
                    VStack(alignment: .leading, spacing: PanelMetrics.cardName.gap) {
                        Text(card.title).font(.system(size: PanelMetrics.cardName.font, weight: .semibold))
                            .foregroundStyle(BeepbarStyle.Tokens.label.color).lineLimit(1).cssLineHeight(PanelMetrics.cardName.font)
                            // The board's name sits 2 pt higher over its detail than a centred 1.35 line box does.
                            .offset(y: -2)
                        Text(card.meta).font(.system(size: PanelMetrics.cardMeta.font))
                            .foregroundStyle(BeepbarStyle.Tokens.secondary.color).lineLimit(1).cssLineHeight(PanelMetrics.cardMeta.font)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.contentShape(Rectangle())
            }.buttonStyle(PanelCardPressStyle(pressed: $namePressed)).help(card.name).accessibilityLabel(card.openLabel)
            // The board splits the chips: new lessons beside the name (`.rec`), the files chip
            // at the end of the progress row (`.ppl .fl`).
            if !grid, card.newLessons > 0 {
                ComponentMaterialChips(newLessons: card.newLessons, files: 0)
            }
            PanelSVGGlyph.chevron(size: 12)
                .frame(width: PanelMetrics.chevron.width, height: PanelMetrics.chevron.height)
                .foregroundStyle(BeepbarStyle.Tokens.tertiary.color).accessibilityHidden(true)
                .offset(x: rowHovered && !reduceMotion ? 2 : 0)
                .motionAnimation(BeepbarStyle.Motion.hover(rowHovered), value: rowHovered)
        }
        .onHover { rowHovered = $0 }
        .frame(height: PanelMetrics.cardHead.height)
    }

    @ViewBuilder private func progressRow(_ progress: MenuPanelCard.Progress) -> some View {
        HStack(spacing: PanelMetrics.progressRow.gap) {
            switch progress {
            case .histogram(let lessons):
                ProgressHistogram(lessons: lessons, hueIndex: card.hueIndex).accessibilityLabel(card.progressLabel)
                    .panelWipe(delay: delay + 0.12)
            case .pie(let fraction, let count):
                PanelEntrancePie(fraction: fraction, hueIndex: card.hueIndex, delay: delay + 0.12).accessibilityLabel(card.progressLabel)
                RollingText(count).font(.system(size: 11)).monospacedDigit().foregroundStyle(BeepbarStyle.Tokens.secondary.color).lineLimit(1)
                Spacer(minLength: 0)
            case .fileLine(let line):
                Text(line).font(.system(size: 11)).foregroundStyle(BeepbarStyle.Tokens.secondary.color).lineLimit(1).truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let status = card.status { StatusIndicator(status: status) }
            if !grid, card.files > 0 {
                ComponentMaterialChips(newLessons: 0, files: card.files) { dispatch(.openCourseFiles(card.id)) }
                    .help(card.filesLabel).accessibilityLabel(card.filesLabel)
            }
        }
        .frame(height: PanelMetrics.progressRow.height)
    }

    @ViewBuilder private var actionRow: some View {
        HStack(spacing: PanelMetrics.actionRow.gap) {
            switch card.action {
            case .play(let title, let detail, let label, let action):
                ComponentPlayButton(title: title, detail: detail, hueIndex: card.hueIndex) { dispatch(action) }
                    .help(label).accessibilityLabel(label)
            case .signIn(let title):
                ComponentPlayButton(title: title, hueIndex: card.hueIndex, loginRequired: true) { dispatch(.signInPolimi) }
                    .help(tr("Accedi con Polimi per riprodurre", "Sign in with Polimi to play"))
            case .done(let text):
                ComponentDoneSummary(title: text).frame(maxWidth: .infinity, alignment: .leading)
            case .course(let title):
                ComponentButton(title: title, systemImage: "book") { dispatch(.openCourse(card.id)) }
            case .files(let title):
                ComponentFilesAction(title: title) { dispatch(.openCourseFiles(card.id)) }
            case .nothing(let text):
                ComponentDoneSummary(title: text, muted: true).frame(maxWidth: .infinity, alignment: .leading)
            }
            switch card.mark {
            case .mark(let label, let action)?:
                if grid { ComponentCompactMark(label: label, ticks: undoShown) { dispatch(action) } }
                else { ComponentMarkButton(ticks: undoShown) { dispatch(action) }.help(label).accessibilityLabel(label) }
            case .undo(let label, let action)?:
                if grid { ComponentCompactMark(undo: true, label: label) { dispatch(action) } }
                else { ComponentMarkButton(undo: true) { dispatch(action) }.help(label).accessibilityLabel(label) }
            case nil:
                EmptyView()
            }
        }
    }
}


// MARK: - Motion (`app.css`, «Movimento: pannello»)

/// What the controller changes to open and close the panel: the content's generation (a new one
/// replays the entrance), whether the entrance window is open, and the closing flag. Owned by
/// `MenuPanelController`; the view only reads it, so a snapshot update never replays the motion.
@MainActor final class MenuPanelPresentation: ObservableObject {
    /// A panel with no motion at all, for the screenshot harness and tests.
    static let still = MenuPanelPresentation()
    @Published private(set) var generation = 0
    /// True from the opening for about a second: cards that scroll in later do not animate.
    @Published private(set) var entering = false
    @Published private(set) var closing = false
    /// False once closed: the view tree is dropped so nothing runs in the hidden window.
    @Published private(set) var visible = true

    func open() { generation += 1; closing = false; visible = true; entering = true }
    func endEntrance() { entering = false }
    func beginClose() { closing = true }
    func finishClose() { visible = false; entering = false }
}

private struct PanelEntranceActiveKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    /// Whether the panel was just opened, so its parts run the `bb-in` entrance.
    var panelEntranceActive: Bool {
        get { self[PanelEntranceActiveKey.self] }
        set { self[PanelEntranceActiveKey.self] = newValue }
    }
}

/// `bb-panel` / `bb-panel-out`: the panel scales from .96 (to .98 on closing) around the point
/// under the icon (`transform-origin: calc(100% - 150px) 0`). Its fade and 6 pt slide are the
/// window's own (`MenuPanelController`), because a view cannot move outside its window.
private struct PanelOpenEffect: ViewModifier {
    let closing: Bool
    @State private var opened = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let anchor = UnitPoint(x: (PanelMetrics.panel.width - 150) / PanelMetrics.panel.width, y: 0)
        content
            .scaleEffect(reduceMotion ? 1 : closing ? 0.98 : opened ? 1 : 0.96, anchor: anchor)
            .motionAnimation(closing ? BeepbarStyle.Motion.panelOut : BeepbarStyle.Motion.panelIn, value: opened)
            .motionAnimation(BeepbarStyle.Motion.panelOut, value: closing)
            .onAppear { opened = true }
    }
}

/// `bb-in`: fades in while rising 6 pt, after `delay`. Starts hidden only when the panel was just
/// opened; otherwise (a card scrolled into view, a refresh) it is simply there. Reduce Motion
/// keeps the fade and drops the movement.
private struct PanelEntrance: ViewModifier {
    let delay: Double
    let duration: Double
    @State private var shown: Bool?
    @Environment(\.panelEntranceActive) private var active
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let visible = reduceMotion || (shown ?? !active)
        content
            .opacity(visible ? 1 : 0)
            .offset(y: visible || reduceMotion ? 0 : 6)
            .onAppear {
                guard shown == nil, active, !reduceMotion else { return }
                withAnimation(BeepbarStyle.Motion.ease(duration, delay: delay)) { shown = true }
            }
    }
}

/// `bb-pop`: scales up from .4 with a fade, on the spring.
private struct PanelPop: ViewModifier {
    let delay: Double
    let duration: Double
    @State private var shown: Bool?
    @Environment(\.panelEntranceActive) private var active
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let visible = reduceMotion || (shown ?? !active)
        content
            .scaleEffect(visible || reduceMotion ? 1 : 0.4)
            .opacity(visible ? 1 : 0)
            .onAppear {
                guard shown == nil, active, !reduceMotion else { return }
                withAnimation(BeepbarStyle.Motion.spring(duration, delay: delay)) { shown = true }
            }
    }
}

/// `bb-fade`: a plain 0.2 s fade-in.
private struct PanelFade: ViewModifier {
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func body(content: Content) -> some View {
        content.opacity(shown || reduceMotion ? 1 : 0).onAppear { withAnimation(reduceMotion ? nil : BeepbarStyle.Motion.Curve.css.animation(0.2)) { shown = true } }
    }
}

/// `bb-wipe`: the histogram is revealed from left to right.
private struct PanelWipe: ViewModifier {
    let delay: Double
    @State private var shown: Bool?
    @Environment(\.panelEntranceActive) private var active
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let visible = shown ?? (!active || reduceMotion)
        content
            .mask(alignment: .leading) { GeometryReader { Rectangle().frame(width: visible ? $0.size.width : 0) } }
            .onAppear {
                guard shown == nil, active, !reduceMotion else { return }
                withAnimation(BeepbarStyle.Motion.ease(0.6, delay: delay)) { shown = true }
            }
    }
}

extension View {
    /// `.mac{line-height:1.35}`: a line of text is 1.35 times its size tall, centred in that box.
    /// SwiftUI's single line is shorter, so stacked lines (a card's name over its detail, the
    /// header's baseline-aligned pair) sat 2 pt off the board's.
    fileprivate func cssLineHeight(_ size: CGFloat) -> some View { frame(height: size * 1.35) }
    fileprivate func panelEntrance(delay: Double, duration: Double = 0.34) -> some View { modifier(PanelEntrance(delay: delay, duration: duration)) }
    fileprivate func panelPop(delay: Double = 0, duration: Double = 0.4) -> some View { modifier(PanelPop(delay: delay, duration: duration)) }
    fileprivate func panelFade() -> some View { modifier(PanelFade()) }
    fileprivate func panelWipe(delay: Double) -> some View { modifier(PanelWipe(delay: delay)) }
}

/// `bb-pie`: the pie fills from empty after `delay`; later changes use the pie's own animation.
private struct PanelEntrancePie: View {
    let fraction: Double
    let hueIndex: Int
    let delay: Double
    @State private var shown: Bool?
    @Environment(\.panelEntranceActive) private var active
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let visible = shown ?? (!active || reduceMotion)
        ProgressPie(fraction: visible ? fraction : 0, hueIndex: hueIndex)
            .onAppear {
                guard shown == nil, active, !reduceMotion else { return }
                withAnimation(BeepbarStyle.Motion.ease(0.7, delay: delay)) { shown = true }
            }
    }
}

/// `.hi.ring`: the syncing header icon, a 16 pt ring with a 30 % arc turning every 1.2 s. The
/// turn exists only while this view does (the panel open and syncing); Reduce Motion keeps the
/// arc still.
private struct PanelSyncRing: View {
    @State private var turning = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Circle().stroke(BeepbarStyle.Tokens.new.color.opacity(0.2), lineWidth: 1.5)
            Circle().trim(from: 0, to: 0.3).stroke(BeepbarStyle.Tokens.new.color, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                .rotationEffect(.degrees(turning ? 270 : -90))
        }
        .padding(0.75)
        .frame(width: ComponentMetrics.statusIcon.width, height: ComponentMetrics.statusIcon.height)
        .accessibilityHidden(true)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.linear(duration: 1.2).repeatForever(autoreverses: false)) { turning = true }
        }
    }
}

/// `.pnl .icb`: the header's 28 pt round button with the prototype's own glyphs (a 24-unit grid
/// drawn at 16 pt). SF Symbols read heavier than the stop square and the sync arrows of the
/// boards. The sync arrows settle in turning from -180°, the stop square pops in.
private struct PanelIconButton: View {
    enum Glyph: Equatable { case sync, stop, symbol(String) }
    let glyph: Glyph
    let label: String
    let action: () -> Void
    @State private var hovering = false
    @State private var shown = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            glyphView
                .frame(width: 16, height: 16)
                .foregroundStyle((hovering && enabled ? BeepbarStyle.Tokens.label : BeepbarStyle.Tokens.secondary).color)
                .frame(width: 28, height: 28)
                .background(hovering && enabled ? BeepbarStyle.Tokens.fill2.color : .clear, in: Circle())
                .opacity(enabled ? 1 : 0.4)
        }
        .buttonStyle(ComponentPressStyle(scale: 0.88))
        .componentFocus(14)
        .onHover { hovering = $0 }
        .motionAnimation(BeepbarStyle.Motion.hover(hovering), value: hovering)
        .help(label)
        .accessibilityLabel(label)
        .onAppear { withAnimation(reduceMotion ? nil : glyph != .sync ? BeepbarStyle.Motion.spring(0.3) : BeepbarStyle.Motion.ease(0.45)) { shown = true } }
    }

    @ViewBuilder private var glyphView: some View {
        switch glyph {
        case .sync:
            PanelSyncGlyph().stroke(style: StrokeStyle(lineWidth: 1.8 * 16 / 24, lineCap: .round, lineJoin: .round))
                .rotationEffect(.degrees(shown || reduceMotion ? 0 : -180)).opacity(shown || reduceMotion ? 1 : 0)
        case .stop:
            RoundedRectangle(cornerRadius: 2 * 16 / 24, style: .continuous).frame(width: 10 * 16 / 24, height: 10 * 16 / 24)
                .scaleEffect(shown || reduceMotion ? 1 : 0.4).opacity(shown ? 1 : 0)
        case .symbol(let name):
            Image(systemName: name).font(.system(size: 14))
                .scaleEffect(shown || reduceMotion ? 1 : 0.4).opacity(shown || reduceMotion ? 1 : 0)
        }
    }
}

/// The prototype's «Sincronizza ora» arrows: two arcs of radius 7.5 and their arrow heads, on a
/// 24-unit grid (`Prototipo.dc.html`, `.icb[aria-label^="Sincronizza"]`).
private struct PanelSyncGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        let k = min(rect.width, rect.height) / 24
        func point(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: rect.minX + x * k, y: rect.minY + y * k) }
        func arc(from start: Double, to end: Double) -> [CGPoint] {
            (0...24).map { step in
                let angle = (start + (end - start) * Double(step) / 24) * .pi / 180
                return point(12 + 7.5 * cos(angle), 12 + 7.5 * sin(angle))
            }
        }
        var path = Path()
        // M19.5 12 a7.5 7.5 0 0 1 -13 5.1, and the opposite arc M4.5 12 a7.5 7.5 0 0 1 13 -5.1.
        for points in [arc(from: 0, to: 137.2), arc(from: 180, to: 317.2)] {
            path.move(to: points[0])
            points.dropFirst().forEach { path.addLine(to: $0) }
        }
        // M17.8 3.8 v3.4 h-3.4 and M6.2 20.2 v-3.4 h3.4.
        path.move(to: point(17.8, 3.8)); path.addLine(to: point(17.8, 7.2)); path.addLine(to: point(14.4, 7.2))
        path.move(to: point(6.2, 20.2)); path.addLine(to: point(6.2, 16.8)); path.addLine(to: point(9.6, 16.8))
        return path
    }
}

/// The name row's press: the label itself does not scale; it reports the press to the card, which
/// scales as a whole (`.pcard:has(> .pca:active){scale:.985}`).
private struct PanelCardPressStyle: ButtonStyle {
    @Binding var pressed: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.onChange(of: configuration.isPressed) { _, now in pressed = now }
    }
}
