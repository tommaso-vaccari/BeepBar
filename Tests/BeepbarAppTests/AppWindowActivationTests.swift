import AppKit
import Testing
@testable import BeepbarApp

/// Codex review P1-1 (#337): BeepBar is a regular app (menu bar, Dock, ⌘-Tab) while the main
/// window or Settings is open, and an accessory app again once none of its windows is. Every test
/// uses an injected policy: the test process itself never changes policy.
@MainActor struct AppWindowActivationTests {
    /// A fake application policy.
    @MainActor final class FakePolicy {
        var policy: NSApplication.ActivationPolicy = .accessory
        var sets: [NSApplication.ActivationPolicy] = []
        var control: ActivationPolicyControl {
            ActivationPolicyControl(current: { self.policy }, set: { self.policy = $0; self.sets.append($0) })
        }
    }

    /// The decision for every combination of open windows. Fails if a shell window can be open
    /// under an accessory app, if closing the last one leaves BeepBar in the Dock, or if it demotes
    /// under a playing lecture instead of handing the demotion to the player.
    @Test func outcomeFollowsTheOpenWindows() {
        typealias A = AppWindowActivation
        #expect(A.outcome(openShellWindows: [.main], playerOpen: false, current: .accessory) == .promote)
        #expect(A.outcome(openShellWindows: [.settings], playerOpen: true, current: .accessory) == .promote)
        #expect(A.outcome(openShellWindows: [.main, .settings], playerOpen: false, current: .regular) == .leave)
        #expect(A.outcome(openShellWindows: [], playerOpen: false, current: .regular) == .demote)
        #expect(A.outcome(openShellWindows: [], playerOpen: true, current: .regular) == .handToPlayer)
        #expect(A.outcome(openShellWindows: [], playerOpen: false, current: .accessory) == .leave)
        #expect(A.outcome(openShellWindows: [.player], playerOpen: true, current: .regular) == .handToPlayer,
                "the player is not a shell window: it restores its own policy")
        #expect(A.allowsDemotion(openShellWindows: []) && A.allowsDemotion(openShellWindows: [.player]))
        #expect(!A.allowsDemotion(openShellWindows: [.settings]) && !A.allowsDemotion(openShellWindows: [.main]))
    }

    /// Opening the main window and Settings, then closing them in either order: regular while
    /// either is open, accessory after the last. Fails if `opened`/`closed` stop applying the
    /// outcome, or if closing one window demotes while the other is still open.
    @Test func coordinatorPromotesAndDemotesWithTheLastWindow() {
        let fake = FakePolicy()
        let activation = AppWindowActivation(control: { fake.control })
        activation.opened(.main)
        #expect(fake.policy == .regular)
        activation.opened(.settings)
        activation.closed(.main)
        #expect(fake.policy == .regular, "Settings is still open")
        activation.closed(.settings)
        #expect(fake.policy == .accessory)
        #expect(fake.sets == [.regular, .accessory], "no redundant policy changes")
        activation.closed(.settings)
        #expect(fake.sets.count == 2, "a second close changes nothing")
    }

    /// The player's control refuses to leave `.regular` while a shell window is open, so a lecture
    /// closed in front of the main window doesn't take away the menus; with no shell window it
    /// restores as before. Fails if `ActivationPolicyControl.guarded` stops asking.
    @Test func playerRestoreWaitsForTheShellWindows() {
        let fake = FakePolicy()
        let activation = AppWindowActivation(control: { fake.control })
        let player = ActivationPolicyControl.guarded(fake.control, allowsDemotion: { activation.allowsDemotion })
        player.set(.regular) // The lecture opens first.
        activation.opened(.main)
        player.set(.accessory) // The lecture closes under the main window.
        #expect(fake.policy == .regular, "refused while the main window is open")
        activation.closed(.main)
        #expect(fake.policy == .accessory, "the last window demotes instead")
        player.set(.regular)
        player.set(.accessory)
        #expect(fake.policy == .accessory, "with no shell window the player restores as before")
    }

    /// A Dock click while BeepBar runs in the menu bar with every window closed must open the main
    /// window. Fails if the reopen handler goes back to acting on unfinished setup only.
    @Test func dockReopenShowsTheMainWindowWhenNoneIsVisible() {
        typealias D = AppDelegate
        #expect(D.reopenShowsMainWindow(hasVisibleWindows: false, needsOnboarding: false))
        #expect(D.reopenShowsMainWindow(hasVisibleWindows: false, needsOnboarding: true))
        #expect(D.reopenShowsMainWindow(hasVisibleWindows: true, needsOnboarding: true))
        #expect(!D.reopenShowsMainWindow(hasVisibleWindows: true, needsOnboarding: false))
    }
}
