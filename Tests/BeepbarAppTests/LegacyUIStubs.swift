import AppKit
import SwiftUI
@testable import BeepbarApp

// Compile-only stand-ins for UI removed in c89de24 ("Remove the legacy interface"). Every test that
// reads them is `.disabled("legacy UI removed in c89de24, needs rewrite ...")`; delete this file
// together with those tests once they are rewritten against the new screens. They render nothing.

extension RecordingPlayerController {
    /// The AppKit title-bar speed menu is now SwiftUI in `LecturePlayer`.
    var speedPopUp: NSPopUpButton? { nil }
}

/// The removed Recordings page (course list, Watchlist). Courses are `CourseLessonsScreen`, the
/// Watchlist is `WatchlistScreen`.
struct RecordingsPage: View {
    let authentication: WeBeepAuthenticationController
    let recordings: RecordingsController
    var body: some View { EmptyView() }
}

/// The removed per-column cells of the Recordings table.
struct RecordingCheckboxCell: View { let row: RecordingRow; var body: some View { EmptyView() } }
struct RecordingTitleCell: View { let row: RecordingRow; var body: some View { EmptyView() } }
struct RecordingProgressCell: View { let row: RecordingRow; var body: some View { EmptyView() } }
struct RecordingBookmarkCell: View { let row: RecordingRow; var body: some View { EmptyView() } }
