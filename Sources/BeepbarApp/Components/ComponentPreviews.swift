import BeepbarCore
import SwiftUI

#if DEBUG
/// Shared synthetic examples for the gallery and every Xcode preview. Nothing reads a controller.
enum ComponentSample: String, CaseIterable {
    case courseIcon, statusIcon, row, swatches, viewToggle, materialChips, doneSummary, cover, brandTile, quickLook, videoMenu, nextCard
    case button, playButton, iconButton, tileButton, segment, tabs, checkbox, radio, toggle, popup, field, search, link
    case pill, countBadge, courseBadge, cornerBadge, videoChip, markButton, avatar, fileIcon, disclosure, keycaps
    case dot, status, histogram, pie, progress, track, scrubber, playerBar
    case courseTile, lessonRow, fileRow, surface, paneHeader, tableHeader, tableFooter, groupHeader, formRow
    case choice, option, resolution, calm, selection, warning, steps, tree, resume, sheet, alert, toast, menu, keySheet, scrim

    var page: Int {
        switch self {
        case .courseIcon, .statusIcon, .row, .swatches, .viewToggle, .materialChips, .doneSummary, .cover, .brandTile, .quickLook, .videoMenu, .nextCard: 8
        case .button, .playButton, .iconButton, .tileButton, .segment, .tabs, .checkbox, .radio, .toggle, .popup, .field, .search, .link: 3
        case .pill, .countBadge, .courseBadge, .cornerBadge, .videoChip, .markButton, .avatar, .fileIcon, .disclosure, .keycaps, .dot, .status, .histogram, .pie, .progress, .track, .scrubber, .playerBar: 4
        case .courseTile, .lessonRow, .fileRow, .surface, .paneHeader, .tableHeader, .tableFooter, .groupHeader, .formRow, .choice, .option: 5
        case .resolution, .calm, .selection, .warning, .steps, .tree, .resume: 6
        case .sheet, .alert, .toast, .menu, .keySheet, .scrim: 7
        }
    }
}

/// The same component drawn in light and dark, one preview per reusable public primitive.
struct ComponentPreviewPair: View {
    let sample: ComponentSample
    var body: some View {
        VStack(spacing: 0) {
            ForEach([ColorScheme.light, .dark], id: \.self) { scheme in
                ComponentSampleView(sample: sample).padding(24).frame(width: sample == .keySheet ? 1000 : sample == .quickLook ? 840 : 760)
                    .foregroundStyle(BeepbarStyle.Tokens.label.color)
                    .background(scheme == .dark ? RGBA(hex: 0x24242c).color : RGBA(hex: 0xf6f6fa).color)
                    .environment(\.colorScheme, scheme)
            }
        }
    }
}

/// Gallery pages keep the component samples at their CSS sizes instead of scaling a page mockup.
struct ComponentGalleryContent: View {
    let page: Int
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ForEach(ComponentSample.allCases.filter { $0.page == page }, id: \.self) { sample in
                VStack(alignment: .leading, spacing: 6) {
                    Text(tr(sample.rawValue, sample.rawValue)).font(.system(size: 11, weight: .semibold)).foregroundStyle(BeepbarStyle.Tokens.secondary.color)
                    ComponentSampleView(sample: sample)
                }
            }
        }
    }
}

/// Prototype copy is resolved on each body evaluation so switching language also updates previews.
struct ComponentSampleView: View {
    let sample: ComponentSample
    @State private var selection = "todo"
    @State private var tab = "general"
    @State private var on = true
    @State private var text = ""
    @State private var progress = 0.62
    @State private var page = 0

    @ViewBuilder var body: some View {
        switch sample {
        case .courseIcon: CourseTileIcon(abbreviation: "NAML", hueIndex: 1)
        case .statusIcon: HStack { ComponentStatusIcon(kind: .ok); ComponentStatusIcon(kind: .warning); ComponentStatusIcon(kind: .offline); ComponentStatusIcon(kind: .progress(0.62)) }
        case .row: ComponentRow(title: "Homework 3.ipynb", subtitle: tr("Modificato sul Mac", "Edited on Mac")) { ComponentFileIcon(fileExtension: "ipynb") } trailing: { Pill(text: tr("Da risolvere", "To resolve"), style: .warning) }
        case .swatches: ComponentSwatches(selected: 1)
        case .viewToggle: ComponentViewToggle(grid: $on)
        case .materialChips: ComponentMaterialChips(newLessons: 1, files: 3)
        case .doneSummary: ComponentDoneSummary(title: tr("Tutte le 12 lezioni fatte", "All 12 lessons done"))
        case .cover: ComponentCourseCover(title: "Numerical Analysis for Machine Learning", detail: tr("10 da guardare · ~15 h", "10 to watch · ~15 h")) { ComponentPlayButton(title: tr("Riprendi la lezione 15", "Resume lesson 15"), variant: .cover) }
        case .brandTile: HStack { ComponentBrandTile(); ComponentBrandTile(small: true) }
        case .quickLook: ComponentQuickLook(title: "Lecture 15 - Gradient descent.pdf", subtitle: tr("Pagina 1 di 3", "Page 1 of 3"), pages: 3, selectedPage: $page) { Color.white.overlay(Text("Gradient descent").foregroundStyle(.black)) }
        case .videoMenu: ComponentVideoMenu(heading: tr("Audio migliorato", "Enhanced audio"), items: [.init(id: "off", title: tr("Spento", "Off"), checked: false), .init(id: "level", title: tr("Voce livellata", "Leveled voice"), checked: true), .init(id: "isolated", title: tr("Voce isolata", "Isolated voice"), checked: false)])
        case .nextCard: ComponentNextCard(title: tr("Lezione 16 · Adam and adaptive methods", "Lesson 16 · Adam and adaptive methods"), subtitle: tr("Prossima", "Next"))
        case .button:
            HStack(spacing: 8) {
                ComponentButton(title: tr("Annulla", "Cancel"))
                ComponentButton(title: tr("Segna come fatte", "Mark as done"), systemImage: "checkmark", kind: .primary)
                ComponentButton(title: tr("Riprendi", "Resume"), kind: .course(1))
                ComponentButton(title: tr("Elimina", "Delete"), kind: .destructive)
                ComponentButton(title: tr("Altro", "More"), kind: .ghost)
                ComponentButton(title: tr("Continua", "Continue"), large: true).disabled(true)
            }
        case .playButton:
            HStack {
                ComponentPlayButton(title: tr("Riprendi", "Resume"), detail: "62%")
                ComponentPlayButton(title: tr("Riprendi", "Resume"), variant: .cover)
                ComponentPlayButton(title: tr("In aula", "In class"), variant: .coverGlass)
            }
        case .iconButton: HStack {
            IconButton(systemImage: "play.fill", label: tr("Riproduci", "Play")) {}
            IconButton(systemImage: "bookmark.fill", label: tr("Watchlist", "Watchlist"), isOn: true) {}
            IconButton(systemImage: "trash", label: tr("Elimina", "Delete"), role: .destructive) {}
        }
        case .tileButton: ComponentTileButton(symbol: "gearshape", label: tr("Impostazioni", "Settings"))
        case .segment: ComponentSegment(items: [.init(id: "todo", title: tr("Da fare", "To do")), .init(id: "all", title: tr("Tutte", "All"), count: 24)], selection: $selection).fixedSize()
        case .tabs: ComponentTabs(items: [.init(id: "general", title: tr("Generali", "General"), symbol: "gearshape"), .init(id: "sync", title: tr("Sincronizzazione", "Sync"), symbol: "arrow.triangle.2.circlepath"), .init(id: "lessons", title: tr("Lezioni", "Lessons"), symbol: "play.rectangle")], selection: $tab)
        case .checkbox: HStack { DoneCheckbox(isDone: on, label: tr("Segna come fatta", "Mark as done")) { on.toggle() }; DoneCheckbox(isDone: false, label: tr("Da fare", "To do")) {} }
        case .radio: HStack { ComponentRadio(selected: true); ComponentRadio(selected: false) }
        case .toggle: HStack { ComponentToggle(label: tr("Automaticamente", "Automatically"), isOn: $on); ComponentToggle(label: tr("Spento", "Off"), isOn: .constant(false)) }
        case .popup: ComponentPopup(title: "NAML")
        case .field: HStack { ComponentField(label: tr("Titolo", "Title"), text: $text); ComponentField(label: tr("Rinomina", "Rename"), text: .constant("Problem set 8.pdf"), renaming: true) }
        case .search: ComponentSearch(text: $text)
        case .link: ComponentLink(title: tr("Mostra nel Finder", "Show in Finder"))
        case .pill: HStack { Pill(text: tr("Nuovo", "New"), style: .new); Pill(text: tr("Aggiornato", "Updated")); Pill(text: tr("Da risolvere", "To resolve"), style: .warning) }
        case .countBadge: HStack { CountBadge(count: 3); CountBadge(count: 2, style: .warning) }
        case .courseBadge: CourseAbbreviationBadge(text: "NAML", hueIndex: 1)
        case .cornerBadge: CornerCountBadge(count: 1)
        case .videoChip: HStack { ComponentVideoChip(title: "1×"); ComponentVideoChip(title: tr("Segna come fatta", "Mark as done"), symbol: "checkmark"); ComponentVideoChip(title: tr("Fatta", "Done"), symbol: "checkmark", done: true) }.padding(8).background(RGBA(hex: 0x0b0b10).color)
        case .markButton: HStack { ComponentMarkButton(); ComponentMarkButton(undo: true) }
        case .avatar: ComponentAvatar(initials: "FZ")
        case .fileIcon: HStack(spacing: 14) { ComponentFileIcon(); ComponentFileIcon(fileExtension: "zip"); ComponentFileIcon(fileExtension: "csv"); ComponentFileIcon(folder: true) }
        case .disclosure: HStack { ComponentDisclosure(label: tr("Problem set", "Problem set"), expanded: false); ComponentDisclosure(label: tr("Problem set", "Problem set"), expanded: true) }
        case .keycaps: ComponentKeycaps(keys: ["⇧", "⌘", "O"])
        case .dot: HStack { StatusDot(token: BeepbarStyle.Tokens.ok); StatusDot(token: BeepbarStyle.Tokens.warn); StatusDot(token: BeepbarStyle.Tokens.bad) }
        case .status: HStack { StatusIndicator(status: .almostCaughtUp); ComponentStatusIcon(kind: .ok); ComponentStatusIcon(kind: .warning); ComponentStatusIcon(kind: .progress(0.62)) }
        case .histogram: ProgressHistogram(lessons: StyleGallerySamples.courses[0].lessons, hueIndex: 1).frame(width: 260)
        case .pie: ProgressPie(fraction: 0.62, hueIndex: 1)
        case .progress: LessonProgressBar(fraction: 0.62, hueIndex: 1)
        case .track: ComponentProgressTrack(fraction: 0.62).frame(width: 260)
        case .scrubber: ComponentScrubber(fraction: $progress).frame(width: 320).padding(8).background(RGBA(hex: 0x0b0b10).color)
        case .playerBar: ComponentPlayerBar { IconButton(systemImage: "pause.fill", label: tr("Pausa", "Pause")) {}; ComponentScrubber(fraction: $progress); ComponentVideoChip(title: "1×"); ComponentVideoChip(title: tr("Fatta", "Done"), symbol: "checkmark", done: true) }.frame(width: 600)
        case .courseTile: CourseTile(model: StyleGallerySamples.courses[0], variant: .grid).frame(width: 360)
        case .lessonRow: VStack(spacing: 0) { ForEach(StyleGallerySamples.lessonRows.prefix(3), id: \.0.id) { row in LessonRow(model: row.0, isSelected: row.selected, isInWatchlist: row.watchlisted) } }
        case .fileRow: FileRow(model: StyleGallerySamples.fileRows[1], isSelected: true)
        case .surface: ComponentSurface { ComponentPaneHeader(title: tr("Nuovi materiali", "New materials")) { EmptyView() } }
        case .paneHeader: ComponentPaneHeader(title: tr("Da guardare", "To watch"), note: tr("dalla più recente", "newest first")) { ComponentButton(title: tr("Aggiungi", "Add"), systemImage: "plus") }
        case .tableHeader: ComponentTableHeader()
        case .tableFooter: ComponentTableFooter(text: tr("12 file · 2 cartelle", "12 files · 2 folders"))
        case .groupHeader: ComponentGroupHeader(title: tr("Questa settimana", "This week"), note: tr("3 lezioni", "3 lessons"))
        case .formRow: ComponentSurface(grouped: true) { ComponentFormRow(title: tr("Sincronizza automaticamente", "Sync automatically"), first: true) { ComponentToggle(label: tr("Sincronizza automaticamente", "Sync automatically"), isOn: $on) } }
        case .choice: ComponentChoice(title: tr("Come su WeBeep", "As on WeBeep"), subtitle: tr("Le sezioni della pagina del corso", "The sections of the course page"), selected: on) { on.toggle() }
        case .option: HStack { ComponentOption(title: tr("Mantieni la mia", "Keep mine"), subtitle: tr("La versione di WeBeep non viene scaricata", "WeBeep’s version will not be downloaded"), recommended: true); ComponentOption(title: tr("Usa la versione remota", "Use remote version"), subtitle: tr("La tua copia va nel Cestino", "Your copy goes to Trash")) }
        case .resolution: ComponentResolutionCard(title: "Homework 3.ipynb", subtitle: "NAML · I tuoi file", message: tr("L'hai modificato sul Mac e su WeBeep è arrivata una nuova versione.", "You edited it on your Mac and a new version arrived on WeBeep."), fileExtension: "ipynb") { ComponentOption(title: tr("Mantieni la mia", "Keep mine"), subtitle: tr("La versione di WeBeep non viene scaricata", "WeBeep’s version will not be downloaded"), recommended: true) }.frame(width: 300)
        case .calm: ComponentCalmRow(title: tr("3 da risolvere", "3 to resolve"), detail: tr("Scegli quale versione tenere", "Choose which version to keep"), actionTitle: tr("Mostra", "Show"))
        case .selection: ComponentSelectionBar(title: tr("2 lezioni selezionate", "2 lessons selected")) { ComponentButton(title: tr("Segna come fatte", "Mark as done"), systemImage: "checkmark", kind: .primary) }
        case .warning: ComponentWarningBanner(title: tr("Accesso Polimi scaduto", "Polimi sign-in expired"), subtitle: tr("Accedi di nuovo per riprodurre le lezioni.", "Sign in again to play lessons.")) { ComponentButton(title: tr("Accedi", "Sign in")) }
        case .steps: ComponentSteps(titles: [tr("Scegli", "Choose"), tr("Anteprima", "Preview"), tr("Sposta", "Move"), tr("Fine", "Done")], current: 1)
        case .tree: ComponentTree(heading: tr("Dopo", "After"), entries: [.init(id: "1", title: "NAML", folder: true), .init(id: "2", title: "Lecture 24 slides.pdf", moved: true), .init(id: "3", title: "Problem set 8.pdf")], organize: true)
        case .resume: ComponentResumeCard(title: "Gradient descent and momentum", subtitle: tr("Riprendi · NAML", "Resume · NAML"), detail: "62%", fraction: 0.62, abbreviation: "NAML") { ComponentPlayButton(title: tr("Riprendi", "Resume"), variant: .cover) }
        case .sheet: SheetBase(title: tr("Aggiungi una lezione da un link Webex", "Add a lesson from a Webex link"), width: 520) { ComponentField(label: tr("Link Webex", "Webex link"), text: .constant("https://politecnicomilano.webex.com/…")) } actions: { ComponentButton(title: tr("Annulla", "Cancel")); ComponentButton(title: tr("Aggiungi alla watchlist", "Add to Watchlist"), kind: .primary) }
        case .alert: ComponentAlert(title: tr("Non sincronizzare più NAML?", "Stop syncing NAML?"), message: tr("I file restano in ~/Documents/Polimi/NAML ma non arrivano più aggiornamenti. Le sue lezioni spariscono da BeepBar, tranne quelle in watchlist. Puoi riattivarlo dalla barra laterale.", "Files stay in ~/Documents/Polimi/NAML but no more updates arrive. Its lessons disappear from BeepBar, except those in Watchlist. You can turn it back on from the sidebar.")) { CourseTileIcon(abbreviation: "NAML", hueIndex: 1, size: 56, cornerRadius: 14) } actions: { ComponentButton(title: tr("Non sincronizzare", "Stop syncing"), kind: .primary); ComponentButton(title: tr("Annulla", "Cancel")) }
        case .toast: UndoBanner(text: tr("Lezione 15 segnata come fatta", "Lesson 15 marked as done")) {}
        case .menu: ComponentMenu(items: [.init(id: "preview", title: tr("Anteprima", "Preview"), shortcut: tr("Spazio", "Space")), .init(id: "open", title: tr("Apri", "Open"), shortcut: "⌘↓"), .init(id: "finder", title: tr("Mostra nel Finder", "Show in Finder"), shortcut: "⌥⌘R"), .init(id: "rename", title: tr("Rinomina", "Rename"), shortcut: "⏎", disabled: true), .init(id: "trash", title: tr("Sposta nel Cestino", "Move to Trash"), shortcut: "⌘⌫", destructive: true, separatorBefore: true)]).frame(width: 270)
        case .keySheet: ComponentKeySheet(groups: [.init(id: "everywhere", title: tr("Ovunque", "Everywhere"), rows: [.init(id: "sync", title: tr("Sincronizza ora", "Sync now"), keys: ["⌘", "R"]), .init(id: "search", title: tr("Cerca", "Search"), keys: ["⌘", "F"])]), .init(id: "files", title: tr("File", "Files"), rows: [.init(id: "preview", title: tr("Anteprima", "Preview"), keys: [tr("Spazio", "Space")])]), .init(id: "lessons", title: tr("Lezioni", "Lessons"), rows: [.init(id: "done", title: tr("Segna come fatta", "Mark as done"), keys: ["⇧", "F"])])])
        case .scrim: SheetScrim().frame(height: 32)
        }
    }
}

#Preview("button · light + dark") { ComponentPreviewPair(sample: .button) }

#Preview("playButton · light + dark") { ComponentPreviewPair(sample: .playButton) }

#Preview("iconButton · light + dark") { ComponentPreviewPair(sample: .iconButton) }

#Preview("tileButton · light + dark") { ComponentPreviewPair(sample: .tileButton) }

#Preview("segment · light + dark") { ComponentPreviewPair(sample: .segment) }

#Preview("tabs · light + dark") { ComponentPreviewPair(sample: .tabs) }

#Preview("checkbox · light + dark") { ComponentPreviewPair(sample: .checkbox) }

#Preview("radio · light + dark") { ComponentPreviewPair(sample: .radio) }

#Preview("toggle · light + dark") { ComponentPreviewPair(sample: .toggle) }

#Preview("popup · light + dark") { ComponentPreviewPair(sample: .popup) }

#Preview("field · light + dark") { ComponentPreviewPair(sample: .field) }

#Preview("search · light + dark") { ComponentPreviewPair(sample: .search) }

#Preview("link · light + dark") { ComponentPreviewPair(sample: .link) }

#Preview("pill · light + dark") { ComponentPreviewPair(sample: .pill) }

#Preview("countBadge · light + dark") { ComponentPreviewPair(sample: .countBadge) }

#Preview("courseBadge · light + dark") { ComponentPreviewPair(sample: .courseBadge) }

#Preview("cornerBadge · light + dark") { ComponentPreviewPair(sample: .cornerBadge) }

#Preview("videoChip · light + dark") { ComponentPreviewPair(sample: .videoChip) }

#Preview("markButton · light + dark") { ComponentPreviewPair(sample: .markButton) }

#Preview("avatar · light + dark") { ComponentPreviewPair(sample: .avatar) }

#Preview("fileIcon · light + dark") { ComponentPreviewPair(sample: .fileIcon) }

#Preview("disclosure · light + dark") { ComponentPreviewPair(sample: .disclosure) }

#Preview("keycaps · light + dark") { ComponentPreviewPair(sample: .keycaps) }

#Preview("dot · light + dark") { ComponentPreviewPair(sample: .dot) }

#Preview("status · light + dark") { ComponentPreviewPair(sample: .status) }

#Preview("histogram · light + dark") { ComponentPreviewPair(sample: .histogram) }

#Preview("pie · light + dark") { ComponentPreviewPair(sample: .pie) }

#Preview("progress · light + dark") { ComponentPreviewPair(sample: .progress) }

#Preview("track · light + dark") { ComponentPreviewPair(sample: .track) }

#Preview("scrubber · light + dark") { ComponentPreviewPair(sample: .scrubber) }

#Preview("playerBar · light + dark") { ComponentPreviewPair(sample: .playerBar) }

#Preview("courseTile · light + dark") { ComponentPreviewPair(sample: .courseTile) }

#Preview("lessonRow · light + dark") { ComponentPreviewPair(sample: .lessonRow) }

#Preview("fileRow · light + dark") { ComponentPreviewPair(sample: .fileRow) }

#Preview("surface · light + dark") { ComponentPreviewPair(sample: .surface) }

#Preview("paneHeader · light + dark") { ComponentPreviewPair(sample: .paneHeader) }

#Preview("tableHeader · light + dark") { ComponentPreviewPair(sample: .tableHeader) }

#Preview("tableFooter · light + dark") { ComponentPreviewPair(sample: .tableFooter) }

#Preview("groupHeader · light + dark") { ComponentPreviewPair(sample: .groupHeader) }

#Preview("formRow · light + dark") { ComponentPreviewPair(sample: .formRow) }

#Preview("choice · light + dark") { ComponentPreviewPair(sample: .choice) }

#Preview("option · light + dark") { ComponentPreviewPair(sample: .option) }

#Preview("resolution · light + dark") { ComponentPreviewPair(sample: .resolution) }

#Preview("calm · light + dark") { ComponentPreviewPair(sample: .calm) }

#Preview("selection · light + dark") { ComponentPreviewPair(sample: .selection) }

#Preview("warning · light + dark") { ComponentPreviewPair(sample: .warning) }

#Preview("steps · light + dark") { ComponentPreviewPair(sample: .steps) }

#Preview("tree · light + dark") { ComponentPreviewPair(sample: .tree) }

#Preview("resume · light + dark") { ComponentPreviewPair(sample: .resume) }

#Preview("sheet · light + dark") { ComponentPreviewPair(sample: .sheet) }

#Preview("alert · light + dark") { ComponentPreviewPair(sample: .alert) }

#Preview("toast · light + dark") { ComponentPreviewPair(sample: .toast) }

#Preview("menu · light + dark") { ComponentPreviewPair(sample: .menu) }

#Preview("keySheet · light + dark") { ComponentPreviewPair(sample: .keySheet) }

#Preview("scrim · light + dark") { ComponentPreviewPair(sample: .scrim) }

#Preview("row · light + dark") { ComponentPreviewPair(sample: .row) }

#Preview("swatches · light + dark") { ComponentPreviewPair(sample: .swatches) }

#Preview("viewToggle · light + dark") { ComponentPreviewPair(sample: .viewToggle) }

#Preview("materialChips · light + dark") { ComponentPreviewPair(sample: .materialChips) }

#Preview("doneSummary · light + dark") { ComponentPreviewPair(sample: .doneSummary) }

#Preview("cover · light + dark") { ComponentPreviewPair(sample: .cover) }

#Preview("brandTile · light + dark") { ComponentPreviewPair(sample: .brandTile) }

#Preview("quickLook · light + dark") { ComponentPreviewPair(sample: .quickLook) }

#Preview("videoMenu · light + dark") { ComponentPreviewPair(sample: .videoMenu) }

#Preview("nextCard · light + dark") { ComponentPreviewPair(sample: .nextCard) }

#Preview("courseIcon · light + dark") { ComponentPreviewPair(sample: .courseIcon) }

#Preview("statusIcon · light + dark") { ComponentPreviewPair(sample: .statusIcon) }

#endif
