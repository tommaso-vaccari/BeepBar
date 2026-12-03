import AppKit
import SwiftUI
import BeepbarCore

// Slice 3h (issue #337 skeleton): Settings in its own window, opened with ⌘, from the app menu,
// the sidebar gear, the account menu and the menu bar. Until 3h it hosts today's `SettingsPage`
// unchanged, with today's section list beside it.

/// Owns the Settings window. An AppKit window and not SwiftUI's `Settings` scene: BeepBar is an
/// accessory app driven from AppKit (the status item, notifications), and opening that scene
/// from there has no supported API on macOS 14 (`openSettings` needs a SwiftUI environment, the
/// `showSettingsWindow:` selector is private). The window is built on demand and dropped on close,
/// like the main window (quiet at rest).
@MainActor final class SettingsWindowController: NSObject, NSWindowDelegate {
    static let shared = SettingsWindowController()
    private var window: NSWindow?
    private let model = SettingsScreenModel()

    var isOpen: Bool { window?.isVisible == true }
    var isKey: Bool { window?.isKeyWindow == true }

    /// Opens Settings on `section`, or on the section it was left on (General the first time).
    func show(_ authentication: WeBeepAuthenticationController, section: SettingsSection? = nil) {
        if let section { model.section = section }
        // Regular while Settings is open (#337 P1-1), before activating.
        AppWindowActivation.shared.recordings = { [weak authentication] in authentication?.recordingsIfCreated }
        AppWindowActivation.shared.opened(.settings)
        NSApp.activate()
        if let window {
            window.makeKeyAndOrderFront(nil)
            return
        }
        let controller = NSHostingController(rootView: SettingsScreen(authentication: authentication, model: model))
        controller.sizingOptions = [.minSize]
        controller.sceneBridgingOptions = [.title, .toolbars]
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 600),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.toolbarStyle = .unified
        window.contentViewController = controller
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 820, height: 600))
        window.title = tr("Impostazioni", "Settings")
        window.delegate = self
        if !window.setFrameUsingName("BeepbarSettingsWindow") { window.center() }
        window.setFrameAutosaveName("BeepbarSettingsWindow")
        self.window = window
        window.makeKeyAndOrderFront(nil)
    }

    /// `nonisolated` with the body behind the main-actor hop, as `ConfigurationWindowController`
    /// (issue #30).
    nonisolated func windowWillClose(_ notification: Notification) {
        Task { @MainActor [weak self] in
            guard let self, let window = self.window, !window.isVisible else { return }
            window.delegate = nil
            self.window = nil
            AppWindowActivation.shared.closed(.settings)
        }
    }
}

/// The section Settings shows; kept while the app runs so ⌘, reopens where the user was.
@MainActor final class SettingsScreenModel: ObservableObject {
    @Published var section: SettingsSection = .general
}

/// Today's Settings: the sections on the left, `SettingsPage` on the right.
struct SettingsScreen: View {
    @ObservedObject var authentication: WeBeepAuthenticationController
    @ObservedObject var model: SettingsScreenModel
    @State private var showSignOutConfirmation = false

    private var isPolimi: Bool { authentication.selectedSite.university == .polimi }
    private var shown: SettingsSection { SettingsSection.shown(model.section, isPolimi: isPolimi) }

    var body: some View {
        NavigationSplitView {
            List(selection: Binding<SettingsSection?>(get: { shown }, set: { if let value = $0 { model.section = value } })) {
                ForEach(SettingsSection.visible(isPolimi: isPolimi)) { section in
                    Label { Text(section.title) } icon: { SettingsIconTile(section: section) }
                        .tag(section)
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 180, ideal: 210, max: 280)
        } detail: {
            SettingsPage(authentication: authentication, section: shown, requestSignOut: { showSignOutConfirmation = true })
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .navigationTitle(tr("Impostazioni", "Settings"))
                .navigationSubtitle(shown.title)
        }
        .frame(minWidth: 680, minHeight: 460)
        .modifier(SignOutConfirmation(authentication: authentication, isPresented: $showSignOutConfirmation))
        .id(authentication.language)
        .environment(\.locale, authentication.language.locale)
    }
}

/// A 20 pt rounded colour tile with a white symbol, System Settings style.
struct SettingsIconTile: View {
    let section: SettingsSection

    var body: some View {
        Image(systemName: section.systemImage)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 20, height: 20)
            .background(section.tint.gradient, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
    }
}
