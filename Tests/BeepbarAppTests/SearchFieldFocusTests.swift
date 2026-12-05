import AppKit
import Foundation
import Testing
import BeepbarCore
@testable import BeepbarApp

/// The Corsi search field let go of the cursor only when another text field took it: no click on
/// a row, a switch or the background, nor Esc, could take the focus away. These tests host the
/// real shell in the real configuration window and send it the same mouse and keyboard events
/// AppKit delivers, then look at what actually holds the focus. The window stays invisible and
/// the app is never activated, so they run in CI and leave the desktop alone; it also means the
/// window is never key, and SwiftUI-drawn buttons (`.plain`, the tab bar) don't react to clicks,
/// so only AppKit-backed controls are clicked here.
// AppKit key-window/focus state is process-wide. A separate serialized suite still overlaps
// ProbeHostedUI while an async query assertion suspends, letting another window steal focus.
extension ProbeHostedUI {
@MainActor struct SearchFieldFocusTests {
    /// Opening the window leaves the window itself first responder, not SwiftUI's key view proxy,
    /// which hands focus to «Cerca» once the window is key. Guards `initialFirstResponder`;
    /// what a key window then does with the proxy can't be shown here (see the suite comment).
    @Test func openingTheWindowLeavesTheFocusToTheWindow() throws {
        let page = try OpenPage()
        defer { page.close() }
        // Not the search field, not any text being edited. The window or the sidebar list (which
        // AppKit may pick as the first key view, and which only moves the selection) is fine.
        #expect(!ConfigurationWindow.isEditingText(firstResponder: page.window.firstResponder))
        #expect(!(page.window.firstResponder is NSTextField))
        #expect(!page.searchIsFocused)
        #expect(page.searchField.placeholderString == "Cerca")
    }

    /// Clicking a course row (not a control on it) takes the cursor out of the field and changes
    /// nothing else. Guards the click-out in `ConfigurationWindow.sendEvent`.
    @Test func clickingACourseRowLetsGoOfTheField() throws {
        let page = try OpenPage()
        defer { page.close() }
        page.clickSearchField()
        #expect(page.searchIsFocused, "precondition: a click on the field focuses it")
        let point = page.rowTextPoint
        let hit = page.hitView(at: point)
        #expect(hit?.enclosingScrollView != nil && !(hit is NSControl), "the point must be on a row in the list, not on a control: \(String(describing: hit))")
        page.click(point)
        #expect(page.eventually { !page.searchIsFocused })
        #expect(page.authentication.enabledCourseIDs == [1])
    }

    /// A switch is an AppKit control that never takes the focus itself, so clicking it left the
    /// field focused. The table now lives on Non sincronizzati (#338): the field still lets go
    /// there and the same switch still toggles.
    @Test func clickingASwitchLetsGoOfTheFieldAndStillToggles() async throws {
        let page = try OpenPage(route: .unsynced)
        defer { page.close() }
        let control = try page.firstSwitch()
        #expect(control.state == .on && control.isEnabled)
        #expect(page.authentication.enabledCourseIDs == [1])
        page.clickSearchField()
        #expect(page.searchIsFocused, "precondition: a click on the field focuses it")
        let frame = control.convert(control.bounds, to: nil)
        page.click(NSPoint(x: frame.midX, y: frame.midY))
        #expect(page.eventually { !page.searchIsFocused })
        // Invisible SwiftUI table cells usually do not receive synthetic mouse actions, so the
        // same control's action is exercised separately, retaining the original test's
        // focus/toggle coverage. When the window happens to be key (an earlier hosted test left
        // the app with a key window) the click does reach the switch and turns syncing off by
        // itself; pressing it again would turn it back on. So press only if the click did not
        // already commit the change (the action commits synchronously on the main actor; the
        // short wait only lets the click's own hop finish).
        if !(await page.stateBecomes(attempts: 20) { page.authentication.enabledCourseIDs.isEmpty }) {
            control.performClick(nil)
        }
        #expect(await page.stateBecomes { page.authentication.enabledCourseIDs.isEmpty },
                "the course-1 switch must still turn syncing off")
    }

    /// The empty part of the header and the page background hold nothing focusable either.
    @Test func clickingTheBackgroundLetsGoOfTheField() throws {
        let page = try OpenPage()
        defer { page.close() }
        for point in [page.headerBlankPoint, page.backgroundPoint] {
            let hit = page.hitView(at: point)
            #expect(hit != nil && hit?.enclosingScrollView == nil && !(hit is NSControl) && !(hit is NSText), "the point must be on the background: \(String(describing: hit))")
            page.clickSearchField()
            #expect(page.eventually { page.searchIsFocused }, "precondition: a click on the field focuses it")
            page.click(point)
            #expect(page.eventually { !page.searchIsFocused })
        }
    }

    /// Clicking inside the field while typing must not end editing at all. Watching the focus
    /// alone can't tell: a click that ended editing would be delivered to the field right after,
    /// which starts editing again, losing the undo history on every click. So it counts the
    /// field's end-of-editing notifications during the click.
    @Test func clickingInsideTheFieldKeepsTyping() throws {
        let page = try OpenPage()
        defer { page.close() }
        page.clickSearchField()
        page.press("a", keyCode: 0)
        #expect(page.eventually { page.searchField.stringValue == "a" }, "precondition: typing reaches the field")
        let editingEnded = Counter()
        // Posted on the main thread, from inside the click.
        let observer = NotificationCenter.default.addObserver(forName: NSControl.textDidEndEditingNotification, object: page.searchField, queue: nil) { _ in
            MainActor.assumeIsolated { editingEnded.value += 1 }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        page.clickSearchField()
        #expect(editingEnded.value == 0)
        #expect(page.searchIsFocused)
        #expect(page.searchField.stringValue == "a")
    }

    /// Esc in the toolbar's search field clears the query and lets go of the field in the same
    /// press. That is the system field's behavior when the window isn't key, which is how tests
    /// run it (a key window may differ: not verifiable here); the old page field kept the cursor
    /// after the first press.
    @Test func escapeClearsTheQueryThenLetsGo() async throws {
        let page = try OpenPage()
        defer { page.close() }
        page.clickSearchField()
        page.press("c", keyCode: 8)
        #expect(page.eventually { page.searchField.stringValue == "c" }, "precondition: typing reaches the field")
        #expect(await page.queryBecomes("c"), "precondition: the typed text reaches the router's query")
        page.press("\u{1b}", keyCode: 53)
        #expect(await page.stateBecomes { page.searchField.stringValue.isEmpty })
        // The query the pages filter by, not only the field's text (Codex review of wave 2, P2):
        // a cleared field with a stale query would leave the sidebar and tables filtered.
        #expect(await page.queryBecomes(""), "Esc must clear the router's query, it is \"\(page.router.searchQuery)\"")
        // Pinned as observed: one Esc does both (clears and lets go). A second press is not needed.
        #expect(await page.stateBecomes { !page.searchIsFocused }, "one Esc must release the field")
    }

    /// ⌘F's window half (`ConfigurationWindowController.focusSearchField`, which the command runs
    /// after opening the window) puts the cursor in the toolbar's field from anywhere, and typing then
    /// reaches the router's query (Esc is `escapeClearsTheQueryThenLetsGo`). The shortcut itself is `ShellCommand.search`
    /// (⌘F, checked in `ShellCommandsTests`); a menu key equivalent can't be sent to a test window.
    @Test func commandFFocusesTheFieldAndTypingFillsTheQuery() async throws {
        let page = try OpenPage()
        defer { page.close() }
        #expect(!page.searchIsFocused, "precondition: the field starts without the cursor")
        #expect(ConfigurationWindowController.focusSearchField(in: page.window))
        #expect(page.eventually { page.searchIsFocused }, "⌘F must give the field the cursor")
        page.press("c", keyCode: 8)
        #expect(await page.queryBecomes("c"), "typing after ⌘F fills the router's query")
    }

    /// The decision on its own, including the cases the page doesn't reach: with no editing going
    /// on a click changes nothing, and a click on another text field is left to AppKit, which
    /// moves the cursor there (the rename field, for example).
    @Test func whichClicksEndEditing() {
        let editor = NSTextView()
        editor.isFieldEditor = true
        #expect(ConfigurationWindow.clickEndsTextEditing(firstResponder: editor, clickedView: NSView()))
        #expect(ConfigurationWindow.clickEndsTextEditing(firstResponder: editor, clickedView: nil))
        #expect(!ConfigurationWindow.clickEndsTextEditing(firstResponder: editor, clickedView: editor))
        #expect(!ConfigurationWindow.clickEndsTextEditing(firstResponder: editor, clickedView: NSTextField()))
        #expect(!ConfigurationWindow.clickEndsTextEditing(firstResponder: NSView(), clickedView: NSView()))
        #expect(!ConfigurationWindow.clickEndsTextEditing(firstResponder: NSTextView(), clickedView: NSView()), "a text view that isn't the field editor isn't a field being typed in")
        #expect(!ConfigurationWindow.clickEndsTextEditing(firstResponder: nil, clickedView: NSView()))
    }
}

}

@MainActor private final class Counter {
    var value = 0
}

/// The Corsi page in an invisible configuration window built by `makeWindow`, as `show` builds it.
@MainActor private final class OpenPage {
    let authentication: WeBeepAuthenticationController
    let window: ConfigurationWindow
    let searchField: NSTextField
    /// The router the window was built with: its `searchQuery` is what the toolbar field edits.
    let router = ShellRouter()
    private let root: URL

    init(route: ShellPage = .home) throws {
        _ = NSApplication.shared
        root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        authentication = WeBeepAuthenticationController(testRootURL: root)
        // More than six courses, so Corsi shows the search field. Course 1 starts selected (the
        // test controller's default) and is listed first.
        authentication.setCoursesForTesting((1...12).map { index in
            RemoteCourseSummary(id: Int64(index), shortName: "\(index)", displayName: "Corso \(index)", isVisible: true, startDate: nil, endDate: nil)
        })
        router.go(route)
        window = ConfigurationWindowController.makeWindow(authentication: authentication, router: router)
        window.alphaValue = 0
        window.makeKeyAndOrderFront(nil)
        var found: NSTextField?
        // The search field is in the window's toolbar now, outside the content view: look from the
        // theme frame, which holds both.
        if let content = window.contentView?.superview {
            Self.settle { found = Self.find(in: content) { ($0 as? NSTextField)?.isEditable == true } as? NSTextField; return found != nil }
        }
        // A failed setup still closes its window, so it can't linger over the other tests.
        if found == nil { window.close() }
        searchField = try #require(found, "Corsi must show the search field with more than six courses")
        Self.settle(for: 0.2)
    }

    func close() {
        window.close()
        Self.settle(for: 0.1)
        try? FileManager.default.removeItem(at: root)
    }

    var searchIsFocused: Bool {
        guard let editor = window.firstResponder as? NSTextView, editor.isFieldEditor else { return false }
        return editor.delegate as? NSTextField === searchField
    }

    /// The view a click at `point` lands on, as `ConfigurationWindow` sees it.
    func hitView(at point: NSPoint) -> NSView? { window.hitView(at: point) }

    /// Waits for the router's query to equal `expected`. The field reports its text through a
    /// `Task { @MainActor }` hop, which only runs while the test suspends, so this awaits instead
    /// of spinning the run loop.
    func queryBecomes(_ expected: String) async -> Bool {
        for _ in 0..<200 {
            if router.searchQuery == expected { return true }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return router.searchQuery == expected
    }

    /// Waits for SwiftUI to apply a change instead of trusting a fixed delay on a slow CI machine.
    func eventually(_ condition: () -> Bool) -> Bool {
        Self.settle(until: condition)
        return condition()
    }

    private var contentBounds: NSRect { window.contentView?.bounds ?? .zero }

    /// A point on the text of a course row in the detail pane: plain text, no control. Found by
    /// scanning down the middle of the window, since the hero card above the list changes height.
    var rowTextPoint: NSPoint {
        var y = contentBounds.maxY - 120
        while y > 120 {
            let point = NSPoint(x: contentBounds.midX, y: y)
            if let hit = hitView(at: point), hit.enclosingScrollView != nil, !(hit is NSControl) { return point }
            y -= 8
        }
        return NSPoint(x: contentBounds.midX, y: contentBounds.midY)
    }

    /// The empty space between the title and the toolbar's controls. Since wave 2 the sync
    /// control and the keyboard button sit left of the field (#337), so the first blank point is
    /// found by scanning left from the field instead of at a fixed offset.
    var headerBlankPoint: NSPoint {
        let field = searchField.convert(searchField.bounds, to: nil)
        var x = field.minX - 8
        while x > 0 {
            let point = NSPoint(x: x, y: field.midY)
            if let hit = hitView(at: point), hit.enclosingScrollView == nil, !(hit is NSControl), !(hit is NSText),
               !String(describing: type(of: hit)).contains("Button") { return point }
            x -= 4
        }
        return NSPoint(x: field.minX - 60, y: field.midY)
    }

    /// A point on the page background: the padding at the right edge of the lines above the table
    /// (the table itself fills the rest of the page, to the bottom edge). Found by scanning down
    /// from the top, below the toolbar.
    var backgroundPoint: NSPoint {
        var y = contentBounds.maxY - 56
        while y > contentBounds.midY {
            let point = NSPoint(x: contentBounds.maxX - 6, y: y)
            if let hit = hitView(at: point), hit.enclosingScrollView == nil, !(hit is NSControl), !(hit is NSText) { return point }
            y -= 4
        }
        return NSPoint(x: contentBounds.maxX - 6, y: contentBounds.maxY - 56)
    }

    /// Finds the actual course-1 control by its on state, not SwiftUI's view traversal order.
    func firstSwitch() throws -> NSSwitch {
        var found: NSSwitch?
        Self.settle {
            guard let content = self.window.contentView else { return false }
            found = Self.findAll(in: content) { ($0 as? NSSwitch)?.state == .on }.first as? NSSwitch
            return found != nil
        }
        return try #require(found, "Non sincronizzati must retain the selected course's switch (#338)")
    }

    /// Suspends so main-actor controller callbacks can commit state; spinning RunLoop cannot
    /// drain those jobs while an async test owns the main actor.
    func stateBecomes(attempts: Int = 200, _ condition: () -> Bool) async -> Bool {
        for _ in 0..<attempts {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return condition()
    }

    func clickSearchField() {
        let frame = searchField.convert(searchField.bounds, to: nil)
        click(NSPoint(x: frame.midX, y: frame.midY))
    }

    func click(_ point: NSPoint) {
        for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = NSEvent.mouseEvent(with: kind, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            window.sendEvent(event)
            Self.settle(for: 0.05)
        }
        Self.settle(for: 0.2)
    }

    func press(_ characters: String, keyCode: UInt16) {
        for kind in [NSEvent.EventType.keyDown, .keyUp] {
            let event = NSEvent.keyEvent(with: kind, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode)!
            window.sendEvent(event)
            Self.settle(for: 0.05)
        }
        Self.settle(for: 0.2)
    }

    /// Runs the main run loop, where SwiftUI lays out and applies focus changes, until `done`
    /// holds or ten seconds pass (a slow CI machine gets time, a broken page doesn't hang).
    static func settle(until done: () -> Bool) {
        let deadline = Date().addingTimeInterval(10)
        while !done(), Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    }

    static func settle(for seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    static func find(in view: NSView, _ match: (NSView) -> Bool) -> NSView? {
        findAll(in: view, match).first
    }

    static func findAll(in view: NSView, _ match: (NSView) -> Bool) -> [NSView] {
        (match(view) ? [view] : []) + view.subviews.flatMap { findAll(in: $0, match) }
    }
}
