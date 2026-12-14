import SwiftUI
import BeepbarCore

/// Materials-specific geometry composes the existing .row/.thead/.tfoot recipes.
/// The file indentation is the prototype's inline padding-left:34px; each deeper folder adds
/// one disclosure column. Date and size share the same widths in header, folders and files.
nonisolated enum ComponentMaterialsMetrics {
    static let fileIndent: CGFloat = 34
    static let dateWidth: CGFloat = 84
    static let sizeWidth: CGFloat = 64
    static let actionGap: CGFloat = 2
    static let actionLeading: CGFloat = 20
    static let actionRight: CGFloat = 6
    static let scrollTop: CGFloat = 4
    static let slideGap: CGFloat = 16
    static let figureGap: CGFloat = 20
    static let slideVertical: CGFloat = 0.07
    static let slideHorizontal: CGFloat = 0.09
    static let paperTop = RGBA(hex: 0xfbfbfd)
    static let paperBottom = RGBA(hex: 0xeef0f6)
    static let paperInk = RGBA(hex: 0x1d1d24)
}

/// Keep status badges whole, letting the filename truncate first as on the course boards.
/// An inline rename field receives the whole column when no badge is present (#340).
struct ComponentMaterialsNameLayout: Layout {
    nonisolated static func nameWidth(available: CGFloat, badge: CGFloat, gap: CGFloat) -> CGFloat {
        guard badge > 0 else { return max(0, available) }
        // The name keeps at least 96 pt: in a narrow pane (the 960 pt window) a full-width badge
        // used to take the whole column and leave «Lecture 15 …» with no name at all.
        return max(min(max(0, available), 96), available - badge - gap)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? sizes.reduce(0) { $0 + $1.width }
        return CGSize(width: width,
                      height: sizes.map(\.height).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let name = subviews.first else { return }
        let badge = subviews.count > 1 ? subviews[1].sizeThatFits(.unspecified) : .zero
        let width = Self.nameWidth(available: bounds.width, badge: badge.width, gap: ComponentMetrics.row.gap)
        name.place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading,
                   proposal: ProposedViewSize(width: width, height: bounds.height))
        if subviews.count > 1 {
            subviews[1].place(at: CGPoint(x: bounds.minX + width + ComponentMetrics.row.gap, y: bounds.midY), anchor: .leading,
                              proposal: ProposedViewSize(width: min(badge.width, max(0, bounds.width - width - ComponentMetrics.row.gap)), height: badge.height))
        }
    }
}

/// Synchronous tap decisions shared by the independent single/double-tap recognizers (#340).
nonisolated enum ComponentMaterialsTapPolicy {
    enum Action: Equatable { case select, preview }

    /// Unknown tap counts have no action; a single tap never waits for a second tap.
    static func action(for count: Int) -> Action? {
        switch count {
        case 1: .select
        case 2: .preview
        default: nil
        }
    }
}

/// Live handlers for the row's hover actions (rename and trash enablement come from the model).
struct ComponentMaterialsLive {
    var rename: () -> Void
    var trash: () -> Void
    var renameEnabled: Bool
    var trashEnabled: Bool
}

/// A tree-table row with a name slot for the wave-5-disabled inline rename field.
struct ComponentMaterialsRow<Name: View>: View {
    let title: String
    var fileExtension = ""
    var depth = 0
    var folder = false
    var expanded = false
    var selected = false
    var fresh = false
    var badge: String? = nil
    var modified = ""
    var size = ""
    var hueIndex = 0
    var toggle: () -> Void = {}
    var select: () -> Void = {}
    var preview: (() -> Void)? = nil
    var menuItems: [ComponentMenu.Item] = []
    /// Only resolve destinations when the popup is actually presented (#335 hang).
    var lazyMenuItems: (() -> [ComponentMenu.Item])? = nil
    var mutationHelp = ""
    /// Live rename/trash handlers. `nil` keeps the read-only fixture buttons (disabled, with
    /// `mutationHelp`). They live on the row itself so there is a single action overlay and a
    /// single hover region (a second overlay used to draw over the date and lose the hover).
    var live: ComponentMaterialsLive? = nil
    @ViewBuilder var name: Name
    @State private var hovering = false
    @State private var menuOpen = false

    var body: some View {
        HStack(spacing: ComponentMetrics.row.gap) {
            if folder {
                ComponentDisclosure(label: title, expanded: expanded, action: toggle)
            }
            ComponentFileIcon(fileExtension: fileExtension, folder: folder, hueIndex: hueIndex)
            ComponentMaterialsNameLayout {
                name.font(BeepbarStyle.font(BeepbarStyle.TypeSize.body, fresh ? .bold : .medium))
                    .foregroundStyle(BeepbarStyle.Tokens.label.color)
                    .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("materials-name")
                if let badge { Pill(text: badge, style: fresh ? .new : .neutral, compressible: true).clipped().help(badge) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // Reserve the same columns in both states. The actions replace metadata rather
            // than painting over it; a translucent hover gradient cannot hide date glyphs.
            Text(modified).frame(width: ComponentMaterialsMetrics.dateWidth, alignment: .trailing)
                .opacity(showsActions ? 0 : 1).accessibilityHidden(showsActions)
                .motionAnimation(BeepbarStyle.Motion.rowHover, value: showsActions)
            Text(size).frame(width: ComponentMaterialsMetrics.sizeWidth, alignment: .trailing)
                .opacity(showsActions ? 0 : 1).accessibilityHidden(showsActions)
                .motionAnimation(BeepbarStyle.Motion.rowHover, value: showsActions)
        }
        .font(BeepbarStyle.font(BeepbarStyle.TypeSize.small)).monospacedDigit()
        .foregroundStyle(BeepbarStyle.Tokens.secondary.color)
        .padding(.leading, leading).padding(.trailing, ComponentMetrics.row.horizontal)
        .frame(height: ComponentMetrics.row.height)
        .background((selected ? BeepbarStyle.Tokens.rowSelected : hovering ? BeepbarStyle.Tokens.rowHover : ComponentTokens.clear).color,
                    in: RoundedRectangle(cornerRadius: ComponentMetrics.row.radius))
        // `.row { transition: background-color .12s }`
        .motionAnimation(BeepbarStyle.Motion.rowHover, value: hovering)
        .motionAnimation(BeepbarStyle.Motion.rowHover, value: selected)
        .contentShape(Rectangle())
        // Selection is delivered independently of the double-click recognizer's timeout.
        .simultaneousGesture(TapGesture(count: 1).onEnded { handleTap(count: 1) })
        .simultaneousGesture(TapGesture(count: 2).onEnded { handleTap(count: 2) })
        .overlay(alignment: .trailing) {
            if showsActions, let preview {
                HStack(spacing: ComponentMaterialsMetrics.actionGap) {
                    IconButton(systemImage: "eye", label: tr("Anteprima (Spazio)", "Preview (Space)"), action: preview)
                    IconButton(systemImage: "pencil", label: tr("Rinomina", "Rename"), action: live?.rename ?? {})
                        .disabled(!(live?.renameEnabled ?? false)).help(live == nil ? mutationHelp : "")
                    IconButton(systemImage: "trash", label: tr("Sposta nel Cestino", "Move to Trash"), action: live?.trash ?? {})
                        .disabled(!(live?.trashEnabled ?? false)).help(live == nil ? mutationHelp : "")
                    IconButton(systemImage: "ellipsis", label: tr("Altre azioni", "More actions"), action: { menuOpen.toggle() })
                        .dropdownPresenting($menuOpen) { lazyMenuItems?() ?? menuItems }
                }
                .padding(.leading, ComponentMaterialsMetrics.actionLeading)
                .background(LinearGradient(colors: [ComponentTokens.clear.color, (selected ? BeepbarStyle.Tokens.rowSelected : BeepbarStyle.Tokens.rowHover).color], startPoint: .leading, endPoint: .trailing)
                    // The fade is only paint: as a hit target it swallowed clicks on the date/size area of a hovered
                    // row, so they neither selected nor opened the file. Only the buttons take clicks.
                    .allowsHitTesting(false))
                .padding(.trailing, ComponentMaterialsMetrics.actionRight)
                // `.row .acts { translate: 6px 0; transition: opacity .12s, translate .22s var(--ease) }`
                .transition(.opacity.combined(with: .offset(x: 6)))
            }
        }
        // The hover is tracked AFTER the overlay: `.onHover` only covers the view it modifies, so
        // placed before the overlay the trailing buttons were outside it and moving the pointer
        // onto them ended the hover, removing the actions before they could be clicked.
        .onHover { hovering = $0 }
        .motionAnimation(BeepbarStyle.Motion.ease(0.22), value: showsActions)
    }

    /// Selection and the open popup keep the same action presentation as pointer hover.
    var showsActions: Bool { !folder && preview != nil && (hovering || selected || menuOpen) }

    /// Dispatch before returning: no timer or asynchronous hop may postpone selection.
    func handleTap(count: Int) {
        switch ComponentMaterialsTapPolicy.action(for: count) {
        case .select: select()
        case .preview: preview?()
        case nil: break
        }
    }

    private var leading: CGFloat {
        let step = ComponentMetrics.disclosure.width + ComponentMetrics.row.gap
        return folder ? ComponentMetrics.row.horizontal + CGFloat(depth) * step
            : ComponentMaterialsMetrics.fileIndent + CGFloat(max(0, depth - 1)) * step
    }
}

/// Sortable .thead; callers own the sort decision, so this component never reads the listing.
struct ComponentMaterialsHeader: View {
    let selected: String
    let ascending: Bool
    var sort: (String) -> Void
    var body: some View {
        HStack(spacing: ComponentMetrics.header.gap) {
            column("name", tr("Nome", "Name"), width: nil)
            column("date", tr("Modificato", "Modified"), width: ComponentMaterialsMetrics.dateWidth)
            column("size", tr("Dimensione", "Size"), width: ComponentMaterialsMetrics.sizeWidth)
        }
        .font(BeepbarStyle.font(ComponentMetrics.header.font, .semibold))
        .foregroundStyle(BeepbarStyle.Tokens.secondary.color)
        .padding(.horizontal, ComponentMetrics.header.horizontal).frame(height: ComponentMetrics.header.height)
        .overlay(alignment: .bottom) { Rectangle().fill(BeepbarStyle.Tokens.hair.color).frame(height: 0.5) }
    }
    private func column(_ id: String, _ title: String, width: CGFloat?) -> some View {
        Button { sort(id) } label: {
            HStack(spacing: ComponentMaterialsMetrics.scrollTop) {
                Text(title)
                if id == selected {
                    Image(systemName: ascending ? "chevron.down" : "chevron.up")
                        .font(BeepbarStyle.font(BeepbarStyle.TypeSize.micro))
                }
            }.frame(width: width, alignment: .trailing)
                .frame(maxWidth: width == nil ? .infinity : nil, alignment: .leading)
        }.buttonStyle(.plain).componentFocus(BeepbarStyle.Radius.control)
        .accessibilityValue(id == selected ? (ascending ? tr("Crescente", "Ascending") : tr("Decrescente", "Descending")) : "")
    }
}

/// .tfoot with the separate blue excluded-files link shown on the course boards.
struct ComponentMaterialsFooter: View {
    let text: String
    var link: String?
    var toggle: () -> Void = {}
    var body: some View {
        HStack(spacing: ComponentMetrics.footer.gap) {
            Text(text).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
            if let link { ComponentLink(title: link, action: toggle) }
        }.font(BeepbarStyle.font(ComponentMetrics.footer.font))
            .foregroundStyle(BeepbarStyle.Tokens.secondary.color)
            .padding(.horizontal, ComponentMetrics.footer.horizontal).frame(height: ComponentMetrics.footer.height)
            .overlay(alignment: .top) { Rectangle().fill(BeepbarStyle.Tokens.hair.color).frame(height: 0.5) }
    }
}

#if DEBUG
/// Synthetic slide for board previews only. Native Quick Look displays the actual document in
/// the injected/live table; no sample PDF is written, bundled, or opened by the harness.
struct ComponentMaterialsDocument: View {
    var body: some View {
        GeometryReader { proxy in
        VStack(alignment: .leading, spacing: ComponentMaterialsMetrics.slideGap) {
            Text(tr("NAML · Slide", "NAML · Slides"))
                .font(BeepbarStyle.font(BeepbarStyle.TypeSize.caption, .bold))
                .foregroundStyle(CoursePalette.hues[1].light.color)
            Text(tr("Gradient descent", "Gradient descent"))
                .font(BeepbarStyle.font(BeepbarStyle.TypeSize.hero, .bold))
            Spacer(minLength: 0)
            HStack(spacing: ComponentMaterialsMetrics.figureGap) {
                Canvas { context, size in
                    for fraction in [0.35, 0.6, 0.85] {
                        let rect = CGRect(x: size.width * (1 - fraction) / 2, y: size.height * (1 - fraction) / 2,
                                          width: size.width * fraction, height: size.height * fraction)
                        context.stroke(Path(ellipseIn: rect), with: .color(BeepbarStyle.Tokens.tertiary.color))
                    }
                    var path = Path()
                    path.move(to: CGPoint(x: size.width * 0.1, y: size.height * 0.1))
                    path.addLine(to: CGPoint(x: size.width * 0.3, y: size.height * 0.7))
                    path.addLine(to: CGPoint(x: size.width * 0.65, y: size.height * 0.5))
                    context.stroke(path, with: .color(CoursePalette.hues[1].light.color), lineWidth: ComponentMetrics.focusWidth)
                }
                Text(tr("Con il momentum le oscillazioni lungo le direzioni ripide si smorzano e la discesa accelera lungo la valle.",
                        "With momentum, oscillations along steep directions dampen and descent accelerates along the valley."))
                    .font(BeepbarStyle.font(BeepbarStyle.TypeSize.body))
            }
            Spacer(minLength: 0)
            Text(tr("xₖ₊₁ = xₖ − η ∇f(xₖ) + β (xₖ − xₖ₋₁)", "xₖ₊₁ = xₖ − η ∇f(xₖ) + β (xₖ − xₖ₋₁)"))
                .font(.system(size: BeepbarStyle.TypeSize.title, design: .serif)).italic()
        }
        .padding(.vertical, proxy.size.width * ComponentMaterialsMetrics.slideVertical)
        .padding(.horizontal, proxy.size.width * ComponentMaterialsMetrics.slideHorizontal)
        .foregroundStyle(ComponentMaterialsMetrics.paperInk.color)
        .background(LinearGradient(colors: [ComponentMaterialsMetrics.paperTop.color, ComponentMaterialsMetrics.paperBottom.color], startPoint: .topLeading, endPoint: .bottomTrailing))
        }
    }
}
#endif

/// Preferences carry presentation only, never URLs or file operations. SwiftUI transports this
/// value through layout; the view builder is invoked solely by the main-actor overlay host.
struct ComponentMaterialsOverlay {
    enum Kind { case quickLook, context, trash }
    let kind: Kind
    var anchor: Anchor<CGRect>? = nil
    var menuHeight: CGFloat = 0
    var menuRowOffset: CGFloat = 0
    let content: @MainActor (CGSize) -> AnyView
}

/// A leaf publishes a row anchor or panel; the page consumes it after all pane clipping.
nonisolated enum ComponentMaterialsOverlayKey: PreferenceKey {
    static var defaultValue: [ComponentMaterialsOverlay] { [] }
    static func reduce(value: inout [ComponentMaterialsOverlay], nextValue: () -> [ComponentMaterialsOverlay]) {
        value += nextValue()
    }
}

/// The shell uses page scope for panels/menus and window scope for the centred toast;
/// standalone previews host both. Never install inside the materials pane: an HSplitView clips oversized descendants even when they use an overlay.
struct ComponentMaterialsOverlayHost: ViewModifier {
    enum Scope { case page, window, standalone }
    var scope: Scope = .standalone

    func body(content: Content) -> some View {
        content.overlayPreferenceValue(ComponentMaterialsOverlayKey.self) { overlays in
            let presented = overlays.filter {
                scope == .standalone || (($0.kind == .trash) == (scope == .window))
            }
            GeometryReader { proxy in
                ForEach(presented.indices, id: \.self) { index in
                    let overlay = presented[index]
                    switch overlay.kind {
                    case .quickLook:
                        EmptyView()
                    case .context:
                        if let anchor = overlay.anchor {
                            let origin = Self.menuOrigin(row: proxy[anchor], page: proxy.size, height: overlay.menuHeight, rowOffset: overlay.menuRowOffset)
                            overlay.content(proxy.size).frame(width: ComponentMetrics.menu.width)
                                .fixedSize(horizontal: false, vertical: true)
                                .menuEntrance()
                                .offset(x: origin.x, y: origin.y)
                        }
                    case .trash:
                        EmptyView()
                    }
                }
                // Quick Look holds its exit frame; ComponentToast owns its own timeout and exit.
                let quickLook = presented.first { $0.kind == .quickLook }
                HeldPresence(isPresented: quickLook != nil, exitDuration: 0.16) {
                    if let quickLook { quickLook.content(proxy.size).frame(maxWidth: .infinity, maxHeight: .infinity) }
                } held: { view, shown in view.modifier(QuickLookMotion(shown: shown)) }
                let trash = presented.first { $0.kind == .trash }
                if let trash {
                    trash.content(proxy.size)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, ComponentMetrics.header.horizontal)
                        .padding(.bottom, Self.trashBottomInset)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                }
            }
        }
    }

    /// Keep the full footer and one gap visible, even when the banner wraps on a narrow page.
    nonisolated static var trashBottomInset: CGFloat { ComponentMetrics.footer.height + ComponentMetrics.toast.gap }

    /// Align the Rename item with the target row, as on AppCourseCtx, instead of centring
    /// the entire (potentially tall) menu on it. Resolve the row anchor in the page host so
    /// split-pane offsets, scrolling and resizing all participate in placement (#340).
    nonisolated static func menuOrigin(row: CGRect, page: CGSize, height: CGFloat, rowOffset: CGFloat) -> CGPoint {
        CGPoint(x: max(0, min(row.midX - ComponentMetrics.menu.width / 2, page.width - ComponentMetrics.menu.width)),
                y: max(0, min(row.midY - rowOffset, page.height - height)))
    }

    /// Measure the target item's centre using the same rows/separators as ComponentMenu.
    static func menuRowOffset(items: [ComponentMenu.Item], id: String) -> CGFloat {
        var offset = ComponentMetrics.menu.padding
        for item in items {
            if item.separatorBefore { offset += 2 * ComponentMetrics.menuSeparatorVertical + 0.5 }
            if item.id == id { return offset + ComponentMetrics.menuItem.height / 2 }
            offset += ComponentMetrics.menuItem.height
        }
        return ComponentMetrics.menu.padding + ComponentMetrics.menuItem.height / 2
    }

    static func menuHeight(items: [ComponentMenu.Item]) -> CGFloat {
        CGFloat(items.count) * ComponentMetrics.menuItem.height
            + CGFloat(items.filter(\.separatorBefore).count) * (2 * ComponentMetrics.menuSeparatorVertical + 0.5)
            + 2 * ComponentMetrics.menu.padding
    }
}
