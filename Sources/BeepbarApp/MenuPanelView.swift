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

    var body: some View {
        VStack(alignment: .leading, spacing: PanelMetrics.panel.gap) {
            header
            if let banner = snapshot.banner {
                ComponentPanelBanner(title: banner.title, detail: banner.subtitle, actionTitle: banner.button) { dispatch(banner.action) }
                    .accessibilityIdentifier("menu-panel-banner")
            }
            if let countdown = snapshot.polimiCountdown {
                Text(countdown).font(.caption).foregroundStyle(BeepbarStyle.Tokens.secondary.color)
                    .accessibilityIdentifier("menu-panel-polimi-countdown")
            }
            labelRow
            cards
            footer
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
            ComponentStatusIcon(kind: statusKind)
            HStack(alignment: .firstTextBaseline, spacing: PanelMetrics.headerSubtitle.gap) {
                Text(snapshot.header.title).font(.system(size: PanelMetrics.headerTitle.font, weight: .semibold))
                    .foregroundStyle(BeepbarStyle.Tokens.label.color).lineLimit(1).layoutPriority(1)
                Text(snapshot.header.subtitle).font(.system(size: PanelMetrics.headerSubtitle.font))
                    .foregroundStyle(BeepbarStyle.Tokens.secondary.color).lineLimit(1).truncationMode(.tail)
            }.frame(maxWidth: .infinity, alignment: .leading)
            headerButton
        }
        .padding(PanelMetrics.headerPadding)
        .frame(height: PanelMetrics.header.height)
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
            IconButton(systemImage: "arrow.triangle.2.circlepath", label: snapshot.header.buttonLabel) { dispatch(.synchronize) }
                .disabled(!enabled).help(snapshot.header.buttonLabel).accessibilityIdentifier("menu-panel-sync")
        case .stop:
            IconButton(systemImage: "stop.fill", label: snapshot.header.buttonLabel) { dispatch(.stopSync) }
                .help(snapshot.header.buttonLabel).accessibilityIdentifier("menu-panel-stop")
        case .primary(let symbol):
            IconButton(systemImage: symbol, label: snapshot.header.buttonLabel) { dispatch(.primary) }
                .help(snapshot.header.buttonLabel).accessibilityIdentifier("menu-panel-primary")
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
            ScrollView(.vertical) {
                Group {
                    if snapshot.layout == .grid {
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: PanelMetrics.cards.gap, alignment: .top), GridItem(.flexible(), spacing: PanelMetrics.cards.gap, alignment: .top)],
                                  spacing: PanelMetrics.cards.gap) {
                            ForEach(snapshot.cards) { MenuPanelCardView(card: $0, grid: true, dispatch: dispatch) }
                        }
                    } else {
                        LazyVStack(spacing: PanelMetrics.cards.gap) {
                            ForEach(snapshot.cards) { MenuPanelCardView(card: $0, grid: false, dispatch: dispatch) }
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
    let dispatch: @Sendable (MenuPanelAction) -> Void

    var body: some View {
        ComponentPanelCard(hueIndex: card.hueIndex) {
            nameRow
            if let progress = card.progress { progressRow(progress) }
            actionRow
        }
    }

    private var nameRow: some View {
        HStack(spacing: PanelMetrics.cardHead.gap) {
            Button { dispatch(.openCourse(card.id)) } label: {
                HStack(spacing: PanelMetrics.cardHead.gap) {
                    CourseTileIcon(abbreviation: card.abbreviation, hueIndex: card.hueIndex, courseID: card.id, size: PanelMetrics.cardTile.width,
                                   cornerRadius: PanelMetrics.cardTile.radius, cornerCount: card.cornerCount)
                    VStack(alignment: .leading, spacing: PanelMetrics.cardName.gap) {
                        Text(card.title).font(.system(size: PanelMetrics.cardName.font, weight: .semibold))
                            .foregroundStyle(BeepbarStyle.Tokens.label.color).lineLimit(1)
                        Text(card.meta).font(.system(size: PanelMetrics.cardMeta.font))
                            .foregroundStyle(BeepbarStyle.Tokens.secondary.color).lineLimit(1)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.contentShape(Rectangle())
            }.buttonStyle(ComponentPressStyle(scale: 0.985)).help(card.name).accessibilityLabel(card.openLabel)
            // The board splits the chips: new lessons beside the name (`.rec`), the files chip
            // at the end of the progress row (`.ppl .fl`).
            if !grid, card.newLessons > 0 {
                ComponentMaterialChips(newLessons: card.newLessons, files: 0)
            }
            Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
                .frame(width: PanelMetrics.chevron.width, height: PanelMetrics.chevron.height)
                .foregroundStyle(BeepbarStyle.Tokens.tertiary.color).accessibilityHidden(true)
        }
        .frame(height: PanelMetrics.cardHead.height)
    }

    @ViewBuilder private func progressRow(_ progress: MenuPanelCard.Progress) -> some View {
        HStack(spacing: PanelMetrics.progressRow.gap) {
            switch progress {
            case .histogram(let lessons):
                ProgressHistogram(lessons: lessons, hueIndex: card.hueIndex).accessibilityLabel(card.progressLabel)
            case .pie(let fraction, let count):
                ProgressPie(fraction: fraction, hueIndex: card.hueIndex).accessibilityLabel(card.progressLabel)
                Text(count).font(.system(size: 11)).monospacedDigit().foregroundStyle(BeepbarStyle.Tokens.secondary.color).lineLimit(1)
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
            case .files(let title):
                ComponentFilesAction(title: title) { dispatch(.openCourseFiles(card.id)) }
            case .nothing(let text):
                ComponentDoneSummary(title: text, muted: true).frame(maxWidth: .infinity, alignment: .leading)
            }
            switch card.mark {
            case .mark(let label, let action)?:
                if grid { ComponentCompactMark(label: label) { dispatch(action) } }
                else { ComponentMarkButton { dispatch(action) }.help(label).accessibilityLabel(label) }
            case .undo(let label, let action)?:
                if grid { ComponentCompactMark(undo: true, label: label) { dispatch(action) } }
                else { ComponentMarkButton(undo: true) { dispatch(action) }.help(label).accessibilityLabel(label) }
            case nil:
                EmptyView()
            }
        }
    }
}
