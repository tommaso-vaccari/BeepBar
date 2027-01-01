import AppKit
import Combine
import SwiftUI
import BeepbarCore

// The app menus and keyboard shortcuts of the new UI (issue #337).
//
// One table, three readers. `ShellCommand.shortcut` is the only place a shortcut is written:
// - the app menus (`ShellMenuCatalog`, drawn by `BeepbarCommands`),
// - the ⌘/ sheet (`ShortcutsSheet`, rows in `ShellShortcutTable.groups`),
// - the window's own key handling (`BeepbarShellView.shortcuts`, the same commands)
// all read it, so a menu and the sheet cannot disagree. Whether an item is enabled is decided by
// `MenuCommandPolicy`, a pure function of `MenuCommandContext`.

/// A key with its modifiers, as the menus and the ⌘/ sheet show it and as SwiftUI binds it.
struct KeyCombo: Hashable, Sendable {
    enum Key: Hashable, Sendable {
        case character(Character)
        case space, returnKey, delete, escape, up, down, left, right
    }

    struct Modifiers: OptionSet, Hashable, Sendable {
        let rawValue: Int
        static let control = Modifiers(rawValue: 1)
        static let option = Modifiers(rawValue: 2)
        static let shift = Modifiers(rawValue: 4)
        static let command = Modifiers(rawValue: 8)
    }

    let key: Key
    var modifiers: Modifiers = []

    static func command(_ character: Character, _ extra: Modifiers = []) -> KeyCombo { KeyCombo(key: .character(character), modifiers: extra.union(.command)) }

    /// The modifier glyphs in Apple's order (⌃ ⌥ ⇧ ⌘), then the key: the keycaps of the ⌘/ sheet.
    var tokens: [String] { modifierTokens + [keyToken] }

    var modifierTokens: [String] {
        [(Modifiers.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")].compactMap { modifiers.contains($0.0) ? $0.1 : nil }
    }

    var keyToken: String {
        switch key {
        case .character("-"): "−"
        case .character(let character): String(character).uppercased()
        case .space: tr("Spazio", "Space")
        case .returnKey: "⏎"
        case .delete: "⌫"
        case .escape: "esc"
        case .up: "↑"
        case .down: "↓"
        case .left: "←"
        case .right: "→"
        }
    }

    /// The text a menu shows beside a title for a shortcut it does not bind (`bindsInMenu`).
    var menuGlyph: String { modifierTokens.joined() + keyToken }

    /// Only shortcuts with ⌘ are bound as menu and window key equivalents. A bare key (Space,
    /// arrows, ⏎, F, ⇧F, < >, esc) is checked before the focused view gets it, so binding it would
    /// take it from the search field and from the pages that handle it themselves (the player
    /// window, the lists): those keys stay with the views, and the menus only name them.
    var bindsInMenu: Bool { modifiers.contains(.command) }

    var keyEquivalent: KeyEquivalent {
        switch key {
        case .character(let character): KeyEquivalent(character)
        case .space: .space
        case .returnKey: .return
        case .delete: .delete
        case .escape: .escape
        case .up: .upArrow
        case .down: .downArrow
        case .left: .leftArrow
        case .right: .rightArrow
        }
    }

    var eventModifiers: EventModifiers {
        var result: EventModifiers = []
        if modifiers.contains(.control) { result.insert(.control) }
        if modifiers.contains(.option) { result.insert(.option) }
        if modifiers.contains(.shift) { result.insert(.shift) }
        if modifiers.contains(.command) { result.insert(.command) }
        return result
    }
}

/// Every action of the app menus, the toolbar and the ⌘/ sheet.
enum ShellCommand: Hashable, Sendable {
    // BeepBar
    case about, settings, checkForUpdates, quit
    // Archivio
    case syncNow, stopSync, addWebexLesson
    case preview, previewPrevious, previewNext, openWithDefaultApp, showInFinder, rename, moveToTrash
    /// ⌥⌘C on the selected file; no menu item in the mockup.
    case copyPath
    case openFolder, organizeFolders, closeWindow
    // Modifica
    case undo, selectAllToWatch, deselect, search
    // Vista
    case toggleSidebar
    /// The Lecture page's «Prossime lezioni» card (⌥⌘L).
    case toggleNextLessons
    case home, watchlist, news
    /// A synced course, by ID; its shortcut is its place in the list (⌘4 for the first).
    case openCourse(Int64)
    case lessonsToWatch, lessonsAll, materialsAll, materialsNew, materialsMine, toggleExcluded
    case appearanceAutomatic, appearanceLight, appearanceDark
    /// Vista › «Disposizione dei corsi» (Home's course pane); the checked one is `HomeLayout.current`.
    case homeLayout(HomeLayout)
    /// «Palette e colori…»: opens Settings › Aspetto (15 Dec revision).
    case paletteAndColors
    // Lezione
    case playPause, back10, forward10, faster, slower
    case audioOff, audioLeveled, audioIsolated
    case markDone, addToWatchlist, nextLesson, fullScreen, zoomIn, zoomOut, openOnWebex, copyLessonLink
    // Finestra
    case showPanel, showMainWindow, showSettings
    // Aiuto
    case tour, shortcuts, whatBeepBarCanDo, releaseNotes, privacyNotice, reportProblem
    // Navigation (toolbar and keys; no menu item in the mockup)
    case back, forward

    /// The single table of shortcuts (the prototype's `menuDefs` and `keyGroups`).
    /// Courses take ⌘4… by position (`ShellShortcutTable.courseShortcut`).
    var shortcut: KeyCombo? {
        switch self {
        case .settings: .command(",")
        case .quit: .command("q")
        case .syncNow: .command("r")
        case .stopSync: .command(".")
        case .addWebexLesson: .command("n")
        case .preview: KeyCombo(key: .space)
        case .previewPrevious: KeyCombo(key: .left)
        case .previewNext: KeyCombo(key: .right)
        case .openWithDefaultApp: KeyCombo(key: .down, modifiers: .command)
        case .showInFinder: .command("r", .option)
        case .rename: KeyCombo(key: .returnKey)
        case .moveToTrash: KeyCombo(key: .delete, modifiers: .command)
        case .openFolder: .command("o", .shift)
        case .closeWindow: .command("w")
        case .undo: .command("z")
        case .selectAllToWatch: .command("a")
        case .deselect: KeyCombo(key: .escape)
        case .search: .command("f")
        case .toggleSidebar: .command("s", .control)
        case .toggleNextLessons: .command("l", .option)
        case .home: .command("1")
        case .watchlist: .command("2")
        case .news: .command("3")
        case .playPause: KeyCombo(key: .space)
        case .back10: KeyCombo(key: .left)
        case .forward10: KeyCombo(key: .right)
        case .faster: KeyCombo(key: .character(">"))
        case .slower: KeyCombo(key: .character("<"))
        // F/Shift-F remain fullscreen in the native player; this menu chord cannot
        // consume an uppercase F typed in the shell's search field.
        case .markDone: .command("d", .shift)
        case .addToWatchlist: .command("d")
        case .nextLesson: KeyCombo(key: .right, modifiers: [.option, .command])
        case .fullScreen: KeyCombo(key: .character("f"))
        case .zoomIn: .command("+")
        case .zoomOut: .command("-")
        case .copyLessonLink: .command("c", .shift)
        case .shortcuts: .command("/")
        case .back: .command("[")
        case .forward: .command("]")
        case .copyPath: .command("c", .option)
        default: nil
        }
    }

    /// The wave 3 slice (or wave 4) that wires the command, `nil` when it already works. An item
    /// owned by a slice is in its menu, named as in the mockup, and disabled until that slice
    /// lands; its action is `ShellCommandCenter.pendingSliceAction`.
    var owner: String? {
        switch self {
        case .previewPrevious, .previewNext, .materialsAll, .materialsNew, .materialsMine:
            "3c Course · Materials"
        case .selectAllToWatch, .deselect, .lessonsToWatch, .lessonsAll: "3b Course · Lessons"
        case .undo: "3a Home (app-level undo)"
        default: nil
        }
    }

    /// The commands every build has, for the tests (courses are added by ID).
    static let fixed: [ShellCommand] = [
        .about, .settings, .checkForUpdates, .quit, .syncNow, .stopSync, .addWebexLesson,
        .preview, .previewPrevious, .previewNext, .openWithDefaultApp, .showInFinder, .rename, .moveToTrash, .copyPath,
        .openFolder, .organizeFolders, .closeWindow, .undo, .selectAllToWatch, .deselect, .search,
        .toggleSidebar, .toggleNextLessons, .home, .watchlist, .news, .lessonsToWatch, .lessonsAll, .materialsAll, .materialsNew, .materialsMine, .toggleExcluded,
        .appearanceAutomatic, .appearanceLight, .appearanceDark, .paletteAndColors,
        .homeLayout(.colonna), .homeLayout(.settimana), .homeLayout(.mosaico), .homeLayout(.semestre),
        .playPause, .back10, .forward10, .faster, .slower, .audioOff, .audioLeveled, .audioIsolated,
        .markDone, .addToWatchlist, .nextLesson, .fullScreen, .zoomIn, .zoomOut, .openOnWebex, .copyLessonLink,
        .showPanel, .showMainWindow, .showSettings, .tour, .shortcuts, .whatBeepBarCanDo, .releaseNotes, .privacyNotice, .reportProblem, .back, .forward,
    ]
}

/// The ⌘/ sheet's rows and the course shortcuts.
enum ShellShortcutTable {
    /// A row of the sheet: a label and either commands (whose shortcuts it shows, merged) or a
    /// gesture with no command (⌘-click, ⌃-click).
    struct Row: Equatable, Identifiable {
        let label: String
        let commands: [ShellCommand]
        var gesture: [String] = []
        var id: String { label }

        /// The keycaps: the commands' shortcuts merged («⌘ 1–3», «← →», «⌘ + −»), or the gesture.
        var keys: [String] {
            commands.isEmpty ? gesture : ShellShortcutTable.mergedTokens(commands.compactMap(\.shortcut))
        }
    }

    struct Group: Equatable, Identifiable {
        let title: String
        let rows: [Row]
        var id: String { title }
    }

    /// The three groups of the sheet, as the prototype's `keyGroups`.
    static var groups: [Group] {
        let click = tr("clic", "click")
        return [
            Group(title: tr("Ovunque", "Everywhere"), rows: [
                Row(label: tr("Sincronizza ora", "Sync now"), commands: [.syncNow]),
                Row(label: tr("Ferma la sincronizzazione", "Stop syncing"), commands: [.stopSync]),
                Row(label: tr("Cerca", "Search"), commands: [.search]),
                Row(label: tr("Home · Watchlist · Novità", "Home · Watchlist · What's New"), commands: [.home, .watchlist, .news]),
                Row(label: tr("Indietro", "Back"), commands: [.back]),
                Row(label: tr("Annulla", "Undo"), commands: [.undo]),
                Row(label: tr("Impostazioni", "Settings"), commands: [.settings]),
                Row(label: tr("Apri la cartella dei corsi", "Open the courses folder"), commands: [.openFolder]),
                Row(label: tr("Queste scorciatoie", "These shortcuts"), commands: [.shortcuts]),
            ]),
            Group(title: tr("File", "Files"), rows: [
                Row(label: tr("Anteprima", "Quick Look"), commands: [.preview]),
                Row(label: tr("Precedente · successivo", "Previous · next"), commands: [.previewPrevious, .previewNext]),
                Row(label: tr("Apri", "Open"), commands: [.openWithDefaultApp]),
                Row(label: tr("Rinomina", "Rename"), commands: [.rename]),
                Row(label: tr("Sposta nel Cestino", "Move to Trash"), commands: [.moveToTrash]),
                Row(label: tr("Mostra nel Finder", "Show in Finder"), commands: [.showInFinder]),
                Row(label: tr("Menu del file", "File menu"), commands: [], gesture: ["⌃", click]),
            ]),
            Group(title: tr("Lezioni", "Lessons"), rows: [
                Row(label: tr("Riproduci · pausa", "Play · pause"), commands: [.playPause]),
                Row(label: tr("Indietro · avanti 10 s", "Back · forward 10 s"), commands: [.back10, .forward10]),
                Row(label: tr("Velocità", "Speed"), commands: [.slower, .faster]),
                Row(label: tr("Segna come fatta", "Mark as done"), commands: [.markDone]),
                Row(label: tr("Aggiungi alla watchlist", "Add to Watchlist"), commands: [.addToWatchlist]),
                Row(label: tr("Schermo intero", "Full screen"), commands: [.fullScreen]),
                Row(label: tr("Zoom", "Zoom"), commands: [.zoomIn, .zoomOut]),
                Row(label: tr("Seleziona più lezioni", "Select several lessons"), commands: [], gesture: ["⌘", click]),
                Row(label: tr("Aggiungi da link Webex", "Add from Webex link"), commands: [.addWebexLesson]),
            ]),
        ]
    }

    /// Several shortcuts as one row of keycaps. Shared modifiers are written once; consecutive
    /// digits become a range («⌘ 1–3»); other keys follow each other («← →», «⌘ + −»).
    nonisolated static func mergedTokens(_ combos: [KeyCombo]) -> [String] {
        guard let first = combos.first else { return [] }
        guard combos.count > 1, combos.allSatisfy({ $0.modifiers == first.modifiers }) else {
            return combos.flatMap(\.tokens)
        }
        let keys = combos.map(\.keyToken)
        let digits = keys.compactMap { Int($0) }
        if digits.count == keys.count, digits == Array(digits[0]...(digits[0] + digits.count - 1)) {
            return first.modifierTokens + ["\(digits[0])–\(digits[digits.count - 1])"]
        }
        return first.modifierTokens + keys
    }

    /// ⌘4 for the first synced course, up to ⌘9 for the sixth; later courses have no digit.
    nonisolated static func courseShortcut(position: Int) -> KeyCombo? {
        guard (0..<6).contains(position) else { return nil }
        return .command(Character(String(position + 4)))
    }

    /// Each synced course's ⌘-digit, by its place in `unfiltered`, the full synced list the Vista
    /// menu and the window keys bind. A view showing a filtered list looks its courses up here,
    /// so a search never relabels a course with another course's digit (issue #337).
    nonisolated static func courseShortcuts(_ unfiltered: [ShellCourseLink]) -> [Int64: KeyCombo] {
        var result: [Int64: KeyCombo] = [:]
        for (position, course) in unfiltered.enumerated() {
            if let shortcut = courseShortcut(position: position) { result[course.id] = shortcut }
        }
        return result
    }

    /// The glyph each course row of the sidebar shows: `shown` may be filtered by the search, the
    /// digit always comes from the course's place in `unfiltered` (Codex review P1-4: a search for
    /// «PC» labelled it ⌘4, which opens another course).
    nonisolated static func sidebarGlyphs(shown: [ShellCourseLink], unfiltered: [ShellCourseLink]) -> [Int64: String] {
        let shortcuts = courseShortcuts(unfiltered)
        var result: [Int64: String] = [:]
        for course in shown { if let shortcut = shortcuts[course.id] { result[course.id] = shortcut.menuGlyph } }
        return result
    }

    /// The command a ⌘-digit opens: ⌘1 Home, ⌘2 Watchlist, ⌘3 Novità, ⌘4… the synced courses in
    /// sidebar order. Changed from BeepBar 2.x, where ⌘2 was Activity and ⌘3 the Watchlist.
    nonisolated static func command(forDigit digit: Int, courses: [Int64]) -> ShellCommand? {
        switch digit {
        case 1: .home
        case 2: .watchlist
        case 3: .news
        case 4...9: courses.indices.contains(digit - 4) ? .openCourse(courses[digit - 4]) : nil
        default: nil
        }
    }
}

/// What the menus' enabling depends on, as plain values (pushed from the main actor).
struct MenuCommandContext: Equatable {
    /// The configuration window is open.
    var hasWindow = false
    var needsOnboarding = false
    /// The page drawn in the window (`ShellPage.shown`), `nil` without a window.
    var page: ShellPage?
    var courses: [ShellCourseLink] = []
    var isSyncActive = false
    var canSynchronize = false
    var hasRoot = false
    var showsRecordings = false
    var canAddWebexLesson = false
    var isPlayerOpen = false
    /// Which of BeepBar's windows is key, `nil` when none is (another app is in front). Player
    /// commands need the player window key: the player scopes its keys to its own window, and
    /// ⌘− in Settings or the main window must not zoom a lecture playing behind (issue #337).
    var keyWindow: ShellWindowRole?
    /// A file is selected: in Novità today (`selectedFile`), in Materials once slice 3c lands.
    var fileSelected = false
    /// The file selected in Novità, the one «Apri» and «Mostra nel Finder» act on.
    var selectedFile: ShellSelectedFile?
    /// What can be done now to the selected file of a course's materials or of Home; nil in Novità,
    /// which only opens and reveals.
    var fileCommands: Set<ShellCommand>?
    /// A text field has the cursor: ⌘⌫ and ⌘↓ are its own (#918 A12-F01).
    var isEditingText = false
    var hasExcludedFiles = false
    /// The lecture in the player: its audio can be chosen, its Webex link asked, a next one exists.
    var canChooseAudio = false
    var canFindLessonLink = false
    var hasNextLesson = false
    var canGoForward = false
    /// Lessons selected on the open course page (slice 3b).
    var lessonsSelected = 0
    /// The course page lists every lesson («Tutte») rather than «Da fare».
    var lessonsShowAll = false
    /// The open course page's materials filter («all», «new», «mine»), for the Vista menu's check.
    var materialsFilter = "all"
    var canGoBack = false
    var language: AppLanguage = .current

    /// The course whose page is open.
    var currentCourse: ShellCourseLink? {
        guard case .course(let id)? = page else { return nil }
        return courses.first { $0.id == id }
    }
}

/// BeepBar's windows, for the menus' context (`MenuCommandContext.keyWindow`) and the
/// activation policy (`AppWindowActivation`).
enum ShellWindowRole: Hashable, Sendable {
    case main, settings, player

    /// The role of the key window, from which of BeepBar's windows is key (at most one is).
    nonisolated static func keyRole(mainIsKey: Bool, settingsIsKey: Bool, playerIsKey: Bool) -> ShellWindowRole? {
        if playerIsKey { return .player }
        if settingsIsKey { return .settings }
        if mainIsKey { return .main }
        return nil
    }
}

/// Whether a command can run now. Pure, so every rule is covered by a test.
enum MenuCommandPolicy {
    /// - Navigation needs the window past onboarding (or opens it): Home, Novità, courses; the
    ///   Watchlist also needs Recordings.
    /// - «Sincronizza ora» when a sync can start, «Ferma» only while one runs.
    /// - Lesson controls while the player window is key (not merely open behind another window).
    /// - File commands need a selected file, lesson filters a course page.
    /// - A command owned by a slice not landed yet (`ShellCommand.owner`) is disabled whatever
    ///   the context, unless `wired` says otherwise (tests check the conditions that way).
    /// Whether `command` has an action behind it now. A command without an owner always has; the
    /// lesson commands of the course page (slice 3b) have one while that page is open, and
    /// «Segna come fatta» and «Aggiungi alla watchlist» only for the lessons selected there, as
    /// the player's own versions belong to slice 3d. Anything else owned by a later slice is not.
    nonisolated static func isWired(_ command: ShellCommand, in context: MenuCommandContext) -> Bool {
        if command.owner == nil { return true }
        switch command {
        case .appearanceAutomatic, .appearanceLight, .appearanceDark, .paletteAndColors, .homeLayout: return true
        default: break
        }
        // The materials filters work with Recordings off too (the materials take the whole page).
        if case .course? = context.page, context.hasWindow, context.keyWindow != .player,
           [.materialsAll, .materialsNew, .materialsMine].contains(command) { return true }
        guard case .course? = context.page, context.hasWindow, context.showsRecordings, context.keyWindow != .player else { return false }
        switch command {
        case .selectAllToWatch, .lessonsToWatch, .lessonsAll, .materialsAll, .materialsNew, .materialsMine: return true
        case .deselect, .markDone, .addToWatchlist: return context.lessonsSelected > 0
        default: return false
        }
    }

    nonisolated static func isEnabled(_ command: ShellCommand, in context: MenuCommandContext, assumeWired: Bool = false) -> Bool {
        if !assumeWired && !isWired(command, in: context) { return false }
        let navigable = !context.needsOnboarding
        let onCourse: Bool = if case .course? = context.page { true } else { false }
        let playerKey = context.isPlayerOpen && context.keyWindow == .player
        switch command {
        case .about, .settings, .checkForUpdates, .quit, .showMainWindow, .showSettings,
             .whatBeepBarCanDo, .releaseNotes, .privacyNotice, .reportProblem:
            return true
        case .syncNow: return !context.isSyncActive && context.canSynchronize
        case .stopSync: return context.isSyncActive
        case .addWebexLesson: return navigable && context.showsRecordings && context.canAddWebexLesson
        case .previewPrevious, .previewNext:
            return context.hasWindow && context.fileSelected
        case .preview, .openWithDefaultApp, .showInFinder, .rename, .moveToTrash, .copyPath:
            guard context.hasWindow, context.fileSelected,
                  (context.fileCommands ?? [.openWithDefaultApp, .showInFinder]).contains(command) else { return false }
            // The keys that change or open a file stay with a text field, and with other windows.
            if command == .moveToTrash || command == .openWithDefaultApp {
                return !context.isEditingText && context.keyWindow != .settings
            }
            return true
        case .toggleExcluded: return context.hasWindow && onCourse && context.hasExcludedFiles
        case .audioOff, .audioLeveled, .audioIsolated: return playerKey && context.canChooseAudio
        case .nextLesson: return playerKey && context.hasNextLesson
        case .openOnWebex, .copyLessonLink: return playerKey && context.canFindLessonLink
        case .openFolder: return context.hasRoot
        case .organizeFolders: return context.hasWindow && onCourse
        case .closeWindow: return context.hasWindow
        case .undo: return context.hasWindow
        case .selectAllToWatch: return context.hasWindow && onCourse && context.showsRecordings
        case .deselect: return context.hasWindow && (context.lessonsSelected > 0 || context.fileSelected)
        case .search, .home, .news, .tour, .shortcuts, .toggleSidebar: return navigable
        case .toggleNextLessons:
            if case .lecture? = context.page { return navigable && context.hasWindow }
            return false
        case .watchlist: return navigable && context.showsRecordings
        case .openCourse(let id): return navigable && context.courses.contains { $0.id == id }
        case .lessonsToWatch, .lessonsAll: return context.hasWindow && onCourse && context.showsRecordings
        case .materialsAll, .materialsNew, .materialsMine: return context.hasWindow && onCourse
        case .appearanceAutomatic, .appearanceLight, .appearanceDark, .paletteAndColors: return true
        case .homeLayout: return context.hasWindow && context.page == .home
        case .playPause, .back10, .forward10, .faster, .slower, .fullScreen, .zoomIn, .zoomOut:
            return playerKey
        // Two owners answer «Segna come fatta» / «Aggiungi alla Watchlist»: the shown Lecture page
        // (slice 3d, main window key) and the course Lessons pane with lessons selected (slice 3b,
        // any non-player key window). Integration of #339 and #341: neither may disable the other.
        case .markDone, .addToWatchlist:
            guard navigable, context.hasWindow, context.showsRecordings else { return false }
            switch context.page {
            case .lecture?: return context.keyWindow == .main
            case .course?: return context.keyWindow != .player && context.lessonsSelected > 0
            default: return false
            }
        case .showPanel: return true
        case .back: return context.hasWindow && navigable && context.canGoBack
        case .forward: return context.hasWindow && navigable && context.canGoForward
        }
    }
}

/// One line of an app menu.
enum ShellMenuEntry: Equatable, Identifiable {
    case item(ShellMenuItem)
    /// A section title inside a menu (`.mhd`).
    case header(String)
    case separator(Int)

    var id: String {
        switch self {
        case .item(let item): "item-\(item.command)"
        case .header(let title): "header-\(title)"
        case .separator(let index): "separator-\(index)"
        }
    }
}

struct ShellMenuItem: Equatable {
    let command: ShellCommand
    let title: String
    let shortcut: KeyCombo?
    let isEnabled: Bool
    var isChecked = false
}

/// The menus the app adds, as data: `BeepbarCommands` draws them and the `--ui-preview` harness
/// lists them, from this one function.
enum ShellMenuID: String, CaseIterable, Identifiable {
    case app, file, edit, view, lesson, window, help
    var id: String { rawValue }

    /// The mockup's names. The menus macOS owns (Archivio, Modifica, Vista, Finestra, Aiuto)
    /// take the system's own title; only «Lezione» is BeepBar's menu.
    var title: String {
        switch self {
        case .app: "BeepBar"
        case .file: tr("Archivio", "File")
        case .edit: tr("Modifica", "Edit")
        case .view: tr("Vista", "View")
        case .lesson: tr("Lezione", "Lesson")
        case .window: tr("Finestra", "Window")
        case .help: tr("Aiuto", "Help")
        }
    }
}

enum ShellMenuCatalog {
    /// The entries BeepBar puts in `menu`, in the prototype's order (`menuDefs`). The system
    /// keeps its own items around them (Nascondi, Contrai, Zoom, the text editing commands).
    nonisolated static func entries(_ menu: ShellMenuID, context: MenuCommandContext) -> [ShellMenuEntry] {
        var separators = 0
        func sep() -> ShellMenuEntry { separators += 1; return .separator(separators) }
        func item(_ command: ShellCommand, _ title: String, checked: Bool = false, shortcut: KeyCombo?? = nil) -> ShellMenuEntry {
            .item(ShellMenuItem(command: command, title: title, shortcut: shortcut ?? command.shortcut,
                                isEnabled: MenuCommandPolicy.isEnabled(command, in: context), isChecked: checked))
        }
        let onCourse = context.currentCourse
        switch menu {
        case .app:
            return [item(.about, tr("Info su BeepBar", "About BeepBar")), sep(),
                    item(.settings, tr("Impostazioni…", "Settings…")), item(.checkForUpdates, tr("Cerca aggiornamenti…", "Check for Updates…")), sep(),
                    item(.quit, tr("Esci da BeepBar", "Quit BeepBar"))]
        case .file:
            return [context.isSyncActive ? item(.stopSync, tr("Ferma la sincronizzazione", "Stop Syncing")) : item(.syncNow, tr("Sincronizza ora", "Sync Now")),
                    item(.addWebexLesson, tr("Aggiungi lezione da link Webex…", "Add Lesson from Webex Link…")), sep(),
                    .header(context.selectedFile?.name ?? tr("Nessun file selezionato", "No file selected")),
                    item(.preview, tr("Anteprima", "Quick Look")),
                    item(.openWithDefaultApp, tr("Apri con l'app predefinita", "Open with Default App")),
                    item(.showInFinder, tr("Mostra nel Finder", "Show in Finder")),
                    item(.rename, tr("Rinomina…", "Rename…")),
                    item(.moveToTrash, tr("Sposta nel Cestino", "Move to Trash")), sep(),
                    item(.openFolder, onCourse.map { tr("Apri la cartella di \($0.abbreviation)", "Open \($0.abbreviation) Folder") } ?? tr("Apri la cartella dei corsi", "Open Courses Folder")),
                    item(.organizeFolders, tr("Organizza le cartelle…", "Organize Folders…"))]
        case .edit:
            return [item(.selectAllToWatch, tr("Seleziona tutte le lezioni da fare", "Select All Lessons to Watch")),
                    item(.deselect, tr("Deseleziona", "Deselect")), sep(),
                    item(.search, tr("Cerca in corsi, lezioni e file", "Search Courses, Lessons and Files"))]
        case .view:
            let page = context.page
            var entries: [ShellMenuEntry] = [
                item(.toggleSidebar, tr("Mostra/Nascondi barra laterale", "Show/Hide Sidebar")),
                item(.toggleNextLessons, LectureLayoutDefaults.nextLessonsHidden ? tr("Mostra prossime lezioni", "Show Next Lessons") : tr("Nascondi prossime lezioni", "Hide Next Lessons")), sep(),
                item(.home, tr("Home", "Home"), checked: page == .home),
                item(.watchlist, tr("Watchlist", "Watchlist"), checked: page == .watchlist),
                item(.news, tr("Novità", "What's New"), checked: page == .news), sep(),
                .header(tr("Corsi", "Courses")),
            ]
            for (position, course) in context.courses.enumerated() {
                entries.append(item(.openCourse(course.id), course.abbreviation, checked: page == .course(course.id),
                                    shortcut: .some(ShellShortcutTable.courseShortcut(position: position))))
            }
            if onCourse != nil {
                entries += [sep(), .header(tr("Lezioni", "Lessons")),
                            item(.lessonsToWatch, tr("Da fare", "To Do"), checked: !context.lessonsShowAll), item(.lessonsAll, tr("Tutte", "All"), checked: context.lessonsShowAll),
                            .header(tr("Materiali", "Materials")),
                            item(.materialsAll, tr("Tutti", "All"), checked: context.materialsFilter == "all"), item(.materialsNew, tr("Nuovi", "New"), checked: context.materialsFilter == "new"), item(.materialsMine, tr("Tuoi", "Yours"), checked: context.materialsFilter == "mine"),
                            item(.toggleExcluded, tr("Mostra i file esclusi", "Show Excluded Files"))]
            }
            // The disposition of Home's course pane: only while Home is the page, where it applies.
            if page == .home {
                entries += [sep(), .header(tr("Disposizione dei corsi", "Course Layout"))]
                    + HomeLayout.allCases.map { item(.homeLayout($0), $0.title, checked: HomeLayout.current == $0) }
            }
            entries += [sep(), .header(tr("Aspetto", "Appearance")),
                        item(.appearanceAutomatic, tr("Automatico", "Automatic"), checked: SettingsAppearance.current == "auto"),
                        item(.appearanceLight, tr("Chiaro", "Light"), checked: SettingsAppearance.current == "light"), item(.appearanceDark, tr("Scuro", "Dark"), checked: SettingsAppearance.current == "dark"),
                        item(.paletteAndColors, tr("Palette e colori…", "Palette and Colours…"))]
            return entries
        case .lesson:
            return [.header(context.isPlayerOpen ? tr("Lezione aperta nel player", "Lesson open in the player") : tr("Apri o seleziona una lezione", "Open or select a lesson")),
                    item(.playPause, tr("Riproduci · pausa", "Play · Pause")),
                    item(.back10, tr("Indietro di 10 secondi", "Back 10 Seconds")), item(.forward10, tr("Avanti di 10 secondi", "Forward 10 Seconds")),
                    item(.faster, tr("Più veloce", "Faster")), item(.slower, tr("Più lenta", "Slower")), sep(),
                    .header(tr("Audio migliorato", "Enhanced audio")),
                    item(.audioOff, tr("Spento", "Off")), item(.audioLeveled, tr("Voce livellata", "Leveled voice")), item(.audioIsolated, tr("Voce isolata", "Isolated voice")), sep(),
                    item(.markDone, tr("Segna come fatta", "Mark as Done")),
                    item(.addToWatchlist, tr("Aggiungi alla watchlist", "Add to Watchlist")),
                    item(.nextLesson, tr("Lezione successiva", "Next Lesson")), sep(),
                    item(.fullScreen, tr("Schermo intero", "Full Screen")),
                    item(.zoomIn, tr("Ingrandisci la slide", "Zoom In on Slide")), item(.zoomOut, tr("Riduci la slide", "Zoom Out of Slide")), sep(),
                    item(.openOnWebex, tr("Apri su Webex", "Open on Webex")), item(.copyLessonLink, tr("Copia il link della lezione", "Copy Lesson Link"))]
        case .window:
            return [item(.showPanel, tr("Mostra il pannello di BeepBar", "Show BeepBar Panel")), sep(),
                    item(.showMainWindow, "BeepBar", checked: context.hasWindow),
                    item(.showSettings, tr("Impostazioni", "Settings"))]
        case .help:
            return [item(.tour, tr("Tour di BeepBar", "BeepBar Tour")),
                    item(.shortcuts, tr("Scorciatoie da tastiera", "Keyboard Shortcuts")), item(.whatBeepBarCanDo, tr("Cosa può fare BeepBar", "What BeepBar Can Do")), sep(),
                    item(.releaseNotes, tr("Novità di questa versione", "What's New in This Version")),
                    item(.privacyNotice, tr("Informativa sulla privacy", "Privacy Notice")),
                    item(.reportProblem, tr("Segnala un problema…", "Report a Problem…"))]
        }
    }

    /// The commands the window binds as key equivalents: every command with a ⌘ shortcut in the
    /// menus, plus Indietro (⌘[), which the mockup has only in the toolbar and the sheet.
    nonisolated static func windowKeyCommands(context: MenuCommandContext) -> [ShellMenuItem] {
        var items = ShellMenuID.allCases.flatMap { entries($0, context: context) }.compactMap { entry -> ShellMenuItem? in
            guard case .item(let item) = entry, item.shortcut?.bindsInMenu == true else { return nil }
            return item
        }
        // Both «Sincronizza ora» and «Ferma» stay bound: the File menu shows one of them.
        let other: ShellCommand = context.isSyncActive ? .syncNow : .stopSync
        items.append(ShellMenuItem(command: other, title: "", shortcut: other.shortcut, isEnabled: MenuCommandPolicy.isEnabled(other, in: context)))
        for command: ShellCommand in [.back, .forward, .copyPath] {
            items.append(ShellMenuItem(command: command, title: "", shortcut: command.shortcut, isEnabled: MenuCommandPolicy.isEnabled(command, in: context)))
        }
        return items
    }
}

/// Runs the commands of the app menus, the window's keys and the toolbar, on the main actor.
///
/// The menus read `context`, which is pushed from the main actor whenever one of its inputs
/// changes (the controllers' publications, a window becoming key or closing), and published only
/// when it differs, so a sync's progress ticks do not rebuild the menus (principle 4).
@MainActor final class ShellCommandCenter: ObservableObject {
    static let shared = ShellCommandCenter()

    @Published private(set) var context = MenuCommandContext()
    private(set) weak var authentication: WeBeepAuthenticationController?
    private var subscriptions: Set<AnyCancellable> = []

    /// Called once at launch with the app's controller.
    func attach(_ authentication: WeBeepAuthenticationController) {
        self.authentication = authentication
        subscriptions = []
        let refresh: () -> Void = { [weak self] in self?.refreshContext() }
        // `receive(on:)` delivers after the change (objectWillChange fires before it).
        authentication.objectWillChange.receive(on: RunLoop.main).sink { _ in refresh() }.store(in: &subscriptions)
        ConfigurationWindowController.shared.routerChanges.receive(on: RunLoop.main).sink { _ in refresh() }.store(in: &subscriptions)
        // Resigning key counts too: the player commands follow the key window (`keyWindow`).
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification, NSWindow.willCloseNotification] {
            NotificationCenter.default.publisher(for: name).receive(on: RunLoop.main).sink { _ in refresh() }.store(in: &subscriptions)
        }
        refreshContext()
    }

    /// Recomputes `context`; publishes only a change.
    func refreshContext() {
        guard let authentication else { return }
        let next = Self.context(authentication: authentication, window: ConfigurationWindowController.shared)
        if next != context { context = next }
    }

    static func context(authentication: WeBeepAuthenticationController, window: ConfigurationWindowController) -> MenuCommandContext {
        let keyWindow = ShellWindowRole.keyRole(mainIsKey: window.isKey, settingsIsKey: SettingsWindowController.shared.isKey,
                                                playerIsKey: authentication.recordingsIfCreated?.isPlayerWindowKey ?? false)
        return context(authentication: authentication, router: window.router, hasWindow: window.isOpen, keyWindow: keyWindow)
    }

    /// The context for one window's router: the app menus use the app's window, the window's own
    /// keys (`BeepbarShellView`) the router they draw, so a test window gets the same rules.
    /// `keyWindow` defaults to that window: its own keys only run while it is key.
    static func context(authentication: WeBeepAuthenticationController, router: ShellRouter, hasWindow: Bool,
                        keyWindow: ShellWindowRole? = .main) -> MenuCommandContext {
        let recordings = authentication.recordingsIfCreated
        let showsRecordings = recordings?.isEnabled ?? false
        let courses = ShellLiveState.groups(authentication).synced
        let synced = Set(courses.map(\.id))
        let page = hasWindow ? ShellPage.shown(router.page, syncedCourseIDs: synced, showsRecordings: showsRecordings, lectureOwner: authentication.recordingsIfCreated?.manualLessonOwner) : nil
        let materials: ShellMaterialsSelection? = switch page {
        case .home?, .course?: router.materialsSelection
        default: nil
        }
        let selectedFile = menuSelection(page: page, activitySelection: router.selectedActivityFile) ?? materials?.file
        let next: Bool = if case .lecture(let route)? = page { recordings?.lectureModel(for: route).next != nil } else { false }
        var result = MenuCommandContext(
            hasWindow: hasWindow, needsOnboarding: authentication.needsOnboarding, page: page, courses: courses,
            isSyncActive: authentication.isSyncActive, canSynchronize: authentication.canSynchronize, hasRoot: authentication.rootURL != nil,
            showsRecordings: showsRecordings, canAddWebexLesson: recordings?.canAddManualLesson ?? false,
            isPlayerOpen: recordings?.isPlayerOpen ?? false, keyWindow: keyWindow,
            fileSelected: selectedFile != nil, selectedFile: selectedFile,
            lessonsSelected: page.map { if case .course = $0 { router.lessonSelectionCount } else { 0 } } ?? 0,
            lessonsShowAll: router.lessonsShowAll,
            materialsFilter: router.materialsFilter,
            canGoBack: router.canGoBack, language: authentication.language
        )
        result.fileCommands = materials?.commands
        result.isEditingText = router.isEditingText
        result.hasExcludedFiles = router.hasExcludedFiles
        result.canChooseAudio = recordings?.canChooseAudio ?? false
        result.canFindLessonLink = recordings?.canFindLessonLink ?? false
        result.hasNextLesson = next
        result.canGoForward = router.canGoForward
        return result
    }

    /// The file «Apri» and «Mostra nel Finder» act on: Novità's selection, and only while Novità
    /// is the page shown (Codex review P1-3), so a row selected before leaving the page is never
    /// opened from Home.
    nonisolated static func menuSelection(page: ShellPage?, activitySelection: ShellSelectedFile?) -> ShellSelectedFile? {
        page == .news ? activitySelection : nil
    }

    /// Runs `command` if the policy allows it now. Every caller (menu item, window key, toolbar)
    /// comes through here, so a key can never do what its disabled menu item would not.
    func perform(_ command: ShellCommand) {
        refreshContext()
        guard let authentication else { return }
        run(command, in: context, authentication: authentication)
    }

    /// The dispatch behind `perform`, given the context it decides with. Separate so a test can
    /// drive the real path with its own window's context and controller (Codex round 2 P1: the
    /// Novità file commands must reach `openActivityItem`). Returns the task a file command
    /// starts, so that test can await the open; `nil` for every other command.
    @discardableResult
    func run(_ command: ShellCommand, in context: MenuCommandContext, authentication: WeBeepAuthenticationController) -> Task<Void, Never>? {
        guard MenuCommandPolicy.isEnabled(command, in: context) else { return nil }
        let window = ConfigurationWindowController.shared
        switch command {
        case .about:
            NSApp.activate()
            NSApp.orderFrontStandardAboutPanel(nil)
        case .settings, .showSettings: SettingsWindowController.shared.show(authentication)
        case .privacyNotice: SettingsWindowController.shared.show(authentication, section: .privacy)
        case .checkForUpdates: UpdaterController.shared.checkForUpdates()
        case .appearanceAutomatic: SettingsAppearance.select("auto")
        case .appearanceLight: SettingsAppearance.select("light")
        case .appearanceDark: SettingsAppearance.select("dark")
        case .homeLayout(let layout): UserDefaults.standard.set(layout.rawValue, forKey: HomeLayout.storageKey)
        case .paletteAndColors: SettingsWindowController.shared.show(authentication, section: .appearance)
        // The menu bar's own quit routine, never a plain `terminate` (hard rule on quitting).
        case .quit: Task { @MainActor in await authentication.performMenuQuit() }
        case .syncNow: authentication.synchronizeNow()
        case .stopSync: authentication.cancelSynchronization()
        case .addWebexLesson:
            window.show(authentication, route: .page(.watchlist))
            window.router.addingWebexLesson = true
        case .preview, .rename, .moveToTrash, .copyPath, .toggleExcluded:
            // The page owns the file and its confirmation and Undo: the router hands it the command.
            if command == .moveToTrash, forwardedToTextView(command) { return nil }
            window.router.fileCommands.send(ShellFileCommand(command: command, fileID: context.selectedFile?.id))
        case .openWithDefaultApp, .showInFinder:
            if command == .openWithDefaultApp, forwardedToTextView(command) { return nil }
            if context.page != .news {
                window.router.fileCommands.send(ShellFileCommand(command: command, fileID: context.selectedFile?.id))
                return nil
            }
            guard let file = context.selectedFile, let request = Self.fileRequest(command, file: file) else { return nil }
            return Task { await authentication.openActivityItem(id: request.id, name: request.name, showInFinder: request.showInFinder) }
        case .openFolder: Self.revealFolder(authentication: authentication, course: context.currentCourse?.id)
        case .organizeFolders:
            if case .course(let id)? = context.page { window.router.organizingCourseID = id }
        case .closeWindow: window.close()
        case .search: window.focusSearch(authentication)
        case .toggleSidebar: window.router.toggleSidebar()
        case .toggleNextLessons: LectureLayoutPreference.shared.toggle()
        case .home: window.show(authentication, route: .page(.home))
        case .watchlist: window.show(authentication, route: .page(.watchlist))
        case .news: window.show(authentication, route: .page(.news))
        case .openCourse(let id): window.show(authentication, route: .page(.course(id)))
        case .playPause: authentication.recordingsIfCreated?.performPlayerShortcut(.togglePlayPause)
        case .back10: authentication.recordingsIfCreated?.performPlayerShortcut(.skip(-10))
        case .forward10: authentication.recordingsIfCreated?.performPlayerShortcut(.skip(10))
        case .faster: authentication.recordingsIfCreated?.performPlayerShortcut(.faster)
        case .slower: authentication.recordingsIfCreated?.performPlayerShortcut(.slower)
        case .fullScreen: authentication.recordingsIfCreated?.performPlayerShortcut(.toggleFullScreen)
        case .zoomIn: authentication.recordingsIfCreated?.performPlayerShortcut(.zoomIn)
        case .zoomOut: authentication.recordingsIfCreated?.performPlayerShortcut(.zoomOut)
        case .markDone, .addToWatchlist:
            // The Lecture page acts on its lesson; a course page hands the command to its Lessons
            // pane like the other lesson commands below (this case shadows theirs for these two).
            if case .lecture(let route)? = context.page {
                authentication.recordingsIfCreated?.performLectureStudy(command, route: route)
            } else if case .course? = context.page {
                if let lesson = Self.lessonCommand(command) { window.router.lessonCommands.send(lesson) }
            }
        case .audioOff: authentication.recordingsIfCreated?.chooseAudio(nil)
        case .audioLeveled: authentication.recordingsIfCreated?.chooseAudio(.levelled)
        case .audioIsolated: authentication.recordingsIfCreated?.chooseAudio(.isolated)
        case .nextLesson:
            if case .lecture(let route)? = context.page, let recordings = authentication.recordingsIfCreated,
               route.owner == recordings.manualLessonOwner, let next = recordings.lectureModel(for: route).next {
                let target = LectureRoute.make(recording: next, preferredID: route.courseID, courses: authentication.courses,
                                               manual: recordings.manualLessons, owner: recordings.manualLessonOwner)
                window.router.go(.lecture(target))
                recordings.playFromLecture(target)
            }
        case .openOnWebex, .copyLessonLink:
            if let recordings = authentication.recordingsIfCreated, let lesson = recordings.playingLesson {
                if command == .openOnWebex { recordings.openInBrowser(lesson) } else { recordings.copyLink(lesson) }
            }
        case .showPanel: authentication.onShowMenuPanel?()
        case .forward: window.goForward(authentication)
        case .showMainWindow: window.show(authentication)
        case .tour:
            window.show(authentication)
            TourController.shared.start()
        case .shortcuts:
            window.show(authentication)
            window.router.showsShortcuts = true
        case .whatBeepBarCanDo: NSWorkspace.shared.open(BeepbarLinks.guide)
        case .releaseNotes: NSWorkspace.shared.open(BeepbarLinks.releaseNotes)
        case .reportProblem: NSWorkspace.shared.open(BeepbarLinks.reportProblem)
        case .back: window.goBack(authentication)
        // The open course page owns the selection and the filter: the router hands it the command.
        case .selectAllToWatch, .deselect, .lessonsToWatch, .lessonsAll:
            if let lesson = Self.lessonCommand(command) { window.router.lessonCommands.send(lesson) }
        case .materialsAll: window.router.materialsFilterCommands.send("all")
        case .materialsNew: window.router.materialsFilterCommands.send("new")
        case .materialsMine: window.router.materialsFilterCommands.send("mine")
        default: pendingSliceAction(command)
        }
        return nil
    }

    /// What ⌘⌫ and ⌘↓ mean in a text view. `isEditingText` names the fields the router knows; this
    /// covers every other one (timer minutes, sheets) by asking the first responder.
    nonisolated static func textAction(for command: ShellCommand, isEditingTextView: Bool) -> Selector? {
        guard isEditingTextView else { return nil }
        return switch command {
        case .moveToTrash: #selector(NSResponder.deleteToBeginningOfLine(_:))
        case .openWithDefaultApp: #selector(NSResponder.moveToEndOfDocument(_:))
        default: nil
        }
    }

    private func forwardedToTextView(_ command: ShellCommand) -> Bool {
        // `NSApp` is nil until an application exists, as in a test run.
        let text = NSApp?.keyWindow?.firstResponder as? NSTextView
        guard let action = Self.textAction(for: command, isEditingTextView: text?.isEditable == true) else { return false }
        text?.doCommand(by: action)
        return true
    }

    /// The course page's command behind a menu command; nil for any other. Pure, so the mapping
    /// is tested without a window.
    nonisolated static func lessonCommand(_ command: ShellCommand) -> CourseLessonCommand? {
        switch command {
        case .selectAllToWatch: .selectAllToDo
        case .deselect: .deselect
        case .markDone: .markDone
        case .addToWatchlist: .addToWatchlist
        case .lessonsToWatch: .showToDo
        case .lessonsAll: .showAll
        default: nil
        }
    }

    /// The call «Apri con l'app predefinita» and «Mostra nel Finder» make for the selected file:
    /// today's Activity call (`openActivityItem`), exactly as the row's context menu makes it.
    /// `nil` for any other command. Pure, so the dispatch is tested without opening anything.
    nonisolated static func fileRequest(_ command: ShellCommand, file: ShellSelectedFile) -> (id: String, name: String, showInFinder: Bool)? {
        switch command {
        case .openWithDefaultApp: (file.id, file.name, false)
        case .showInFinder: (file.id, file.name, true)
        default: nil
        }
    }

    /// The action of a command whose slice has not landed (`ShellCommand.owner`). The policy keeps
    /// those items disabled, so this only runs if a slice enables one without wiring it here.
    func pendingSliceAction(_ command: ShellCommand) {
        BeepbarLog.lifecycle.notice("Command not wired yet: \(String(describing: command), privacy: .public)")
    }

    /// The course's own folder when one is open and known, else the courses folder.
    private static func revealFolder(authentication: WeBeepAuthenticationController, course: Int64?) {
        guard let root = authentication.rootURL else { return }
        if let course, let folder = authentication.courseFolders[course] {
            Finder.reveal(root.appending(path: folder, directoryHint: .isDirectory))
        } else {
            Finder.reveal(root)
        }
    }
}

/// Pages on BeepBar's site that the Aiuto menu opens.
enum BeepbarLinks {
    static let guide = URL(string: "https://github.com/tommaso-vaccari/BeepBar#readme")!
    /// The same changelog the Sparkle update dialog links to.
    static let releaseNotes = URL(string: "https://github.com/tommaso-vaccari/BeepBar/blob/main/CHANGELOG.md")!
    static let reportProblem = URL(string: "https://github.com/tommaso-vaccari/BeepBar/issues/new")!
}

/// The app menus, drawn from `ShellMenuCatalog`. Every action only hops to the main
/// actor and hands the command to `ShellCommandCenter.perform`: nothing here reads controller
/// state, so a menu tracking session never touches `@MainActor` state from AppKit (issue #30).
struct BeepbarCommands: Commands {
    @ObservedObject var center: ShellCommandCenter

    var body: some Commands {
        let context = center.context
        CommandGroup(replacing: .appInfo) { ShellMenuEntries(entries: Array(entries(.app, context).prefix(1))) }
        CommandGroup(replacing: .appSettings) { ShellMenuEntries(entries: Array(entries(.app, context).dropFirst(2).prefix(2))) }
        CommandGroup(replacing: .appTermination) { ShellMenuEntries(entries: Array(entries(.app, context).suffix(1))) }
        CommandGroup(replacing: .newItem) { ShellMenuEntries(entries: entries(.file, context)) }
        CommandGroup(after: .pasteboard) {
            Divider()
            ShellMenuEntries(entries: entries(.edit, context))
        }
        CommandGroup(before: .toolbar) {
            ShellMenuEntries(entries: entries(.view, context))
            Divider()
        }
        CommandMenu(ShellMenuID.lesson.title) { ShellMenuEntries(entries: entries(.lesson, context)) }
        CommandGroup(before: .windowList) {
            ShellMenuEntries(entries: entries(.window, context))
            Divider()
        }
        CommandGroup(replacing: .help) { ShellMenuEntries(entries: entries(.help, context)) }
    }

    private func entries(_ menu: ShellMenuID, _ context: MenuCommandContext) -> [ShellMenuEntry] {
        ShellMenuCatalog.entries(menu, context: context)
    }
}

/// Draws a list of menu entries as SwiftUI menu content.
struct ShellMenuEntries: View {
    let entries: [ShellMenuEntry]

    var body: some View {
        ForEach(entries) { entry in
            switch entry {
            case .separator: Divider()
            case .header(let title): Text(title)
            case .item(let item): ShellMenuButton(item: item)
            }
        }
    }
}

/// One menu item. A ⌘ shortcut is bound; a bare key is only named in the title.
struct ShellMenuButton: View {
    let item: ShellMenuItem

    var body: some View {
        let title = item.shortcut.map { $0.bindsInMenu ? item.title : "\(item.title)\t\($0.menuGlyph)" } ?? item.title
        let command = item.command
        let button = Button {
            Task { @MainActor in ShellCommandCenter.shared.perform(command) }
        } label: {
            if item.isChecked { Label(title, systemImage: "checkmark") } else { Text(title) }
        }
        .disabled(!item.isEnabled)
        if let shortcut = item.shortcut, shortcut.bindsInMenu {
            button.keyboardShortcut(shortcut.keyEquivalent, modifiers: shortcut.eventModifiers)
        } else {
            button
        }
    }
}
