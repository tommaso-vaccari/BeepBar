@testable import BeepbarEngine
import BeepbarCore
import Foundation
import Testing

/// "WeBeep" is Polimi's Moodle: students of the other universities must not read it (#823).
struct SiteNameTextTests {
    @Test func engineMessagesNameTheSite() throws {
        let update = ExcludedUpdate(remoteID: "r", courseID: 1, fileName: "a.pdf", revision: "1")
        for platform in ["Moodle", "WeBeep"] {
            let notification = NotificationCopy.body(.excludedUpdates, platform: platform, count: 1, excluded: [update])
            let failure = try #require(OrganizeCopy.message(for: URLError(.notConnectedToInternet), applying: false, platform: platform))
            for text in [notification.italian, notification.english, failure.italian, failure.english] {
                #expect(text.contains(platform), "\(text)")
            }
        }
    }

    /// Guards the views, which have no model to ask: a text with "WeBeep" in it is chosen by comparing
    /// the site's name, or is one that only a Polimi student reaches (recordings are Polimi's).
    @Test func noTextNamesWeBeepWithoutLookingAtTheSite() throws {
        let polimiOnly = [
            "Connect your WeBeep account first.", "Sign in to WeBeep again to enter the address.", "WeBeep, plus recorded lectures",
            "doesn't carry its code and academic year", "courses you don't have on WeBeep", "Sign in with your WeBeep account and try again.",
        ]
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Sources").standardizedFileURL
        let literal = try Regex(#""[^"]*(WeBeep[^"]|[^"]WeBeep)[^"]*""#)
        var checked = 0
        for module in ["BeepbarApp", "BeepbarEngine"] {
            let files = try #require(FileManager.default.enumerator(at: sources.appendingPathComponent(module), includingPropertiesForKeys: nil))
            for case let file as URL in files where file.pathExtension == "swift" {
                if file.pathComponents.contains("Debug") || file.lastPathComponent == "ComponentPreviews.swift" { continue }
                let lines = try String(contentsOf: file, encoding: .utf8).split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init) // CRLF checkout on Windows
                for (index, line) in lines.enumerated() {
                    let code = line.trimmingCharacters(in: .whitespaces)
                    if code.hasPrefix("//") || !(code.contains("tr(") || code.contains("BilingualText(") || code.hasPrefix("\"")) || code.firstMatch(of: literal) == nil { continue }
                    checked += 1
                    if polimiOnly.contains(where: { lines[max(0, index - 1)...min(lines.count - 1, index + 1)].joined().contains($0) }) { continue }
                    let above = lines[max(0, index - 5)...index].joined()
                    #expect(above.contains(#"== "WeBeep""#) || above.contains(#"!= "WeBeep""#), "\(file.lastPathComponent):\(index + 1)")
                }
            }
        }
        #expect(checked > 0)
    }
}
