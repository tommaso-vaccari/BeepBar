import AppKit
import SwiftUI
import Testing
@testable import BeepbarApp

extension ProbeHostedUI {
    @Suite @MainActor struct WindowSubtitleReaderTests {
        /// The KVO handler takes the text from the change, not from the window (#425): it reports
        /// the subtitle already there, then each new one, synchronously.
        @Test func reportsTheCurrentAndEveryNewSubtitle() {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.subtitle = "first"
            let reader = WindowSubtitleReader.Reader()
            var seen: [String] = []
            reader.onChange = { seen.append($0) }
            window.contentView?.addSubview(reader)
            window.subtitle = "second"
            window.subtitle = ""
            #expect(seen == ["first", "second", ""])
        }
    }
}
