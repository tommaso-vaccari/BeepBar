import SwiftUI
import BeepbarCore

/// A data row entering the SwiftUI hierarchy, measured separately from the window becoming key.
/// `onAppear` is a layout/readiness marker, not proof of compositor presentation; Instruments
/// and manual scrolling are still required to establish the UI's frame-time budget (#95).
enum UIContentKind: String, CaseIterable {
    case courses, activity, expandedActivity, recordings

    func trace() {
        switch self {
        case .courses: PerformanceTrace.shared.event("ui.firstCourseContent", category: .ui)
        case .activity: PerformanceTrace.shared.event("ui.firstActivityContent", category: .ui)
        case .expandedActivity: PerformanceTrace.shared.event("ui.firstExpandedActivityContent", category: .ui)
        case .recordings: PerformanceTrace.shared.event("ui.firstRecordingsContent", category: .ui)
        }
    }
}

private struct UIContentObserverKey: EnvironmentKey {
    static let defaultValue: (@MainActor (UIContentKind) -> Void)? = nil
}

extension EnvironmentValues {
    var uiContentObserver: (@MainActor (UIContentKind) -> Void)? {
        get { self[UIContentObserverKey.self] }
        set { self[UIContentObserverKey.self] = newValue }
    }
}

private struct UIContentReadiness: ViewModifier {
    let kind: UIContentKind
    let enabled: Bool
    @Environment(\.uiContentObserver) private var observer

    /// One view structure for every row, whatever `enabled` is. An `if enabled` branch would give
    /// the marked row a different structural identity, so when the first row changes (a refresh
    /// reorders courses, a filter hides a recording) both rows would be rebuilt and lose their
    /// `@State`, such as a course rename in progress. A `nil` action keeps unmarked rows free of
    /// callbacks. `UIContentReadinessTests` fails if the branch comes back (#95, #136).
    func body(content: Content) -> some View {
        content.onAppear(perform: enabled ? {
            kind.trace()
            observer?(kind)
        } : nil)
    }
}

extension View {
    /// Attach to a real populated row/header, never an empty/loading page or the shell itself.
    func uiContentReady(_ kind: UIContentKind, enabled: Bool = true) -> some View {
        modifier(UIContentReadiness(kind: kind, enabled: enabled))
    }
}

#if DEBUG
/// Counts body evaluations of the pages a hosted benchmark watches (#280). Nil outside such a
/// benchmark, so a body pays one optional check; it never feeds back into any view state. Names
/// are the view's own, e.g. `HomePage`, `RecordingsPage`. A test sets `hit` and clears it after.
@MainActor enum UIBodyProbe {
    static var hit: ((String) -> Void)?
}
#endif

/// Measures what rebuilding Home costs on the way back to it (#529): the `home-return` scenario of
/// the isolated fixture (`scripts/home-return.py`) reads these totals and leaves one part of the
/// page out at a time. Release builds only run the closure: nothing is timed, counted or left out.
@MainActor enum HomeProbe {
    /// A part the harness can leave out, so its cost is the difference from the whole page.
    enum Part: Hashable { case home, cards, lessons, files, entrance }

#if DEBUG
    struct Total: Encodable, Equatable {
        var count = 0
        var milliseconds = 0.0
    }
    /// Set only by the harness.
    static var omitted: Set<Part> = []
    static var totals: [String: Total] = [:]
    /// Set by the environment variable of the same run: views then print what made SwiftUI evaluate them.
    static let printsChanges = ProcessInfo.processInfo.environment["BEEPBAR_UI_HOME_CHANGES"] != nil
#endif

    static func omits(_ part: Part) -> Bool {
#if DEBUG
        omitted.contains(part)
#else
        false
#endif
    }

    static func measure<T>(_ name: StaticString, _ body: () -> T) -> T {
#if DEBUG
        let signpost = PerformanceTrace.shared.begin(name, category: .ui)
        let start = DispatchTime.now().uptimeNanoseconds
        let value = body()
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        PerformanceTrace.shared.end(name, category: .ui, state: signpost)
        totals["\(name)", default: Total()].count += 1
        totals["\(name)", default: Total()].milliseconds += elapsed
        return value
#else
        body()
#endif
    }

    /// One more evaluation of a view's body.
    static func count(_ name: StaticString) {
#if DEBUG
        totals["\(name)", default: Total()].count += 1
#endif
    }
}
