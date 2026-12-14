import AppKit
import BeepbarCore
import SwiftUI

/// The AppKit target owns only an immutable action. Never cross into app state in its thunk
/// (#30): the action runs after the main-actor hop, once menu tracking has returned.
final class CourseMenuAction: NSObject, @unchecked Sendable {
    private let action: @MainActor @Sendable () -> Void
    private weak var trackingMenu: NSMenu?
    init(menu: NSMenu? = nil, _ action: @escaping @MainActor @Sendable () -> Void) {
        self.trackingMenu = menu
        self.action = action
        super.init()
    }
    /// Not named `perform(_:)`: `#selector` would resolve to NSObject's `performSelector:`, and
    /// AppKit would then pass the menu item itself as a selector, so no item did anything (#372).
    @objc nonisolated func runMenuAction(_ sender: Any?) {
        trackingMenu?.cancelTracking()
        Task { @MainActor [action] in action() }
    }
}

/// The menu and its view are prepared by SwiftUI on the main actor. The AppKit event callback
/// reads only that published menu, never the authentication controller or router.
private final class CourseMenuHost<Content: View>: NSHostingView<Content> {
    nonisolated(unsafe) var contextMenuSnapshot: NSMenu?

    nonisolated override func rightMouseDown(with event: NSEvent) {
        guard let menu = contextMenuSnapshot else { return }
        // Synchronous native tracking, as in StatusItemController's secondary menu. Starting
        // tracking inside a main-actor job would prevent subsequent hops until it closes.
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }
}

/// Only synced course rows need a custom AppKit menu; the hosted row keeps its normal SwiftUI
/// primary-click action and accessibility. No transparent overlay intercepts sidebar clicks.
struct CourseContextMenu<Content: View>: NSViewRepresentable {
    let menu: NSMenu
    @ViewBuilder var content: Content

    func makeNSView(context: Context) -> NSHostingView<Content> {
        let host = CourseMenuHost(rootView: content)
        host.contextMenuSnapshot = menu
        host.menu = menu
        // `sizeThatFits` gives the size. With an intrinsic size of its own the nested host invalidates
        // the outer layout from inside the constraint pass, which can repeat until AppKit raises
        // «more Update Constraints in Window passes than there are views» and the app dies.
        host.sizingOptions = []
        return host
    }

    func updateNSView(_ nsView: NSHostingView<Content>, context: Context) {
        nsView.rootView = content
        nsView.menu = menu
        (nsView as? CourseMenuHost<Content>)?.contextMenuSnapshot = menu
    }

    /// The nested hosting view must fill the sidebar proposal rather than contributing an
    /// unrelated intrinsic width; its height is exactly the original sidebar button's height.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSHostingView<Content>, context: Context) -> NSSize? {
        NSSize(width: proposal.width ?? nsView.fittingSize.width, height: ShellMetrics.rowHeight)
    }

}

/// Keyboard focus and selection are separate: arrows explore, Return/Space commits, Escape
/// cancels. Invalid indices and a missing account scope can never dispatch a course choice.
nonisolated enum CourseColorMenuPolicy {
    enum Key: Equatable { case previous, next, choose, escape }
    enum Effect: Equatable { case focus(Int), choose(Int), close, none }
    static func key(_ key: Key, focused: Int, enabled: Bool, count: Int = CoursePalette.hues.count) -> Effect {
        if key == .escape { return .close }
        guard enabled, count > 0 else { return .none }
        let index = min(max(focused, 0), count - 1)
        switch key {
        case .previous: return .focus((index + count - 1) % count)
        case .next: return .focus((index + 1) % count)
        case .choose: return .choose(index)
        case .escape: return .close
        }
    }
    @MainActor static func choose(_ index: Int, courseID: Int64, enabled: Bool,
                                  dispatch: (Int, Int64) -> Void) {
        guard enabled, CoursePalette.hues.indices.contains(index) else { return }
        dispatch(index, courseID)
    }
}

/// The menu owns its custom view; a weak reference back avoids retaining that entire graph
/// after tracking ends. Only AppKit tracking is touched here, never application actor state.
final class CourseMenuTracking {
    weak var menu: NSMenu?
    init(_ menu: NSMenu) { self.menu = menu }
    func close() { menu?.cancelTracking() }
}

/// AppCourseMenu `.mhd` and `.swr`, including its label-colour ring rather than the system accent.
/// SwiftUI handles these view actions; all Objective-C targets live in CourseMenuAction above.
struct CourseColorMenuView: View {
    let selected: Int
    let enabled: Bool
    let courseID: Int64
    let tracking: CourseMenuTracking
    let dispatch: @MainActor @Sendable (Int, Int64) -> Void
    @State private var keyboardNavigation = false
    @State private var focused: Int
    @FocusState private var hasFocus: Bool
    @Environment(\.colorScheme) private var scheme

    init(selected: Int, enabled: Bool, courseID: Int64, menu: NSMenu, dispatch: @escaping @MainActor @Sendable (Int, Int64) -> Void) {
        self.selected = selected
        self.enabled = enabled
        self.courseID = courseID
        self.tracking = CourseMenuTracking(menu)
        self.dispatch = dispatch
        _focused = State(initialValue: selected)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(tr("Colore", "Colour"))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(BeepbarStyle.Tokens.secondary.color)
                .padding(.top, 4).padding(.bottom, 2)
                .accessibilityHidden(true)
            HStack(spacing: 6) {
                ForEach(Array(CoursePalette.hues.enumerated()), id: \.offset) { index, hue in
                    Button { choose(index) } label: {
                        // Prototipo's swatches use the first (light) hex in both appearances
                        // (`hex: pp[1]`), and `.swr button.on` replaces the inset hairline with the ring.
                        Circle().fill(hue.light.color)
                            .overlay { if selected != index { Circle().strokeBorder(.black.opacity(0.2), lineWidth: 0.5) } }
                            .frame(width: 16, height: 16)
                            .overlay {
                                if selected == index {
                                    Circle().stroke(BeepbarStyle.Tokens.label.color, lineWidth: 1.5)
                                        .padding(-2.75)
                                }
                            }
                            .overlay {
                                if keyboardNavigation && hasFocus && focused == index {
                                    Circle().stroke(BeepbarStyle.Tokens.focus.color, lineWidth: 1).padding(-5)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .disabled(!enabled)
                    .accessibilityRepresentation {
                        CourseSwatchAccessibility(name: hue.name, selected: selected == index, enabled: enabled, tracking: tracking) {
                            CourseColorMenuPolicy.choose(index, courseID: courseID, enabled: enabled, dispatch: dispatch)
                        }
                        // SwiftUI exposes a proxy for this representation. Give that proxy the
                        // localized hue too; the native button's AX label alone is not forwarded.
                        .accessibilityLabel(Text(hue.name))
                    }
                }
            }
            .padding(.top, 4).padding(.bottom, 6)
        }
        .padding(.horizontal, 9)
        .frame(width: 240, alignment: .leading)
        .opacity(enabled ? 1 : 0.4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(tr("Colore", "Colour"))
        .focusable(enabled).focused($hasFocus)
        .focusEffectDisabled()
        .onAppear { hasFocus = enabled }
        .onKeyPress(.leftArrow) { handle(.previous) }
        .onKeyPress(.upArrow) { handle(.previous) }
        .onKeyPress(.rightArrow) { handle(.next) }
        .onKeyPress(.downArrow) { handle(.next) }
        .onKeyPress(.return) { handle(.choose) }
        .onKeyPress(.space) { handle(.choose) }
        .onKeyPress(.escape) { handle(.escape) }
    }

    private func choose(_ index: Int) {
        guard enabled else { return }
        tracking.close()
        // End native tracking before publishing a new course colour (#30). The same rule is
        // used by the native radio target, which closes before its main-actor hop.
        Task { @MainActor [dispatch, courseID] in
            CourseColorMenuPolicy.choose(index, courseID: courseID, enabled: true, dispatch: dispatch)
        }
    }

    private func handle(_ key: CourseColorMenuPolicy.Key) -> KeyPress.Result {
        switch CourseColorMenuPolicy.key(key, focused: focused, enabled: enabled) {
        case .focus(let index):
            keyboardNavigation = true
            focused = index
        case .choose(let index): choose(index)
        case .close: tracking.close()
        case .none: return .ignored
        }
        return .handled
    }
}

/// A native radio button supplies the real AXRadioButton role, title and checked value; a
/// SwiftUI button with a selected trait alone would still announce itself as a push button.
struct CourseSwatchAccessibility: NSViewRepresentable {
    let name: String
    let selected: Bool
    let enabled: Bool
    let tracking: CourseMenuTracking
    let choose: @MainActor @Sendable () -> Void

    func makeCoordinator() -> CourseMenuAction { CourseMenuAction(menu: tracking.menu, choose) }
    func makeNSView(context: Context) -> NSButton {
        let button = NSButton()
        button.setButtonType(.radio)
        button.target = context.coordinator
        button.action = #selector(CourseMenuAction.runMenuAction(_:))
        return button
    }
    func updateNSView(_ button: NSButton, context: Context) {
        button.title = name
        button.setAccessibilityLabel(name)
        button.state = selected ? .on : .off
        button.isEnabled = enabled
    }
}
