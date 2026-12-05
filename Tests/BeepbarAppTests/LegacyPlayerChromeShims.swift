import AppKit
@testable import BeepbarApp

// Compile-only stand-ins for the AppKit title-bar speed menu removed in c89de24. The tests that read
// it are `.disabled(...)`; delete this file together with them once they are rewritten for LecturePlayer.
extension RecordingPlayerController {
    var speedPopUp: NSPopUpButton? { nil }
}
