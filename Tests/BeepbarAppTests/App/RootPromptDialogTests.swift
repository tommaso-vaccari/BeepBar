import AppKit
import BeepbarCore
import Testing

@testable import BeepbarApp
@testable import BeepbarEngine

extension ProbeHostedUI {
    /// The real `NSAlert` of the folder prompt (#621), never put on screen: a sheet or an alert that
    /// closes stops the main run loop, which ends a test process early, without a failure.
    @Suite @MainActor struct RootPromptDialogTests {
        /// Reports itself on screen without being ordered in.
        private final class VisibleWindow: NSWindow {
            var hidden = false
            var minimized = false
            override var isVisible: Bool { !hidden }
            override var isMiniaturized: Bool { minimized }
        }

        /// What the host would hold, and what the dialog did to the screen.
        @MainActor private final class Host {
            var current: RootPrompt? = RootPromptPresenterTests.question()
            var hasWindow = true
            var sent: [String] = []
            var confirmed: [RootConfirmation] = []
            /// One entry per alert on screen: whether it is a sheet.
            var onScreen: [ObjectIdentifier: Bool] = [:]
        }

        @Test(.timeLimit(.minutes(2))) func buttonsKeysAndAnswers() async throws {
            _ = NSApplication.shared
            let window = VisibleWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            let host = Host()
            let dialog = RootPromptDialog(
                latest: { host.current },
                mainWindow: { host.hasWindow ? window : nil },
                actions: .init(
                    confirm: { host.confirmed.append($0) }, chooseFolder: { host.sent.append("folder") },
                    signInWithOriginalAccount: { host.sent.append("signIn") }, other: { _ in host.sent.append("other") }),
                language: { .italian }, activate: {},
                screen: .init(
                    show: { alert, parent in host.onScreen[ObjectIdentifier(alert)] = parent != nil },
                    hide: { alert, _ in host.onScreen[ObjectIdentifier(alert)] = nil }))
            /// What AppKit does on a click or on the button's key, without its highlight run loop.
            func press(_ index: Int) async throws {
                let button = try #require(dialog.alertForTesting).buttons[index]
                _ = NSApp.sendAction(try #require(button.action), to: button.target, from: button)
                await drainMainQueue()
            }

            // Unasked: a sheet, in order, with no default button and nothing that blocks quit.
            dialog.refresh()
            var alert = try #require(dialog.alertForTesting)
            #expect(host.onScreen == [ObjectIdentifier(alert.window): true])
            #expect(alert.messageText == "Vuoi usare questa cartella con il tuo account?")
            #expect(alert.informativeText == host.current?.message.italian)
            #expect(alert.buttons.map(\.title) == ["Usa questa cartella", "Scegli un'altra cartella…", "Annulla"])
            #expect(alert.buttons.map(\.keyEquivalent) == ["", "", "\u{1b}"])
            #expect(!alert.window.preventsApplicationTerminationWhenModal)

            try await press(2)
            #expect(dialog.alertForTesting == nil && host.onScreen.isEmpty)
            #expect(host.sent.isEmpty && host.confirmed.isEmpty)

            // Asked for, with no window: an alert of its own, where Return confirms.
            host.hasWindow = false
            #expect(dialog.menuLine == "Conferma la cartella per sincronizzare")
            dialog.open()
            alert = try #require(dialog.alertForTesting)
            #expect(host.onScreen == [ObjectIdentifier(alert.window): false])
            #expect(alert.buttons.map(\.keyEquivalent) == ["\r", "", "\u{1b}"])
            try await press(0)
            #expect(host.confirmed == [RootPromptPresenterTests.question().confirmation])
            #expect(dialog.alertForTesting == nil && host.onScreen.isEmpty)

            // A state that moved on replaces the dialog; a button of the new one reaches its closure.
            host.current = RootPromptPresenterTests.notice()
            dialog.open()
            let old = try #require(dialog.alertForTesting)
            host.current = RootPromptPresenterTests.notice(.unusable)
            dialog.refresh()
            alert = try #require(dialog.alertForTesting)
            #expect(alert !== old && host.onScreen == [ObjectIdentifier(alert.window): false])
            try await press(0)
            host.current = RootPromptPresenterTests.notice()
            dialog.open()
            try await press(1)
            #expect(host.sent == ["folder", "signIn"])

            // The newest state is read at the press, delivered or not.
            host.current = RootPromptPresenterTests.question()
            dialog.open()
            alert = try #require(dialog.alertForTesting)
            host.current = RootPromptPresenterTests.question(generation: 2)
            host.confirmed = []
            try await press(0)
            #expect(host.confirmed.isEmpty)
            // Unwrapped outside `#expect`: nested there, `#require` warns in the macro expansion.
            let replacement = try #require(dialog.alertForTesting)
            #expect(replacement !== alert)

            // A standalone alert stays standalone when replaced, main window or not.
            host.hasWindow = true
            host.current = RootPromptPresenterTests.question(generation: 3)
            dialog.refresh()
            alert = try #require(dialog.alertForTesting)
            #expect(host.onScreen == [ObjectIdentifier(alert.window): false])
            try await press(2)

            // A sheet whose window went out of sight is not replaced by an alert nobody asked for.
            for (state, outOfSight) in [
                (RootPromptPresenterTests.question(path: "/Users/test/Uno"), \VisibleWindow.minimized),
                (RootPromptPresenterTests.question(path: "/Users/test/Due"), \VisibleWindow.hidden),
            ] {
                host.current = state
                dialog.refresh()
                #expect(host.onScreen.values.elementsEqual([true]))
                window[keyPath: outOfSight] = true
                host.current = RootPromptPresenterTests.notice()
                dialog.refresh()
                #expect(dialog.alertForTesting == nil && host.onScreen.isEmpty)
                #expect(dialog.menuLine != nil)
                window[keyPath: outOfSight] = false
                dialog.windowShown()
                #expect(dialog.alertForTesting?.messageText == host.current?.title.italian)
                #expect(host.onScreen.values.elementsEqual([true]))
                try await press(2)
            }

            // A window closed under its sheet takes the dialog with it.
            host.hasWindow = true
            dialog.open()
            #expect(host.onScreen.values.elementsEqual([true]))
            NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: window)
            await drainMainQueue()
            #expect(dialog.alertForTesting == nil && host.onScreen.isEmpty)
        }
    }
}
