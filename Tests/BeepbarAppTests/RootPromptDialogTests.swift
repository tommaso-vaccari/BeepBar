import AppKit
import BeepbarCore
import Testing

@testable import BeepbarApp
@testable import BeepbarEngine

extension ProbeHostedUI {
    /// The real `NSAlert` of the folder prompt (#621), never put on screen: a sheet or an alert that
    /// closes stops the main run loop, which ends a test process early, without a failure.
    @Suite @MainActor struct RootPromptDialogTests {
        /// Reports itself visible without being ordered in.
        private final class VisibleWindow: NSWindow {
            override var isVisible: Bool { true }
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
