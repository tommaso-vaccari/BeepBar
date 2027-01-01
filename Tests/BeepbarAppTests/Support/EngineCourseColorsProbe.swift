@testable import BeepbarEngine
import Foundation

/// The engine's colour store, for the parity fixtures (#1051). In its own file because the app and the engine both
/// have a `CourseColorStore`, and the module name cannot tell them apart: `BeepbarEngine` is a type too.
enum EngineCourseColorsProbe {
    /// A course list is read, then shown.
    static func resolve(_ courseIDs: [Int64], settings: any SettingsStore, siteID: String, accountID: Int) -> [Int64: Int] {
        let store = CourseColorStore(settings: settings, siteID: siteID, userID: accountID)
        store.reconcile(courseIDs)
        return store.hues(for: courseIDs)
    }
}
