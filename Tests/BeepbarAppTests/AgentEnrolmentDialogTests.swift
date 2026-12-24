import AppKit
import BeepbarCore
import Testing

@testable import BeepbarApp
@testable import BeepbarEngine

extension ProbeHostedUI {
    /// The real `NSAlert` of an agent's enrolment request (#602), never put on screen.
    @Suite @MainActor struct AgentEnrolmentDialogTests {
        /// The dialog's one second, ended by the test.
        @MainActor private final class ArmSleeper {
            private(set) var requests: [Duration] = []
            private var isOpen = false
            private var waiting: [AsyncStream<Void>.Continuation] = []

            /// A stream also ends when the dialog cancels the second.
            func sleep(_ duration: Duration) async throws {
                requests.append(duration)
                if !isOpen {
                    let (stream, continuation) = AsyncStream.makeStream(of: Void.self)
                    waiting.append(continuation)
                    for await _ in stream {}
                }
                try Task.checkCancellation()
            }

            /// Lets the second under way pass.
            func elapse(_ second: Task<Void, Never>?) async {
                isOpen = true
                waiting.forEach { $0.finish() }
                waiting = []
                await second?.value
                isOpen = false
            }
        }

        /// Reports itself on screen without being ordered in.
        private final class VisibleWindow: NSWindow {
            override var isVisible: Bool { true }
            override var isMiniaturized: Bool { false }
        }

        /// What the engine would hold, and what the dialog did to the screen.
        @MainActor private final class Host {
            var pending: AgentCLIPendingEnrolment?
            var confirmed: [String] = []
            var denied: [UUID] = []
            /// One entry per alert on screen: whether it is a sheet.
            var onScreen: [ObjectIdentifier: Bool] = [:]
            var window: NSWindow?
            let sleeper = ArmSleeper()

            /// Lets the dialog's second pass, once a re-arm posted by AppKit has been taken.
            func elapse(_ dialog: AgentEnrolmentDialog) async {
                await drainMainQueue()
                await sleeper.elapse(dialog.arming)
            }

            func makeDialog() -> AgentEnrolmentDialog {
                AgentEnrolmentDialog(
                    requests: .init(
                        pending: { self.pending },
                        confirm: { id, key in
                            self.confirmed.append(key ?? "")
                            if self.pending?.id == id { self.pending = nil }
                        },
                        deny: { id in
                            self.denied.append(id)
                            if self.pending?.id == id { self.pending = nil }
                        }),
                    mainWindow: { self.window }, language: { .italian }, activate: {},
                    screen: .init(
                        show: { alert, parent in self.onScreen[ObjectIdentifier(alert)] = parent != nil },
                        hide: { alert, _ in self.onScreen[ObjectIdentifier(alert)] = nil }),
                    sleep: { [sleeper] in try await sleeper.sleep($0) })
            }
        }

        private static func request(keyRequired: Bool = false, onSite: Bool = false) -> AgentCLIPendingEnrolment {
            AgentCLIPendingEnrolment(
                id: UUID(), siteID: "polimi", courseID: 3, courseName: "Analisi", teachers: ["Ada"], keyRequired: keyRequired,
                onSite: onSite, expiresAt: .distantFuture)
        }

        /// What AppKit does on a click, without its highlight run loop, and until the engine heard.
        private func press(_ index: Int, of dialog: AgentEnrolmentDialog) async throws {
            let button = try #require(dialog.alertForTesting).buttons[index]
            _ = NSApp.sendAction(try #require(button.action), to: button.target, from: button)
            await drainMainQueue()
            await dialog.answering?.value
        }

        @Test(.timeLimit(.minutes(2))) func confirmsOnlyOnTheButtonAndWithTheKey() async throws {
            _ = NSApplication.shared
            let host = Host()
            let dialog = host.makeDialog()
            host.pending = Self.request(keyRequired: true)
            await dialog.refresh()
            let alert = try #require(dialog.alertForTesting)
            #expect(host.onScreen == [ObjectIdentifier(alert.window): false])
            #expect(alert.messageText == "Iscriverti a “Analisi”?")
            #expect(alert.informativeText.contains("WeBeep") && alert.informativeText.contains("Ada"))
            #expect(alert.buttons.map(\.title) == ["Iscrivimi", "Annulla"])
            #expect(alert.buttons.map(\.keyEquivalent) == ["", "\u{1b}"])
            #expect(!alert.window.preventsApplicationTerminationWhenModal)
            // Nothing to send without the key.
            await host.elapse(dialog)
            #expect(!alert.buttons[0].isEnabled)
            try await press(0, of: dialog)
            #expect(host.confirmed.isEmpty && dialog.alertForTesting === alert)

            // The same request read again leaves the dialog, and what is typed, alone.
            try #require(dialog.keyFieldForTesting).stringValue = "hunter2"
            await dialog.refresh()
            #expect(dialog.alertForTesting === alert)
            dialog.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
            await drainMainQueue()
            #expect(alert.buttons[0].isEnabled)
            try await press(0, of: dialog)
            #expect(host.confirmed == ["hunter2"] && host.denied.isEmpty)
            #expect(dialog.alertForTesting == nil && host.onScreen.isEmpty)
        }

        /// A click already on its way when the dialog comes up, or back to the front, enrols nobody.
        @Test(.timeLimit(.minutes(2))) func theConfirmButtonWaitsOneSecond() async throws {
            _ = NSApplication.shared
            let host = Host()
            let dialog = host.makeDialog()
            host.pending = Self.request()
            await dialog.refresh()
            let alert = try #require(dialog.alertForTesting)
            let confirm = alert.buttons[0]
            #expect(!confirm.isEnabled && alert.buttons[1].isEnabled)
            try await press(0, of: dialog)
            #expect(host.confirmed.isEmpty)
            await host.elapse(dialog)
            #expect(confirm.isEnabled && confirm.isAccessibilityEnabled())
            #expect(host.sleeper.requests.allSatisfy { $0 == .seconds(1) })

            for (name, object) in [(NSWindow.didBecomeKeyNotification, alert.window as AnyObject?),
                                   (NSApplication.didBecomeActiveNotification, nil)] {
                NotificationCenter.default.post(name: name, object: object)
                // Refused at once, even before the button has been greyed.
                _ = NSApp.sendAction(try #require(confirm.action), to: confirm.target, from: confirm)
                await drainMainQueue()
                #expect(host.confirmed.isEmpty && !confirm.isEnabled && alert.buttons[1].isEnabled)
                await host.elapse(dialog)
                #expect(confirm.isEnabled)
            }
            try await press(0, of: dialog)
            #expect(host.confirmed == [""])
        }

        @Test(.timeLimit(.minutes(2))) func cancelAndAClosedWindowRefuse() async throws {
            _ = NSApplication.shared
            let host = Host()
            let window = VisibleWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            host.window = window
            let dialog = host.makeDialog()

            let first = Self.request()
            host.pending = first
            await dialog.refresh()
            var alert = try #require(dialog.alertForTesting)
            #expect(host.onScreen == [ObjectIdentifier(alert.window): true])
            try await press(1, of: dialog)
            #expect(host.denied == [first.id] && host.onScreen.isEmpty)

            let second = Self.request(onSite: true)
            host.pending = second
            await dialog.refresh()
            alert = try #require(dialog.alertForTesting)
            #expect(alert.buttons.map(\.title) == ["Apri la pagina", "Annulla"])
            NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: window)
            await drainMainQueue()
            await dialog.answering?.value
            #expect(host.denied == [first.id, second.id])
            #expect(host.confirmed.isEmpty && dialog.alertForTesting == nil && host.onScreen.isEmpty)
        }

        @Test(.timeLimit(.minutes(2))) func aWithdrawnRequestClosesUnanswered() async throws {
            _ = NSApplication.shared
            let host = Host()
            let dialog = host.makeDialog()
            host.pending = Self.request()
            await dialog.refresh()
            #expect(dialog.alertForTesting != nil)
            // Expired, or the account changed.
            host.pending = nil
            await dialog.refresh()
            #expect(dialog.alertForTesting == nil && host.onScreen.isEmpty)
            #expect(host.confirmed.isEmpty && host.denied.isEmpty)
        }
    }
}
