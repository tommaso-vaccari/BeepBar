import SwiftUI
import BeepbarCore

// The menu bar panel's compact body (15 Dec revision of the mockup, `Prototipo.dc.html` `.pnext`,
// `.prow`, `.ptw`, `.pex`; measures from `app.css`, section «Pannello compatto»): the «Riprendi»
// block, one 44 pt row per course (or a two-column grid of tiles) and the in-place expansion with the
// course's actions. Drawn only from `MenuPanelCard` / `MenuPanelHero` values; every click goes
// through the same `dispatch` as the rest of the panel (AGENTS.md hard rules: no state is read from
// an AppKit callback here, and nothing here touches the quit path).

// MARK: - Shared surface

extension View {
    /// `.prow.xo`, `.ptl`, `.pslot.xo`, `.pnext`: the `fill` colour under the course's wash and a
    /// hairline ring. CSS paints the wash (`background-image`) over the colour, and SwiftUI stacks a
    /// later `.background` behind an earlier one, so the wash is added first.
    func panelSurface(hueIndex: Int, radius: CGFloat, hovering: Bool = false, selectionRing: Color? = nil, scheme: ColorScheme) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .circular)
        let wash = CoursePalette.hues[hueIndex].tileWash(for: scheme)
        return self
            .background(LinearGradient(colors: [wash.0.color, wash.1.color], startPoint: .topLeading, endPoint: .bottomTrailing), in: shape)
            .background((hovering ? BeepbarStyle.Tokens.fill2 : BeepbarStyle.Tokens.fill).color, in: shape)
            .overlay(shape.strokeBorder(BeepbarStyle.Tokens.hair.color, lineWidth: BeepbarStyle.hairline))
            .overlay { if let selectionRing { shape.strokeBorder(selectionRing, lineWidth: 1.5) } }
    }
}

// MARK: - Hero (.pnext)

/// The block under the header: the lesson to resume (art, eyebrow with the course chip, title, play
/// button, progress bar, remaining time and «Fatta»), or a one-line summary.
struct PanelHeroView: View {
    let hero: MenuPanelHero
    let dispatch: @Sendable (MenuPanelAction) -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        switch hero {
        case .resume(let resume): ResumeCard(resume: resume, dispatch: dispatch)
        case .summary(let summary): SummaryCard(summary: summary, dispatch: dispatch)
        }
    }

    /// `.pnext` with `.pn-top`, `.pn-bar` and `.pn-foot`.
    private struct ResumeCard: View {
        let resume: MenuPanelHero.Resume
        let dispatch: @Sendable (MenuPanelAction) -> Void
        @Environment(\.colorScheme) private var scheme

        var body: some View {
            let hue = CoursePalette.hues[resume.hueIndex]
            let shape = RoundedRectangle(cornerRadius: 18, style: .circular)
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 11) {
                    Button { dispatch(.openCourse(resume.courseID)) } label: {
                        CourseTileIcon(abbreviation: resume.abbreviation, hueIndex: resume.hueIndex, courseID: resume.courseID, size: 46, cornerRadius: 12, cornerStyle: .circular, showsLabel: false)
                            .overlay(RoundedRectangle(cornerRadius: 12, style: .circular).strokeBorder(.black.opacity(0.16), lineWidth: 0.5))
                            .background { RoundedRectangle(cornerRadius: 12, style: .circular).inset(by: 3).fill(.black.opacity(0.35)).blur(radius: 4).offset(y: 3) }
                    }.buttonStyle(ComponentPressStyle(scale: 0.97)).componentFocus(12)
                        .help(tr("Apri il corso in BeepBar", "Open the course in BeepBar")).accessibilityLabel(resume.openLabel)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(resume.eyebrow).font(.system(size: 11, weight: .semibold)).foregroundStyle(BeepbarStyle.Tokens.secondary.color).lineLimit(1)
                            Text(resume.abbreviation).font(.system(size: 10, weight: .bold)).tracking(0.2)
                                .foregroundStyle(hue.badgeInk(for: scheme).color).padding(.horizontal, 6).frame(height: 16)
                                .background(hue.badgeFill(for: scheme).color, in: RoundedRectangle(cornerRadius: 8, style: .circular))
                        }.frame(height: 16)
                        Text(resume.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(BeepbarStyle.Tokens.label.color)
                            .lineLimit(2).cssLineHeight(17 / 13, size: 13).fixedSize(horizontal: false, vertical: true)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    Button { dispatch(resume.playAction) } label: {
                        Group { if resume.needsSignIn { PanelSVGGlyph.person(size: 17) } else { PanelSVGGlyph.play(size: 17).offset(x: 1) } }
                            .foregroundStyle(.white).frame(width: 44, height: 44)
                            .background(hue.light.color, in: Circle())
                            .overlay(Circle().strokeBorder(LinearGradient(colors: [.white.opacity(0.28), .clear], startPoint: .top, endPoint: .center), lineWidth: 1))
                            .background { Circle().inset(by: 4).fill(hue.light.color).blur(radius: 6).offset(y: 5) }
                    }.buttonStyle(ComponentPressStyle(scale: 0.97)).componentFocus(22).help(resume.playLabel).accessibilityLabel(resume.playLabel)
                }
                if let fraction = resume.fraction {
                    Capsule().fill(BeepbarStyle.Tokens.fill2.color).frame(height: 5)
                        .overlay(alignment: .leading) { GeometryReader { Capsule().fill(hue.light.color).frame(width: $0.size.width * min(1, max(0, fraction))).panelBarGrow(delay: 0.31) } }
                        .clipShape(Capsule())
                        .accessibilityElement().accessibilityLabel(tr("Avanzamento della lezione", "Lesson progress")).accessibilityValue("\(Int(fraction * 100))%")
                }
                HStack(spacing: 8) {
                    Text(resume.subtitle).font(.system(size: 12)).monospacedDigit().foregroundStyle(BeepbarStyle.Tokens.secondary.color)
                        .lineLimit(1).truncationMode(.tail).frame(maxWidth: .infinity, alignment: .leading)
                    switch resume.mark {
                    case .mark(let label, let action)?:
                        ComponentMarkButton(compact: true) { dispatch(action) }.help(label).accessibilityLabel(label).tourTarget(.panelDone)
                    case .undo(let label, let action)?:
                        ComponentMarkButton(undo: true, compact: true) { dispatch(action) }.help(label).accessibilityLabel(label).tourTarget(.panelDone)
                    case nil: EmptyView()
                    }
                }.frame(minHeight: 28)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            // `radial-gradient(110% 120% at 100% 0%, var(--ct), transparent 62%)` over the wash.
            .background { HeroGlow(colour: hue.badgeFill(for: scheme)).clipShape(shape) }
            .panelSurface(hueIndex: resume.hueIndex, radius: 18, scheme: scheme)
        }
    }

    /// `.pnext:has(> .pn-sum)`: padding 10 12, a 34 pt disc, title over a one-line detail, and «Mostra».
    private struct SummaryCard: View {
        let summary: MenuPanelHero.Summary
        let dispatch: @Sendable (MenuPanelAction) -> Void
        @Environment(\.colorScheme) private var scheme

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 18, style: .circular)
            let calm = summary.icon == .calm
            let tint = calm ? RGBA(48, 164, 108, 1) : RGBA(10, 122, 255, 1)
            HStack(spacing: 11) {
                Group { if calm { PanelSVGGlyph.check(size: 15) } else { PanelSVGGlyph.document(size: 15) } }
                    .foregroundStyle((calm ? BeepbarStyle.Tokens.okInk : BeepbarStyle.Tokens.newInk).color)
                    .frame(width: 34, height: 34)
                    .background((calm ? BeepbarStyle.Tokens.okBackground : BeepbarStyle.Tokens.newBackground).color, in: Circle())
                VStack(alignment: .leading, spacing: 3) {
                    Text(summary.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(BeepbarStyle.Tokens.label.color).lineLimit(2).cssLineHeight(17 / 13, size: 13)
                    Text(summary.subtitle).font(.system(size: 11.5)).foregroundStyle(BeepbarStyle.Tokens.secondary.color).lineLimit(1).truncationMode(.tail).cssLineHeight(15 / 11.5, size: 11.5)
                }.frame(maxWidth: .infinity, alignment: .leading)
                if let button = summary.button {
                    PanelExpandButton(title: button, tinted: false, horizontal: 14, fillsRow: false) { dispatch(.openNews) }
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(LinearGradient(colors: [tint.with(alpha: calm ? 0.12 : 0.11).color, tint.with(alpha: 0.03).color], startPoint: .topLeading, endPoint: .bottomTrailing), in: shape)
            .background(BeepbarStyle.Tokens.fill.color, in: shape)
            .overlay(shape.strokeBorder(BeepbarStyle.Tokens.hair.color, lineWidth: BeepbarStyle.hairline))
        }
    }
}

/// The hero's top-right glow (`radial-gradient(110% 120% at 100% 0%, var(--ct), transparent 62%)`):
/// an ellipse reaching 62 % of 1.1 widths and 1.2 heights from the top-right corner.
private struct HeroGlow: View {
    let colour: RGBA
    var body: some View {
        Canvas { context, size in
            var layered = context
            layered.translateBy(x: size.width, y: 0)
            layered.scaleBy(x: size.width * 1.1, y: size.height * 1.2)
            layered.fill(Path(CGRect(x: -1, y: -1, width: 2, height: 2)), with: .radialGradient(
                Gradient(stops: [.init(color: colour.color, location: 0), .init(color: colour.with(alpha: 0).color, location: 0.62)]),
                center: .zero, startRadius: 0, endRadius: 1))
        }
    }
}

// MARK: - Expanded detail (.pex)

/// `.pxbtn`: the expansion's 28 pt capsule («N file nuovi», «Apri corso ›», «Mostra»).
struct PanelExpandButton: View {
    let title: String
    /// `.pxbtn.nw`: blue, with a page glyph (the new files).
    var tinted = false
    var chevron = false
    var horizontal: CGFloat = 10
    var fillsRow = true
    var help: String? = nil
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if tinted { PanelSVGGlyph.document(size: 12) }
                Text(title).font(.system(size: 12, weight: .medium)).lineLimit(1)
                if chevron {
                    PanelSVGGlyph.chevron(size: 10).foregroundStyle(BeepbarStyle.Tokens.secondary.color).offset(x: hovering ? 2 : 0)
                }
            }
            .foregroundStyle(tinted ? (hovering ? .white : BeepbarStyle.Tokens.newInk.color) : BeepbarStyle.Tokens.label.color)
            .padding(.horizontal, horizontal).frame(maxWidth: fillsRow ? .infinity : nil).frame(height: 28)
            .background(tinted ? (hovering ? BeepbarStyle.Tokens.new : BeepbarStyle.Tokens.newBackground).color
                               : (hovering ? BeepbarStyle.Tokens.selectionStrong : BeepbarStyle.Tokens.fill2).color, in: Capsule())
        }
        .buttonStyle(ComponentPressStyle(scale: 0.97)).onHover { hovering = $0 }
        .motionAnimation(BeepbarStyle.Motion.hover(hovering), value: hovering).componentFocus(14)
        .help(help ?? title)
    }
}

/// `.pexc`: what a course offers once opened in place: the status line, the play capsule with «In
/// aula» (or sign-in, «Tutte le N lezioni fatte», the new files, «Niente di nuovo»), then the files
/// button and «Apri corso».
struct PanelExpandedContent: View {
    let card: MenuPanelCard
    var undoShown = false
    let dispatch: @Sendable (MenuPanelAction) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !card.statusLine.isEmpty {
                Text(card.statusLine).font(.system(size: 11)).foregroundStyle(BeepbarStyle.Tokens.secondary.color)
                    .lineLimit(1).padding(.horizontal, 2).frame(height: 11 * 1.35)
            }
            HStack(spacing: 6) {
                action
                switch card.mark {
                case .mark(let label, let action)?: ComponentMarkButton(ticks: undoShown) { dispatch(action) }.help(label).accessibilityLabel(label)
                case .undo(let label, let action)?: ComponentMarkButton(undo: true) { dispatch(action) }.help(label).accessibilityLabel(label)
                case nil: EmptyView()
                }
            }
            HStack(spacing: 6) {
                if card.files > 0, !isFilesOnly {
                    PanelExpandButton(title: card.filesTitle, tinted: true, help: card.filesLabel) { dispatch(.openCourseFiles(card.id)) }
                }
                PanelExpandButton(title: tr("Apri corso", "Open course"), chevron: true, help: card.openLabel) { dispatch(.openCourse(card.id)) }
            }
        }
    }

    private var isFilesOnly: Bool { if case .files = card.action { true } else { false } }

    @ViewBuilder private var action: some View {
        switch card.action {
        case .play(let title, let detail, let label, let action):
            ComponentPlayButton(title: title, detail: detail, hueIndex: card.hueIndex) { dispatch(action) }.help(label).accessibilityLabel(label)
        case .signIn(let title):
            ComponentPlayButton(title: title, hueIndex: card.hueIndex, loginRequired: true) { dispatch(.signInPolimi) }
        case .done(let text): ComponentDoneSummary(title: text).frame(maxWidth: .infinity, alignment: .leading)
        case .course(let title): ComponentButton(title: title, systemImage: "book") { dispatch(.openCourse(card.id)) }
        case .files(let title): ComponentFilesAction(title: title) { dispatch(.openCourseFiles(card.id)) }
        case .nothing(let text): ComponentDoneSummary(title: text, muted: true).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - List row (.prow)

/// One 44 pt row: art, name with the «1 nuova» chip, «N da guardare» and the status word, the
/// histogram or pie, the chevron. The row opens in place; on hover the histogram gives way to a
/// round play button (`.pqp`).
struct PanelCourseRow: View {
    let card: MenuPanelCard
    let open: Bool
    var undoShown = false
    let toggle: () -> Void
    let dispatch: @Sendable (MenuPanelAction) -> Void
    @State private var hovering = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            header
            PanelAccordion(open: open) {
                PanelExpandedContent(card: card, undoShown: undoShown, dispatch: dispatch)
                    .padding(.horizontal, 8).padding(.bottom, 10)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .circular))
        .modifier(OpenSurface(open: open, hueIndex: card.hueIndex, scheme: scheme))
        .motionAnimation(BeepbarStyle.Motion.selection, value: open)
    }

    private var header: some View {
        let hasViz = card.progress != nil
        return Button(action: toggle) {
            HStack(spacing: 10) {
                CourseTileIcon(abbreviation: card.abbreviation, hueIndex: card.hueIndex, courseID: card.id, size: 28, cornerRadius: 8, cornerStyle: .circular, showsLabel: false)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(card.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(BeepbarStyle.Tokens.label.color)
                            .lineLimit(1).frame(height: 16)
                        if card.newLessons > 0 { PanelNewChip(count: card.newLessons).layoutPriority(1) }
                    }
                    HStack(spacing: 7) {
                        Text(card.meta).lineLimit(1)
                        if let status = card.status { PanelStatusWord(status: status) }
                    }
                    .font(.system(size: 11)).monospacedDigit().foregroundStyle(BeepbarStyle.Tokens.secondary.color).frame(height: 14)
                }.frame(maxWidth: .infinity, alignment: .leading)
                if let progress = card.progress {
                    PanelRowViz(progress: progress, hueIndex: card.hueIndex, label: card.progressLabel)
                        // `.prow:hover .pmv:has(.phist,.pie){opacity:0}` while the quick play is offered.
                        .opacity(hovering && card.quickPlay != nil && !open ? 0 : 1)
                        .motionAnimation(BeepbarStyle.Motion.Curve.css.animation(0.15), value: hovering)
                }
                PanelSVGGlyph.chevron(size: 12).foregroundStyle(BeepbarStyle.Tokens.tertiary.color)
                    .rotationEffect(.degrees(open ? 90 : 0)).offset(x: hovering && !open && !reduceMotion ? 2 : 0)
                    .motionAnimation(BeepbarStyle.Motion.selection, value: open)
                    .motionAnimation(BeepbarStyle.Motion.ease(0.25), value: hovering)
            }
            .padding(.leading, 8).padding(.trailing, 10).frame(height: 44)
            .background(hovering && !open ? BeepbarStyle.Tokens.fill.color : .clear, in: RoundedRectangle(cornerRadius: 14, style: .circular))
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .circular))
        }
        .buttonStyle(ComponentPressStyle(scale: 0.97)).componentFocus(14)
        .accessibilityLabel(open ? tr("Chiudi \(card.abbreviation) · \(card.meta)", "Close \(card.abbreviation) · \(card.meta)")
                                 : card.opensCourseDirectly ? card.openLabel : tr("Mostra le azioni di \(card.abbreviation) · \(card.meta)", "Show \(card.abbreviation) actions · \(card.meta)"))
        .accessibilityAddTraits(open ? .isSelected : [])
        .overlay(alignment: .trailing) {
            if let quick = card.quickPlay {
                Button { dispatch(quick.action) } label: {
                    PanelSVGGlyph.play(size: 10).offset(x: 0.5).foregroundStyle(.white).frame(width: 26, height: 26)
                        .background(CoursePalette.hues[card.hueIndex].light.color, in: Circle())
                }.buttonStyle(ComponentPressStyle(scale: 0.92)).componentFocus(13)
                    .help(quick.label).accessibilityLabel(quick.label)
                    .opacity(hovering && !open ? 1 : 0)
                    .motionAnimation(BeepbarStyle.Motion.Curve.css.animation(0.15), value: hovering && !open)
                    .scaleEffect(reduceMotion || (hovering && !open) ? 1 : 0.7)
                    .motionAnimation(BeepbarStyle.Motion.spring(0.3), value: hovering && !open)
                    .allowsHitTesting(hovering && !open)
                    .accessibilityHidden(!hovering || open)
                    .padding(.trailing, 32)
            }
        }
        .onHover { hovering = $0 }
        .motionAnimation(BeepbarStyle.Motion.hover(hovering), value: hovering)
    }

    /// `.prow.xo`: the opened row carries the course's wash and the hairline.
    private struct OpenSurface: ViewModifier {
        let open: Bool
        let hueIndex: Int
        let scheme: ColorScheme
        func body(content: Content) -> some View {
            if open { content.panelSurface(hueIndex: hueIndex, radius: 14, scheme: scheme) } else { content }
        }
    }
}

/// `.pnw`: «1 nuova», a 16 pt blue chip with a 5 pt dot.
struct PanelNewChip: View {
    let count: Int
    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(BeepbarStyle.Tokens.new.color).frame(width: 5, height: 5)
            Text(ComponentMaterialChips.newLessonsText(count)).font(.system(size: 10, weight: .bold)).lineLimit(1)
        }
        .foregroundStyle(BeepbarStyle.Tokens.newInk.color).padding(.leading, 5).padding(.trailing, 6).frame(height: 16)
        .background(BeepbarStyle.Tokens.newBackground.color, in: RoundedRectangle(cornerRadius: 8, style: .circular)).fixedSize()
    }
}

/// `.pn2 .sw`: the status as a 6 pt dot and its word, 11 pt, medium.
struct PanelStatusWord: View {
    let status: ProgressStatus
    var body: some View {
        HStack(spacing: 4) {
            StatusDot(token: status.dot)
            Text(status.word).font(.system(size: 11, weight: .medium)).lineLimit(1)
        }.fixedSize().accessibilityElement(children: .combine)
    }
}

/// `.pmv`: 76 pt at the row's right edge, holding the histogram (18 pt tall, 1 pt gaps) or the
/// count and an 18 pt pie.
private struct PanelRowViz: View {
    let progress: MenuPanelCard.Progress
    let hueIndex: Int
    let label: String
    var body: some View {
        Group {
            switch progress {
            case .histogram(let lessons):
                ProgressHistogram(lessons: lessons, hueIndex: hueIndex, height: 18, barSpacing: 1, barRadius: 1, newStyle: .tint)
            case .pie(let fraction, let count):
                HStack(spacing: 6) {
                    Text(count).font(.system(size: 11)).monospacedDigit().foregroundStyle(BeepbarStyle.Tokens.secondary.color).lineLimit(1)
                    ProgressPie(fraction: fraction, hueIndex: hueIndex, size: 18)
                }.frame(maxWidth: .infinity, alignment: .trailing)
            }
        }.frame(width: 76).accessibilityLabel(label)
    }
}

// MARK: - Grid tile (.ptw)

/// One grid tile: art (with the corner count) and name, «N da guardare» with the status dot, and
/// the full-width histogram or the pie with its count. Opens the detail slot under its pair.
struct PanelCourseTile: View {
    let card: MenuPanelCard
    let selected: Bool
    let toggle: () -> Void
    @State private var hovering = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button(action: toggle) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 8) {
                    CourseTileIcon(abbreviation: card.abbreviation, hueIndex: card.hueIndex, courseID: card.id, size: 28, cornerRadius: 8, cornerStyle: .circular, cornerCount: card.cornerCount, showsLabel: false)
                    Text(card.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(BeepbarStyle.Tokens.label.color).lineLimit(1)
                }
                HStack(spacing: 5) {
                    if let status = card.status { StatusDot(token: status.dot) }
                    Text(card.meta).font(.system(size: 11)).monospacedDigit().foregroundStyle(BeepbarStyle.Tokens.secondary.color).lineLimit(1)
                }.frame(height: 14)
                switch card.progress {
                case .histogram(let lessons)?:
                    ProgressHistogram(lessons: lessons, hueIndex: card.hueIndex, height: 14, barSpacing: 1, barRadius: 1, newStyle: .tint)
                case .pie(let fraction, let count)?:
                    HStack(spacing: 6) {
                        ProgressPie(fraction: fraction, hueIndex: card.hueIndex, size: 14)
                        Text(count).font(.system(size: 11)).monospacedDigit().foregroundStyle(BeepbarStyle.Tokens.secondary.color).lineLimit(1)
                    }.frame(height: 14)
                case nil: EmptyView()
                }
            }
            .padding(10).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .panelSurface(hueIndex: card.hueIndex, radius: 14, hovering: hovering,
                          selectionRing: selected ? CoursePalette.hues[card.hueIndex].light.color.opacity(0.6) : nil, scheme: scheme)
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .circular))
        }
        .buttonStyle(ComponentPressStyle(scale: 0.97)).componentFocus(14)
        .onHover { hovering = $0 }.motionAnimation(BeepbarStyle.Motion.hover(hovering), value: hovering)
        .accessibilityLabel(selected ? tr("Chiudi \(card.abbreviation) · \(card.meta)", "Close \(card.abbreviation) · \(card.meta)")
                                     : card.opensCourseDirectly ? card.openLabel : tr("Mostra le azioni di \(card.abbreviation) · \(card.meta)", "Show \(card.abbreviation) actions · \(card.meta)"))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// `.pslot.xo`: the opened tile's detail, full width under its pair, padded 12 10 10.
struct PanelTileDetail: View {
    let card: MenuPanelCard
    var undoShown = false
    let dispatch: @Sendable (MenuPanelAction) -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        PanelExpandedContent(card: card, undoShown: undoShown, dispatch: dispatch)
            .padding(.horizontal, 10).padding(.top, 12).padding(.bottom, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .panelSurface(hueIndex: card.hueIndex, radius: 14, scheme: scheme)
    }
}

// MARK: - The course list (.prows)

/// The rows or tiles, and which one is open. Scrolls past five rows (three tile rows) as the
/// mockup's `.prows.scr`: 254 pt (252 in the grid) with the last 22 pt fading out.
struct PanelCoursesView: View {
    let snapshot: MenuPanelSnapshot
    @Binding var openID: Int64?
    let dispatch: @Sendable (MenuPanelAction) -> Void
    var maxHeight: CGFloat = 560

    var body: some View {
        let grid = snapshot.layout == .grid
        // `.once`: rows beyond the sixth share the sixth's delay (`min(var(--r,0),5)`).
        let scrolls = grid ? snapshot.cards.count > 6 : snapshot.cards.count > 5
        let anyUndo = snapshot.cards.contains { if case .undo? = $0.mark { true } else { false } }
        let content = Group { if grid { gridBody(anyUndo: anyUndo) } else { listBody(anyUndo: anyUndo) } }
        if scrolls {
            ScrollView(.vertical) { content.padding(.bottom, 6) }
                .scrollIndicators(.never).scrollBounceBehavior(.basedOnSize)
                .frame(height: min(maxHeight, grid ? 252 : 254))
                // `.prows.scr`: the bottom 22 pt fade to nothing, and the box takes 6 pt less room.
                .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: max(0, 1 - 22 / min(maxHeight, grid ? 252 : 254))), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
                .padding(.bottom, -6)
        } else {
            // A short display can also run out of room with one expanded course. The
            // controller's screen budget applies here, without stretching a short panel.
            // (A ViewThatFits here looped AppKit's update-constraints pass in the hosting view.)
            content
        }
    }

    private func toggle(_ id: Int64) { openID = openID == id ? nil : id }

    /// A finished course opens its page; an already open one (just finished, say) still closes.
    private func activate(_ card: MenuPanelCard) {
        if card.opensCourseDirectly && openID != card.id { dispatch(.openCourse(card.id)) } else { toggle(card.id) }
    }

    private func listBody(anyUndo: Bool) -> some View {
        VStack(spacing: 2) {
            ForEach(Array(snapshot.cards.enumerated()), id: \.element.id) { index, card in
                PanelCourseRow(card: card, open: openID == card.id, undoShown: anyUndo, toggle: { activate(card) }, dispatch: dispatch)
                    .panelEntrance(delay: 0.33 + 0.035 * Double(min(index, 5)), duration: 0.34)
            }
        }
    }

    private func gridBody(anyUndo: Bool) -> some View {
        let pairs = stride(from: 0, to: snapshot.cards.count, by: 2).map { Array(snapshot.cards[$0..<min($0 + 2, snapshot.cards.count)]) }
        return VStack(spacing: 8) {
            ForEach(Array(pairs.enumerated()), id: \.offset) { pairIndex, pair in
                HStack(spacing: 8) {
                    ForEach(Array(pair.enumerated()), id: \.element.id) { offset, card in
                        PanelCourseTile(card: card, selected: openID == card.id, toggle: { activate(card) })
                            .panelEntrance(delay: 0.33 + 0.035 * Double(min(pairIndex * 2 + offset, 5)), duration: 0.34)
                    }
                    if pair.count == 1 { Color.clear.frame(maxWidth: .infinity) }
                }.fixedSize(horizontal: false, vertical: true)
                PanelGridAccordion(cards: pair, openID: openID, undoShown: anyUndo, dispatch: dispatch)
            }
        }
        .motionAnimation(BeepbarStyle.Motion.selection, value: openID)
    }
}

/// CSS `.pex`: height uses the 350 ms selection curve, while `.pexc` fades in 200 ms
/// and slides from -4 pt after 50 ms. Keep the content mounted until the collapse ends.
private struct PanelAccordion<Content: View>: View {
    let open: Bool
    @ViewBuilder var content: () -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        PanelAccordionLayout(progress: open ? 1 : 0) {
            content()
                .opacity(open ? 1 : 0)
                .motionAnimation(BeepbarStyle.Motion.Curve.css.animation(0.2, delay: open ? 0.05 : 0), value: open)
                .offset(y: open || reduceMotion ? 0 : -4)
                .motionAnimation(BeepbarStyle.Motion.Curve.slide.animation(0.35, delay: open ? 0.05 : 0), value: open)
        }
        .motionAnimation(BeepbarStyle.Motion.selection, value: open)
        .clipped().allowsHitTesting(open).accessibilityHidden(!open)
    }
}

private struct PanelAccordionLayout: Layout {
    var progress: Double
    var animatableData: Double { get { progress } set { progress = newValue } }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = subviews.first?.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)) ?? .zero
        return CGSize(width: size.width, height: max(0, size.height * progress))
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: nil))
    }
}

private struct PanelGridAccordion: View {
    let cards: [MenuPanelCard]
    let openID: Int64?
    let undoShown: Bool
    let dispatch: @Sendable (MenuPanelAction) -> Void
    @State private var lastID: Int64?
    var body: some View {
        let selected = cards.first { $0.id == openID }
        let remembered = cards.first { $0.id == lastID } ?? cards.first
        if let card = selected ?? remembered {
            PanelAccordion(open: selected != nil) {
                PanelTileDetail(card: card, undoShown: undoShown, dispatch: dispatch)
            }
            // Cancel the stack gap for a closed (zero-height) slot.
            .padding(.top, selected == nil ? -8 : 0)
            .onChange(of: selected?.id, initial: true) { _, id in if let id { lastID = id } }
        }
    }
}
