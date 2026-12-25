import BeepbarEngine
import AppKit
import SwiftUI
import BeepbarCore

/// Opens or shows a file clicked in Attività. Behind a protocol so tests never open real apps.
@MainActor protocol ActivityFileOpening {
    func open(_ url: URL)
    func reveal(_ url: URL)
}

/// The real one: the file's default app, or Finder with the file selected. When no app can open
/// the file (a `.pages` without Pages), it is shown in Finder instead of the click doing nothing;
/// macOS isn't asked to prompt for an app first. `launch` and `show` are seams for tests.
struct WorkspaceFileOpener: ActivityFileOpening {
    typealias Launch = (URL, @escaping @Sendable (Bool) -> Void) -> Void
    var launch: Launch = { url, completion in
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.promptsUserIfNeeded = false
        NSWorkspace.shared.open(url, configuration: configuration) { _, error in completion(error == nil) }
    }
    var show: @MainActor (URL) -> Void = { Finder.reveal($0) }

    func open(_ url: URL) {
        let show = show
        launch(url) { opened in
            guard !opened else { return }
            Task { @MainActor in show(url) }
        }
    }
    func reveal(_ url: URL) { show(url) }
}

/// Why a click on an Attività file did nothing, shown on its row.
enum ActivityItemProblem: Equatable {
    /// Not where BeepBar put it (moved, renamed, deleted, or replaced by a folder or a link).
    case missing
    /// macOS doesn't let BeepBar look at the file or a folder on the way.
    case unreadable
    /// The sync folder itself can't be reached (an unplugged disk, a moved folder).
    case folderUnavailable
    /// The sync database couldn't be read; this one can be temporary.
    case unavailable

    var message: String {
        switch self {
        case .missing: tr("Non è più dove BeepBar l’ha messo: forse l’hai spostato, rinominato o eliminato.", "It's no longer where BeepBar put it: you may have moved, renamed or deleted it.")
        case .unreadable: tr("BeepBar non ha il permesso di leggere questo file o la sua cartella.", "BeepBar isn't allowed to read this file or its folder.")
        case .folderUnavailable: tr("La cartella dei materiali non è raggiungibile: forse è su un disco scollegato o è stata spostata.", "The materials folder can't be reached: it may be on a disconnected disk or have been moved.")
        case .unavailable: tr("BeepBar non è riuscita a controllare questo file. Riprova tra poco.", "BeepBar couldn't check this file. Try again shortly.")
        }
    }
}

/// Opens nothing: the default for test controllers.
struct InertFileOpener: ActivityFileOpening {
    func open(_ url: URL) {}
    func reveal(_ url: URL) {}
}

/// File identities used by Novità without depending on a legacy screen.
enum NewsFileIdentity {
    nonisolated static func fileID(of content: ActivityRow.Content) -> String? {
        switch content {
        case .file(let item): item.id
        case .moved(let item): item.id
        case .courseFailure, .failed: nil
        }
    }

    nonisolated static func fileName(of content: ActivityRow.Content) -> String? {
        switch content {
        case .file(let item): item.name
        case .moved(let item): item.name
        case .courseFailure, .failed: nil
        }
    }

}

enum ActivityClickAction: Equatable {
    case open
    case showInFinder

    init(filename: String) {
        self = ActivityFilePolicy.opensDirectly(filename: filename) ? .open : .showInFinder
    }

    var title: String {
        switch self {
        case .open: tr("Apri", "Open")
        case .showInFinder: tr("Mostra nel Finder", "Show in Finder")
        }
    }

    var systemImage: String {
        switch self {
        case .open: "arrow.up.forward.square"
        case .showInFinder: "folder"
        }
    }

    func help(for name: String) -> String {
        switch self {
        case .open: tr("Apri “\(name)”", "Open “\(name)”")
        case .showInFinder: tr("Mostra “\(name)” nel Finder", "Show “\(name)” in Finder")
        }
    }

    var accessibilityHint: String {
        switch self {
        case .open: tr("Apre il file", "Opens the file")
        case .showInFinder: tr("Mostra il file nel Finder", "Shows the file in Finder")
        }
    }
}


#if DEBUG
/// Counts real row construction in hosted regressions; absent from production Release builds.
@MainActor enum ActivityPageProbes {
    static var row: ((String) -> Void)?
}
#endif

struct SyncSummaryLabel: View {
    let summary: SyncCompletionSummary

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "checkmark").foregroundStyle(.secondary)
            SyncSummaryLine.text(summary)
        }
        .font(.callout)
    }
}

extension SyncSummaryLine {
    /// The summary as one quiet secondary line: "Sync finished at 10:42 · 4 new, 1 local change
    /// kept". Figures stay in regular type; only problems are orange. Shared by the Courses page
    /// and Activity.
    static func text(_ summary: SyncCompletionSummary) -> Text {
        var text = Text(headline(completedAt: summary.completedAt, now: Date(), calendar: .current, locale: BeepbarStyle.locale)).foregroundStyle(.secondary)
        for (index, part) in parts(summary).enumerated() {
            text = text + Text(index == 0 ? "  ·  " : ", ").foregroundStyle(.secondary)
            let figure = part.count.map { "\($0)" } ?? ""
            text = text + Text(figure + part.text).foregroundStyle(part.isProblem ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
        }
        return text
    }
}
