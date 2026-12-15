import BeepbarCore
import SwiftUI
import AppKit
import CoreImage

/// .fi/.fold: reusable file glyphs, including the prototype's asymmetric document corners.
struct ComponentFileIcon: View {
    var fileExtension: String = "pdf"
    var folder = false
    var hueIndex = 1
    /// A fixed `--c` for the folder instead of a course hue (onboarding's grey `#8e8e93`).
    var folderBase: RGBA? = nil
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        Group {
            if folder {
                let hue = folderBase ?? CoursePalette.hues[hueIndex].solid(for: scheme)
                let tint = hue.mixed(scheme == .dark ? 0.75 : 0.7, with: scheme == .dark ? .black(1) : .white(1)).color
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 2).fill(tint).frame(width: 9, height: 5).offset(y: -3)
                    UnevenRoundedRectangle(topLeadingRadius: 3, bottomLeadingRadius: 4, bottomTrailingRadius: 4, topTrailingRadius: 3)
                        .fill(tint).frame(width: ComponentMetrics.folder.width, height: ComponentMetrics.folder.height)
                }
            } else {
                let shape = UnevenRoundedRectangle(topLeadingRadius: 3, bottomLeadingRadius: 3, bottomTrailingRadius: 3, topTrailingRadius: 7)
                shape.fill(BeepbarStyle.Tokens.surface2.color)
                    .overlay(shape.strokeBorder(BeepbarStyle.Tokens.hair.color, lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.06), radius: 1, y: 1)
                    .overlay(alignment: .bottom) {
                        Text(FileKindColor.label(for: fileExtension)).font(.system(size: ComponentMetrics.fileLabel.font, weight: .heavy))
                            .lineLimit(1).fixedSize().foregroundStyle(.white)
                            .padding(.horizontal, ComponentMetrics.fileLabel.horizontal)
                            .background(FileKindColor.color(for: fileExtension), in: RoundedRectangle(cornerRadius: ComponentMetrics.fileLabel.radius))
                            .padding(.bottom, ComponentMetrics.file.bottom)
                    }.frame(width: ComponentMetrics.file.width, height: ComponentMetrics.file.height)
            }
        }.frame(width: ComponentMetrics.file.width, height: ComponentMetrics.file.height).accessibilityHidden(true)
    }
}

/// .av: initials supplied as data, with the exact neutral 150 degree gradient.
struct ComponentAvatar: View {
    let initials: String
    var body: some View {
        Text(initials).font(.system(size: ComponentMetrics.avatar.font, weight: .bold)).foregroundStyle(.white)
            .frame(width: ComponentMetrics.avatar.width, height: ComponentMetrics.avatar.height)
            .background(LinearGradient(colors: [ComponentTokens.avatarTop.color, ComponentTokens.avatarBottom.color],
                                       startPoint: UnitPoint(x: 0.25, y: 0), endPoint: UnitPoint(x: 0.75, y: 1)), in: Circle())
    }
}

/// .k/.kk: key glyphs are plain values, so no shortcut is implicitly registered by the library.
struct ComponentKeycaps: View {
    let keys: [String]
    var body: some View {
        HStack(spacing: ComponentMetrics.keys.gap) {
            ForEach(Array(keys.enumerated()), id: \.offset) { _, key in
                Text(key).font(.system(size: ComponentMetrics.keycap.font, weight: .medium))
                    .foregroundStyle(BeepbarStyle.Tokens.label.color)
                    .padding(.horizontal, ComponentMetrics.keycap.horizontal)
                    .frame(minWidth: ComponentMetrics.keycap.width, minHeight: ComponentMetrics.keycap.height)
                    .background(BeepbarStyle.Tokens.surface2.color, in: RoundedRectangle(cornerRadius: ComponentMetrics.keycap.radius))
                    .hairlineRing(cornerRadius: ComponentMetrics.keycap.radius)
                    .shadow(color: BeepbarStyle.Tokens.hair.color, radius: 0, y: 1)
            }
        }
    }
}

/// .pane/.grpbox: content surfaces have no glass or specular highlights.
struct ComponentSurface<Content: View>: View {
    var grouped = false
    @ViewBuilder var content: Content
    var body: some View {
        content.background(BeepbarStyle.Tokens.surface.color,
                           in: RoundedRectangle(cornerRadius: grouped ? ComponentMetrics.groupBox.radius : ComponentMetrics.pane.radius))
            .hairlineRing(cornerRadius: grouped ? ComponentMetrics.groupBox.radius : ComponentMetrics.pane.radius)
    }
}

/// `.gt` + `.grpbox`: a settings group, its small caption above a grouped surface of `ComponentFormRow`s.
struct ComponentSettingsGroup<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.system(size: ComponentMetrics.settingsGroupTitle.font, weight: .semibold))
                .foregroundStyle(BeepbarStyle.Tokens.secondary.color)
                .padding(.horizontal, ComponentMetrics.settingsGroupTitle.horizontal)
                .padding(.bottom, ComponentMetrics.settingsGroupTitle.bottom).accessibilityAddTraits(.isHeader)
            ComponentSurface(grouped: true) { VStack(spacing: 0) { MotionCascade(kind: .rows) { content } } }
        }
        // `.setb .gt, .setb .grpbox`: rise .26 s ease (8 pt) whenever a tab brings its groups in.
    }
}

/// .ph: title, optional note and trailing controls; the parent owns the scrollable content.
struct ComponentPaneHeader<Actions: View>: View {
    let title: String
    var note: String? = nil
    @ViewBuilder var actions: Actions
    var body: some View {
        HStack(spacing: ComponentMetrics.paneHeader.gap) {
            // Narrow panes (the 960 pt window): the note gives way first, then the title; the
            // actions («Da link Webex», «+») never truncate.
            Text(title).font(.system(size: 15, weight: .bold)).lineLimit(1).layoutPriority(2).accessibilityAddTraits(.isHeader)
            if let note { Text(note).font(.system(size: 12)).foregroundStyle(BeepbarStyle.Tokens.secondary.color).lineLimit(1).layoutPriority(0) }
            Spacer(minLength: 0)
            actions.fixedSize().layoutPriority(3)
        }.foregroundStyle(BeepbarStyle.Tokens.label.color)
            .padding(ComponentMetrics.paneHeaderPadding)
            .frame(minHeight: ComponentMetrics.paneHeader.height)
    }
}

/// .thead/.tfoot: fixed Finder columns align with FileRow's date and size columns.
struct ComponentTableHeader: View {
    var body: some View {
        HStack(spacing: ComponentMetrics.header.gap) {
            HStack(spacing: 4) {
                Text(tr("Nome", "Name"))
                Image(systemName: "chevron.up").font(.system(size: 9))
            }.frame(maxWidth: .infinity, alignment: .leading)
            Text(tr("Modificato", "Modified")).frame(width: 84, alignment: .trailing)
            Text(tr("Dimensione", "Size")).frame(width: 64, alignment: .trailing)
        }.font(.system(size: ComponentMetrics.header.font, weight: .semibold)).foregroundStyle(BeepbarStyle.Tokens.secondary.color)
            .padding(.horizontal, ComponentMetrics.header.horizontal).frame(height: ComponentMetrics.header.height)
            .overlay(alignment: .bottom) { Rectangle().fill(BeepbarStyle.Tokens.hair.color).frame(height: 0.5) }
    }
}

struct ComponentTableFooter: View {
    let text: String
    var body: some View {
        HStack(spacing: ComponentMetrics.footer.gap) { Text(text) }.font(.system(size: ComponentMetrics.footer.font)).foregroundStyle(BeepbarStyle.Tokens.secondary.color)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, ComponentMetrics.footer.horizontal)
            .frame(height: ComponentMetrics.footer.height)
            .overlay(alignment: .top) { Rectangle().fill(BeepbarStyle.Tokens.hair.color).frame(height: 0.5) }
    }
}

/// .grp/.lh: reusable list group headings, not a page or a data source.
struct ComponentGroupHeader: View {
    let title: String
    var note: String = ""
    var compact = false
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            // `.grp` inherits `.mac`'s line-height 1.35 (16.2 pt line at 12 pt): the natural line is
            // 15 pt, so every week header was 1.2 pt short and the rows below drifted up by that
            // much per header (fidelity AppCourse). `.lh` (compact) has a fixed height.
            Text(title).font(.system(size: compact ? 11 : ComponentMetrics.group.font, weight: .semibold))
                .modifier(GroupHeaderLineHeight(applies: !compact, size: ComponentMetrics.group.font))
            Spacer(minLength: 0)
            Text(note).font(.system(size: 11, weight: compact ? .semibold : .medium)).foregroundStyle(BeepbarStyle.Tokens.secondary.color)
        }.foregroundStyle((compact ? BeepbarStyle.Tokens.secondary : BeepbarStyle.Tokens.label).color)
            .padding(.horizontal, 8).padding(.top, compact ? 8 : 12).padding(.bottom, compact ? 0 : 4)
            .frame(height: compact ? 28 : nil)
    }
}

/// Applies the CSS line height to a non-compact group heading (see `ComponentGroupHeader`).
private struct GroupHeaderLineHeight: ViewModifier {
    let applies: Bool
    let size: CGFloat
    func body(content: Content) -> some View {
        if applies { content.cssLineHeight(size: size) } else { content }
    }
}

/// .disc: disclosure only, without filesystem reads or expansion state beyond the caller's value.
struct ComponentDisclosure: View {
    let label: String
    let expanded: Bool
    var action: () -> Void = {}
    var body: some View {
        Button(action: action) {
            Image(systemName: "chevron.right").font(.system(size: 10)).rotationEffect(.degrees(expanded ? 90 : 0))
                // `.disc .ic { transition: transform .24s var(--ease) }`
                .motionAnimation(BeepbarStyle.Motion.ease(0.24), value: expanded)
                .foregroundStyle(BeepbarStyle.Tokens.secondary.color)
                .frame(width: ComponentMetrics.disclosure.width, height: ComponentMetrics.disclosure.height)
        }.buttonStyle(.plain).componentFocus(2).accessibilityLabel(label)
            .accessibilityValue(expanded ? tr("Espanso", "Expanded") : tr("Compresso", "Collapsed"))
    }
}

/// .alert: a 300 pt glass dialog. It only renders; the caller owns confirmation and dismissal.
struct ComponentAlert<Icon: View, Actions: View>: View {
    let title: String
    let message: String
    @ViewBuilder var icon: Icon
    @ViewBuilder var actions: Actions
    var body: some View {
        VStack(spacing: ComponentMetrics.alert.gap) {
            icon.frame(width: ComponentMetrics.alertIcon.width, height: ComponentMetrics.alertIcon.height)
                .clipShape(RoundedRectangle(cornerRadius: ComponentMetrics.alertIcon.radius)).padding(.bottom, 4)
            // `.alert h2` inherits the body's line-height 1.35, `.alert p` is 1.45.
            Text(title).font(.system(size: ComponentMetrics.alertTitle.font, weight: .bold)).cssLineHeight(size: ComponentMetrics.alertTitle.font)
            Text(message).font(.system(size: ComponentMetrics.alertMessage.font))
                .foregroundStyle(BeepbarStyle.Tokens.secondary.color).cssLineHeight(1.45, size: ComponentMetrics.alertMessage.font).fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 8) { actions }.environment(\.componentFullWidthButtons, true).padding(.top, 8).frame(maxWidth: .infinity)
        }.foregroundStyle(BeepbarStyle.Tokens.label.color).multilineTextAlignment(.center)
            .padding(ComponentMetrics.alertPadding).frame(width: ComponentMetrics.alert.width)
            .componentGlass(ComponentMetrics.alert.radius, menu: true)
            .accessibilityElement(children: .contain)
    }
}

/// .dd/.mi/.msep/.mhd: the menu renderer takes plain items and closures, with no global commands.
struct ComponentMenu: View {
    struct Item: Identifiable {
        let id: String
        let title: String
        var subtitle: String? = nil
        var shortcut: String = ""
        var symbol: String? = nil
        var checked: Bool? = nil
        var destructive = false
        var disabled = false
        var separatorBefore = false
        var action: () -> Void = {}
    }
    var heading: String? = nil
    let items: [Item]
    var video = false
    var opaque = false
    var dismiss: () -> Void = {}
    @State private var hoveredItemID: String?
    @FocusState private var focusedItemID: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let heading {
                Text(heading).font(.system(size: 11, weight: .semibold)).foregroundStyle(BeepbarStyle.Tokens.secondary.color)
                    .padding(.horizontal, 9).padding(.top, 4).padding(.bottom, 2)
            }
            ForEach(items) { item in
                if item.separatorBefore {
                    Rectangle().fill(BeepbarStyle.Tokens.hair.color).frame(height: 0.5).padding(.horizontal, 9).padding(.vertical, ComponentMetrics.menuSeparatorVertical)
                }
                ComponentMenuItem(item: item, active: (hoveredItemID ?? focusedItemID) == item.id && !item.disabled,
                                  video: video, readableDisabled: opaque, dismiss: dismiss)
                    .focused($focusedItemID, equals: item.id)
                    .focusEffectDisabled()
                    .onHover { hovering in
                        if hovering { hoveredItemID = item.id }
                        else if hoveredItemID == item.id { hoveredItemID = nil }
                    }
            }
        }.padding(video ? ComponentMetrics.videoMenu.padding : ComponentMetrics.menu.padding).frame(minWidth: video ? ComponentMetrics.videoMenu.width : ComponentMetrics.menu.width)
            .modifier(ComponentMenuSurface(video: video, opaque: opaque))
            .accessibilityElement(children: .contain)
            .onChange(of: focusedItemID) { hoveredItemID = nil }
    }
}

/// Drawn sample menus use the menu tint at full opacity in both appearances. A translucent
/// material can reveal the underlying filename through destination labels (#340).
private struct ComponentMenuSurface: ViewModifier {
    var video: Bool
    var opaque: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if opaque {
            content.background(ComponentMenu.opaqueColor.color, in: RoundedRectangle(cornerRadius: ComponentMetrics.menu.radius))
                .hairlineRing(cornerRadius: ComponentMetrics.menu.radius)
                .shadow(color: BeepbarStyle.Tokens.drop.color, radius: 22, y: 18)
        } else {
            content.componentGlass(video ? ComponentMetrics.videoMenu.radius : ComponentMetrics.menu.radius,
                                   menu: true, tint: video ? ComponentTokens.videoMenu : nil)
        }
    }
}

extension ComponentMenu {
    nonisolated static var opaqueColor: ColorToken {
        ColorToken(light: ComponentTokens.glassMenu.light.with(alpha: 1), dark: ComponentTokens.glassMenu.dark.with(alpha: 1))
    }
}

private struct ComponentMenuItem: View {
    let item: ComponentMenu.Item
    let active: Bool
    var video = false
    var readableDisabled = false
    var dismiss: () -> Void = {}
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let activeInk = BeepbarStyle.Tokens.onAccent.color
        let activeFill = scheme == .dark
            ? (item.destructive ? BeepbarStyle.Tokens.bad : BeepbarStyle.Tokens.new).color
            : (item.destructive ? BeepbarStyle.Tokens.badInk : BeepbarStyle.Tokens.newInk).color
        Button { dismiss(); item.action() } label: {
            HStack(spacing: ComponentMetrics.menuItem.gap) {
                if let checked = item.checked { Text(checked ? "✓" : "").font(.system(size: 12)).frame(width: 12).padding(.leading, -3) }
                if let symbol = item.symbol { Image(systemName: symbol).frame(width: 15, height: 15)
                    .foregroundStyle(active ? activeInk : BeepbarStyle.Tokens.secondary.color) }
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.title)
                    if let subtitle = item.subtitle { Text(subtitle).font(.system(size: 11)).foregroundStyle(active ? activeInk : video ? .white.opacity(0.6) : BeepbarStyle.Tokens.secondary.color) }
                }.fixedSize(horizontal: false, vertical: true) // a wrapped subtitle grows the row instead of being squeezed over the title
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(item.shortcut).font(.system(size: ComponentMetrics.menuKey.font)).tracking(0.5)
                    .foregroundStyle(item.disabled ? BeepbarStyle.Tokens.tertiary.color : active ? activeInk : BeepbarStyle.Tokens.secondary.color)
            }.font(.system(size: ComponentMetrics.menuItem.font))
                .foregroundStyle(item.disabled ? (readableDisabled ? BeepbarStyle.Tokens.secondary.color : BeepbarStyle.Tokens.tertiary.color) : active ? activeInk : video ? .white : item.destructive ? BeepbarStyle.Tokens.badInk.color : BeepbarStyle.Tokens.label.color)
                .padding(.horizontal, ComponentMetrics.menuItemPadding.leading)
                .padding(.vertical, item.subtitle == nil ? ComponentMetrics.menuItemPadding.top : ComponentMetrics.menuSubtitlePadding).frame(minHeight: ComponentMetrics.menuItem.height)
                .background(active ? activeFill : .clear,
                            in: RoundedRectangle(cornerRadius: ComponentMetrics.menuItem.radius))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(item.disabled)
            .accessibilityIdentifier("component-menu-item-\(item.id)")
            .accessibilityAddTraits(item.checked == true ? .isSelected : [])
    }
}

/// .kbs: a reusable shortcuts dialog with caller-supplied groups; no shell file is changed.
struct ComponentKeySheet: View {
    struct Row: Identifiable { let id: String; let title: String; let keys: [String] }
    struct Group: Identifiable { let id: String; let title: String; let rows: [Row] }
    let groups: [Group]
    var close: () -> Void = {}
    var body: some View {
        VStack(spacing: ComponentMetrics.keySheet.gap) {
            HStack(spacing: 10) {
                Image(systemName: "keyboard").frame(width: 18, height: 18)
                Text(tr("Scorciatoie da tastiera", "Keyboard shortcuts")).font(.system(size: 17, weight: .bold))
                Spacer()
                IconButton(systemImage: "xmark", label: tr("Chiudi (esc)", "Close (esc)"), action: close).keyboardShortcut(.cancelAction)
            }
            HStack(alignment: .top, spacing: 20) {
                ForEach(Array(groups.enumerated()), id: \.element.id) { groupIndex, group in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(group.title).font(.system(size: 11, weight: .semibold)).foregroundStyle(BeepbarStyle.Tokens.secondary.color).padding(.bottom, 4)
                        ForEach(group.rows) { row in
                            HStack(spacing: ComponentMetrics.keyRow.gap) {
                                Text(row.title).frame(maxWidth: .infinity, alignment: .leading)
                                ComponentKeycaps(keys: row.keys)
                            }.font(.system(size: ComponentMetrics.keyRow.font)).frame(height: ComponentMetrics.keyRow.height)
                        }
                    }.frame(maxWidth: .infinity)
                        // `.kbs .kg`: fade-up .3 s, the second group 40 ms and the third 80 ms later.
                        .appearMotion(.fadeUp, delay: Double(groupIndex) * 0.04, duration: 0.3)
                }
            }
        }.foregroundStyle(BeepbarStyle.Tokens.label.color)
            .padding(ComponentMetrics.keySheetPadding).frame(width: ComponentMetrics.keySheet.width)
            .componentGlass(ComponentMetrics.keySheet.radius, menu: true)
    }
}

/// Component glass uses the CSS tint on system glass; it does not change the shell's recipe.
/// The 14–15 fallback keeps a material, rim and tint so text contrast survives busy backgrounds.
private struct ComponentGlass: ViewModifier {
    let radius: CGFloat
    let menu: Bool
    var tintOverride: ColorToken? = nil
    @ViewBuilder func body(content: Content) -> some View {
        let tint = tintOverride ?? (menu ? ComponentTokens.glassMenu : BeepbarStyle.Tokens.panel)
        if #available(macOS 26, *) {
            content.glassEffect(.regular.tint(tint.color), in: .rect(cornerRadius: radius))
        } else {
            content.background(tint.color, in: RoundedRectangle(cornerRadius: radius))
                .background(menu ? AnyShapeStyle(.thickMaterial) : AnyShapeStyle(.regularMaterial), in: RoundedRectangle(cornerRadius: radius))
                .overlay(RoundedRectangle(cornerRadius: radius).strokeBorder(BeepbarStyle.Tokens.rim.color, lineWidth: 0.5))
                .shadow(color: menu ? .black.opacity(0.36) : BeepbarStyle.Tokens.drop.color, radius: menu ? 22 : 14, y: menu ? 18 : 10)
        }
    }
}

/// `.vctl` / `.nxt` (7 Dec): a DARK glass bar that stays dark over light slides, which the system glass
/// (light over light content) cannot do: blurred backdrop, the CSS vertical gradient
/// rgba(60,60,72,.55) -> rgba(24,24,32,.5), a 1 pt top highlight (`inset 0 1px rgba(255,255,255,.22)`)
/// and a .5 pt black outline.
private struct VideoBarGlass: ViewModifier {
    let radius: CGFloat
    var highlight = 0.22
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            // CSS order: the backdrop is blurred first, then the gradient is painted OVER it (the gradient
            // must be the nearer background, or the material darkens it and the bar reads too dark).
            .background(shape.fill(LinearGradient(colors: [RGBA(60, 60, 72, 0.55).color, RGBA(24, 24, 32, 0.5).color], startPoint: .top, endPoint: .bottom)))
            // No system material under the gradient: a dark `.ultraThinMaterial` darkens whatever is behind it
            // (measured: over a white slide the bar came out ~115/255 against the prototype's ~153, which is
            // just rgba(60,60,72,.55) over the slide). The prototype's backdrop-filter only blurs, it adds no
            // tint, so the blur is a tint-free backdrop filter instead (owner's decision, 15 Dec).
            .background(BackdropBlur(radius: 20, saturation: 1.8).clipShape(shape))
            .overlay(shape.strokeBorder(.white.opacity(highlight), lineWidth: 1)
                .mask(LinearGradient(stops: [.init(color: .white, location: 0), .init(color: .clear, location: 0.35)], startPoint: .top, endPoint: .bottom)))
            .overlay(shape.strokeBorder(.black.opacity(0.4), lineWidth: 0.5))
            .clipShape(shape)
    }
}

/// `backdrop-filter: blur(r) saturate(s)` without any tint: Core Image filters applied to what lies
/// behind the layer. System materials (`NSVisualEffectView`, SwiftUI materials) always add their own
/// tint, which made the player bar darker than the mockup (see `VideoBarGlass`).
private struct BackdropBlur: NSViewRepresentable {
    let radius: CGFloat
    let saturation: CGFloat
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.wantsLayer = true
        view.layerUsesCoreImageFilters = true
        var filters: [CIFilter] = []
        if let blur = CIFilter(name: "CIGaussianBlur") {
            blur.setValue(radius, forKey: kCIInputRadiusKey) // CSS blur(r) is the standard deviation, as is inputRadius
            filters.append(blur)
        }
        if let colour = CIFilter(name: "CIColorControls") {
            colour.setValue(saturation, forKey: kCIInputSaturationKey)
            filters.append(colour)
        }
        view.layer?.backgroundFilters = filters
        view.layer?.masksToBounds = true
        return view
    }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

extension View {
    /// The player's dark glass (`.vctl`, `.nxt`).
    func videoBarGlass(_ radius: CGFloat, highlight: Double = 0.22) -> some View {
        modifier(VideoBarGlass(radius: radius, highlight: highlight))
    }

    func componentGlass(_ radius: CGFloat, menu: Bool = false, tint: ColorToken? = nil) -> some View {
        modifier(ComponentGlass(radius: radius, menu: menu, tintOverride: tint))
    }
}

/// A trigger that opens the mockup's `.dd` menu. It is the one menu mechanism of the app: the in-window
/// `ComponentDropdown` (drawn by `DropdownHost` above the window, with the mockup's `menu-in` entrance and
/// no popover arrow), here with the `.btn` / `.icb` look of the trigger. Items are built when the menu
/// opens, so a closed trigger costs nothing.
struct ComponentMenuButton<Label: View>: View {
    let accessibilityLabel: String
    let items: () -> [ComponentMenu.Item]
    @ViewBuilder let label: () -> Label
    var buttonStyle: BeepbarButtonStyle? = nil
    /// The menu's trailing edge lines up with the trigger's (`.cap .dd`); false opens it from the leading edge.
    var trailing = true
    var body: some View {
        ComponentDropdown(trailing: trailing, items: items, style: buttonStyle.map { AnyButtonStyle($0) } ?? AnyButtonStyle(ComponentPressStyle()),
                          focusRadius: buttonStyle == nil ? ComponentMetrics.icon.radius : nil, label: label)
            .accessibilityLabel(accessibilityLabel)
    }
}

extension ComponentMenuButton where Label == AnyView {
    /// A `.btn` trigger with an optional leading glyph.
    static func pill(title: String, systemImage: String? = nil, kind: BeepbarButtonStyle.Kind = .regular,
                     items: @escaping () -> [ComponentMenu.Item]) -> ComponentMenuButton<AnyView> {
        ComponentMenuButton<AnyView>(accessibilityLabel: title, items: items, label: {
            AnyView(HStack(spacing: ComponentMetrics.button.gap) {
                if let systemImage { Image(systemName: systemImage).frame(width: 14, height: 14) }
                Text(title)
            })
        }, buttonStyle: BeepbarButtonStyle(kind: kind))
    }

    /// A round `.icb` trigger (28 pt); `busy` swaps the glyph for the spinner.
    static func icon(systemImage: String, label: String, busy: Bool = false,
                     items: @escaping () -> [ComponentMenu.Item]) -> ComponentMenuButton<AnyView> {
        ComponentMenuButton<AnyView>(accessibilityLabel: label, items: items, label: {
            AnyView(ZStack {
                if busy { ComponentSpinner() }
                else if let layers = ProtoGlyph.layers(for: systemImage) { PanelSVGGlyph(layers, size: 16) }
                else { Image(systemName: systemImage).font(BeepbarStyle.font(BeepbarStyle.TypeSize.body)) }
            }.frame(width: ComponentMetrics.icon.width, height: ComponentMetrics.icon.height)
                .contentShape(Rectangle())
                .foregroundStyle(BeepbarStyle.Tokens.secondary.color))
        })
    }
}
