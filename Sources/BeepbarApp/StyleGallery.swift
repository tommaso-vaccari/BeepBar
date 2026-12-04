import AppKit
import BeepbarCore
import SwiftUI

#if DEBUG
// A debug-only gallery of every piece of the new visual system, in light and dark, filled with the
// prototype's sample courses (NAML, AMSC, PC, NMPDE, QP). It is reached through the isolated
// preview path: `Beepbar --ui-preview --style-gallery [--gallery-scheme=dark] [--gallery-page=2]`
// (see `BeepbarApp.swift`). It touches no account, store or network: every value below is a
// literal. It is not compiled into Release builds.

/// The prototype's sample data, as the plain models the components take.
enum StyleGallerySamples {
    /// A stand-in for a course picture, drawn in code (no file, no network, no real course image):
    /// a diagonal gradient with a soft circle. Shows the `CourseTile` image case next to the
    /// colour + abbreviation fallback used by the other tiles.
    static var placeholderImage: Image {
        let size = NSSize(width: 120, height: 120)
        let ns = NSImage(size: size, flipped: false) { rect in
            NSGradient(colors: [NSColor(srgbRed: 0.98, green: 0.62, blue: 0.30, alpha: 1), NSColor(srgbRed: 0.55, green: 0.25, blue: 0.75, alpha: 1)])?
                .draw(in: rect, angle: 315)
            NSColor.white.withAlphaComponent(0.35).setFill()
            NSBezierPath(ovalIn: NSRect(x: 52, y: 44, width: 84, height: 84)).fill()
            return true
        }
        return Image(nsImage: ns)
    }

    /// One lesson per element, like the prototype's `lv`: lessons up to `done` are watched fully
    /// except the `skipped` ones (1-based, left unfinished), `partial` (1-based lesson number ->
    /// 0...1) are started, `fresh` (1-based) are new.
    private static func lessons(count: Int, done: Int, skipped: [Int] = [], partial: [Int: Double] = [:], fresh: [Int] = []) -> [LessonProgress] {
        (1...count).map { number in
            let watched = number <= done && !skipped.contains(number) ? 1.0 : (partial[number] ?? 0)
            return LessonProgress(watched: watched, isNew: fresh.contains(number) && watched < 1)
        }
    }

    private static func tile(_ id: Int64, _ abbreviation: String, _ name: String, hue: Int, _ lessons: [LessonProgress], newCount: Int) -> CourseTileModel {
        let remaining = lessons.toWatch
        let hours = Int((Double(remaining) * 100 / 60).rounded())
        let meta = remaining == 0 ? tr("Tutto visto", "All watched") : tr("\(remaining) da guardare · ~\(hours) h", "\(remaining) to watch · ~\(hours) h")
        return CourseTileModel(id: id, abbreviation: abbreviation, name: name, meta: meta, hueIndex: hue, newCount: newCount, lessons: lessons)
    }

    /// NAML violet (index 1), AMSC blue (0), PC lagoon (8), NMPDE magenta (2), QP orange (4): the
    /// colours the prototype gives them.
    ///
    /// Computed, never a `static let`: the copy goes through `tr()` and must follow a language switch.
    static var courses: [CourseTileModel] { [
        tile(1, "NAML", "Numerical Analysis for Machine Learning", hue: 1, lessons(count: 24, done: 14, partial: [15: 0.62], fresh: [24]), newCount: 1),
        tile(2, "AMSC", "Advanced Methods for Scientific Computing", hue: 0, lessons(count: 20, done: 16, skipped: [5], partial: [17: 0.38], fresh: [20]), newCount: 1),
        tile(3, "PC", "Parallel Computing", hue: 8, lessons(count: 22, done: 20), newCount: 0),
        tile(4, "NMPDE", "Numerical Methods for PDEs", hue: 2, lessons(count: 16, done: 7, skipped: [5], fresh: [16]), newCount: 1),
        tile(5, "QP", "Quantum Physics", hue: 4, lessons(count: 12, done: 12), newCount: 0),
    ] }

    static var lessonRows: [(LessonRowModel, selected: Bool, watchlisted: Bool)] { [
        (LessonRowModel(id: "naml:24", title: tr("Lezione 24 · ", "Lesson 24 · ") + "Graph neural networks", subtitle: tr("gio 3 dic · Lezione", "Thu 3 Dec · Lecture"), courseAbbreviation: "NAML", hueIndex: 1, isNew: true, meta: "1 h 42"), false, false),
        (LessonRowModel(id: "naml:15", title: tr("Lezione 15 · ", "Lesson 15 · ") + "Gradient descent and momentum", subtitle: tr("mar 11 nov · Lezione", "Tue 11 Nov · Lecture"), courseAbbreviation: "NAML", hueIndex: 1, progress: 0.62, meta: "1 h 38"), true, true),
        (LessonRowModel(id: "amsc:17", title: tr("Lezione 17 · ", "Lesson 17 · ") + "MPI collective operations", subtitle: tr("lun 24 nov · Laboratorio", "Mon 24 Nov · Lab"), courseAbbreviation: "AMSC", hueIndex: 0, progress: 0.38, meta: "1 h 52"), false, false),
        (LessonRowModel(id: "pc:20", title: tr("Lezione 20 · ", "Lesson 20 · ") + "CUDA memory model", subtitle: tr("ven 28 nov · Lezione", "Fri 28 Nov · Lecture"), courseAbbreviation: "PC", hueIndex: 8, isDone: true, meta: "1 h 45"), false, false),
        (LessonRowModel(id: "nmpde:16", title: tr("Lezione 16 · ", "Lesson 16 · ") + "Navier–Stokes", subtitle: tr("gio 3 dic · Lezione", "Thu 3 Dec · Lecture"), courseAbbreviation: "NMPDE", hueIndex: 2, isNew: true, meta: "1 h 30"), false, false),
    ] }

    static var fileRows: [FileRowModel] { [
        FileRowModel(id: "f1", name: "Problem set", fileExtension: "", modified: tr("oggi", "today"), size: "—", isFolder: true, hueIndex: 1),
        FileRowModel(id: "f2", name: "Lecture 24 - Graph neural networks.pdf", fileExtension: "pdf", modified: tr("oggi", "today"), size: tr("3,3 MB", "3.3 MB"), isNew: true),
        FileRowModel(id: "f3", name: "Problem set 8.pdf", fileExtension: "pdf", modified: tr("ieri", "yesterday"), size: "310 KB"),
        FileRowModel(id: "f4", name: "Lab 07 - Autodiff.ipynb", fileExtension: "ipynb", modified: tr("1 dic", "1 Dec"), size: "380 KB"),
        FileRowModel(id: "f5", name: "Appunti L15.md", fileExtension: "md", modified: tr("29 ott", "29 Oct"), size: "12 KB"),
    ] }
}

/// One page of the gallery in one appearance.
struct StyleGalleryPanel: View {
    let scheme: ColorScheme
    let page: Int
    var sample: ComponentSample? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(scheme == .dark ? tr("Tema scuro", "Dark") : tr("Tema chiaro", "Light"))
                .font(BeepbarStyle.font(BeepbarStyle.TypeSize.headline, .bold))
                .foregroundStyle(BeepbarStyle.Tokens.label.color)
            if let sample { ComponentSampleView(sample: sample) } else if page == 1 { pageOne } else if page == 2 { pageTwo } else { ComponentGalleryContent(page: page) }
        }
        .padding(24)
        .frame(width: page >= 7 ? 1040 : 820, alignment: .topLeading)
        .frame(minHeight: sample == nil ? 900 : 0, alignment: .topLeading)
        .background(wall)
        .environment(\.colorScheme, scheme)
    }

    /// The desktop gradient of the mockup (`--wall`), so glass has colour to pick up.
    private var wall: some View {
        let colors: [Color] = scheme == .dark
            ? [RGBA(hex: 0x203F8A).color, RGBA(hex: 0x0C0F1D).color, RGBA(hex: 0x5E2A4F).color]
            : [RGBA(hex: 0xA3BDFF).color, RGBA(hex: 0xE9EDF6).color, RGBA(hex: 0xFFC4A8).color]
        return LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    private func section<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(BeepbarStyle.font(BeepbarStyle.TypeSize.small, .semibold)).foregroundStyle(BeepbarStyle.Tokens.secondary.color)
            content()
        }
    }

    // MARK: Page 1: palette, status, progress, course tiles

    @ViewBuilder private var pageOne: some View {
        section(tr("Palette dei corsi", "Course palette")) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 5), spacing: 8) {
                ForEach(Array(CoursePalette.hues.enumerated()), id: \.offset) { _, hue in
                    HStack(spacing: 8) {
                        RoundedRectangle(cornerRadius: 9, style: .continuous).fill(hue.solid(for: scheme).color).frame(width: 30, height: 30)
                        Text(hue.name).font(BeepbarStyle.font(BeepbarStyle.TypeSize.body, .semibold)).foregroundStyle(BeepbarStyle.Tokens.label.color)
                        Spacer(minLength: 0)
                    }
                    .padding(8)
                    .background(BeepbarStyle.Tokens.surface.color, in: RoundedRectangle(cornerRadius: BeepbarStyle.Radius.tile, style: .continuous))
                    .hairlineRing(cornerRadius: BeepbarStyle.Radius.tile)
                }
            }
        }
        section(tr("Stato: pallino e parola", "Status: dot and word")) {
            HStack(spacing: 18) {
                ForEach(ProgressStatus.allCases, id: \.self) { StatusIndicator(status: $0) }
                Pill(text: tr("Nuovo", "New"), style: .new)
                Pill(text: tr("Aggiornato", "Updated"))
                Pill(text: tr("Da risolvere", "To resolve"), style: .warning)
                CountBadge(count: 3, style: .new)
                CountBadge(count: 2, style: .warning)
            }
        }
        section(tr("Avanzamento: istogramma e torta", "Progress: histogram and pie")) {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(StyleGallerySamples.courses.prefix(3)) { course in
                    HStack(spacing: 12) {
                        Text(course.abbreviation).font(BeepbarStyle.font(BeepbarStyle.TypeSize.small, .semibold)).foregroundStyle(BeepbarStyle.Tokens.label.color).frame(width: 52, alignment: .leading)
                        ProgressHistogram(lessons: course.lessons, hueIndex: course.hueIndex, height: 34, barSpacing: 3, barRadius: 3)
                        ProgressPie(fraction: course.lessons.watchedFraction, hueIndex: course.hueIndex, size: 28)
                        StatusIndicator(status: course.lessons.status)
                    }
                }
            }
        }
        section(tr("Corsi: elenco", "Courses: list")) {
            VStack(spacing: 10) { ForEach(Array(StyleGallerySamples.courses.prefix(3).enumerated()), id: \.offset) { index, course in CourseTile(model: course, variant: .list, image: index == 1 ? StyleGallerySamples.placeholderImage : nil) } }
        }
        section(tr("Corsi: griglia", "Courses: grid")) {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                ForEach(Array(StyleGallerySamples.courses.enumerated()), id: \.offset) { index, course in
                    CourseTile(model: course, variant: .grid, progress: index == 3 ? .pie : .histogram, image: index == 1 ? StyleGallerySamples.placeholderImage : nil)
                }
            }
        }
    }

    // MARK: Page 2: rows, buttons, sheet, banner, glass

    @ViewBuilder private var pageTwo: some View {
        section(tr("Lezioni", "Lessons")) {
            VStack(spacing: 0) {
                ForEach(StyleGallerySamples.lessonRows, id: \.0.id) { row in
                    LessonRow(model: row.0, isSelected: row.selected, isInWatchlist: row.watchlisted)
                }
            }
            .padding(4)
            .background(BeepbarStyle.Tokens.surface.color, in: RoundedRectangle(cornerRadius: BeepbarStyle.Radius.course, style: .continuous))
            .hairlineRing(cornerRadius: BeepbarStyle.Radius.course)
        }
        section(tr("File", "Files")) {
            VStack(spacing: 0) {
                ForEach(StyleGallerySamples.fileRows) { FileRow(model: $0, isSelected: $0.id == "f3") }
            }
            .padding(4)
            .background(BeepbarStyle.Tokens.surface.color, in: RoundedRectangle(cornerRadius: BeepbarStyle.Radius.course, style: .continuous))
            .hairlineRing(cornerRadius: BeepbarStyle.Radius.course)
        }
        section(tr("Pulsanti e barra degli strumenti", "Buttons and toolbar")) {
            HStack(spacing: 10) {
                Button(tr("Annulla", "Cancel")) {}.buttonStyle(BeepbarButtonStyle())
                Button(tr("Sincronizza ora", "Sync now")) {}.buttonStyle(BeepbarButtonStyle(kind: .primary))
                Button(tr("Riprendi", "Resume")) {}.buttonStyle(BeepbarButtonStyle(kind: .course(1)))
                Button(tr("Non sincronizzare più", "Stop syncing")) {}.buttonStyle(BeepbarButtonStyle(kind: .destructive))
                Button(tr("Altro", "More")) {}.buttonStyle(BeepbarButtonStyle(kind: .ghost))
                Button(tr("Disattivato", "Disabled")) {}.buttonStyle(BeepbarButtonStyle()).disabled(true)
            }
            HStack(spacing: 2) {
                ToolbarButton(systemImage: "arrow.triangle.2.circlepath", accessibilityLabel: tr("Sincronizza ora", "Sync now")) {}
                ToolbarButton(systemImage: "sidebar.left", accessibilityLabel: tr("Barra laterale", "Sidebar"), isOn: true) {}
                ToolbarButton(systemImage: "magnifyingglass", title: tr("Cerca", "Search"), accessibilityLabel: tr("Cerca", "Search")) {}
                ToolbarButton(systemImage: "trash", accessibilityLabel: tr("Elimina", "Delete")) {}.disabled(true)
            }
            .padding(4)
            .beepbarGlass(.capsule, kind: .floating)
            .fixedSize()
        }
        section(tr("Foglio", "Sheet")) {
            ZStack {
                SheetScrim().frame(height: 250).clipShape(RoundedRectangle(cornerRadius: BeepbarStyle.Radius.course, style: .continuous))
                SheetBase(title: tr("Non sincronizzare più «NAML»?", "Stop syncing “NAML”?"),
                          message: tr("I file già scaricati restano nella cartella; non ne arriveranno di nuovi.", "Files already downloaded stay in the folder; no new ones will arrive."),
                          width: 420) {
                    EmptyView()
                } actions: {
                    Button(tr("Annulla", "Cancel")) {}.buttonStyle(BeepbarButtonStyle())
                    Button(tr("Non sincronizzare", "Stop syncing")) {}.buttonStyle(BeepbarButtonStyle(kind: .primary))
                }
            }
        }
        section(tr("Annulla", "Undo banners")) {
            VStack(alignment: .leading, spacing: 10) {
                UndoBanner(text: tr("Lezione 15 segnata come fatta", "Lesson 15 marked as done"), icon: .done) {}
                UndoBanner(text: tr("«Problem set 8.pdf» nel Cestino · non verrà più scaricato", "“Problem set 8.pdf” in the Trash · it won't be downloaded again"), icon: .trash) {}
            }
        }
    }
}

/// The gallery window: both appearances are shown by relaunching with `--gallery-scheme=dark`, so
/// each screenshot is one appearance at the real window's size.
@MainActor enum StyleGalleryWindow {
    private static var window: NSWindow?

    static func show(arguments: [String] = ProcessInfo.processInfo.arguments) {
        let scheme: ColorScheme = arguments.contains("--gallery-scheme=dark") ? .dark : .light
        let page = arguments.first(where: { $0.hasPrefix("--gallery-page=") }).flatMap { Int($0.dropFirst("--gallery-page=".count)) } ?? 1
        let sample = arguments.first(where: { $0.hasPrefix("--gallery-component=") }).flatMap { ComponentSample(rawValue: String($0.dropFirst("--gallery-component=".count))) }
        let host = NSHostingView(rootView: StyleGalleryPanel(scheme: scheme, page: page, sample: sample))
        let size = host.fittingSize
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        window.title = tr("BeepBar · Componenti", "BeepBar · Components")
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        window.contentView = host
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        Self.window = window
        // Lets a screenshot script find the window: `screencapture -l <number>`.
        fputs("style-gallery-window \(window.windowNumber)\n", stderr)
    }
}
#endif
