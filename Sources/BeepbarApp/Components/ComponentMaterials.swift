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
    var preview: (() -> Void)? = nil
    var menuItems: [ComponentMenu.Item] = []
    var mutationHelp = ""
    @ViewBuilder var name: Name
    @State private var hovering = false
    @State private var menuOpen = false

    var body: some View {
        HStack(spacing: ComponentMetrics.row.gap) {
            if folder {
                ComponentDisclosure(label: title, expanded: expanded, action: toggle)
            }
            ComponentFileIcon(fileExtension: fileExtension, folder: folder, hueIndex: hueIndex)
            name.font(BeepbarStyle.font(BeepbarStyle.TypeSize.body, fresh ? .bold : .medium))
                .foregroundStyle(BeepbarStyle.Tokens.label.color)
                .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            if let badge { Pill(text: badge, style: fresh ? .new : .neutral) }
            Text(modified).frame(width: ComponentMaterialsMetrics.dateWidth, alignment: .trailing)
            Text(size).frame(width: ComponentMaterialsMetrics.sizeWidth, alignment: .trailing)
        }
        .font(BeepbarStyle.font(BeepbarStyle.TypeSize.small)).monospacedDigit()
        .foregroundStyle(BeepbarStyle.Tokens.secondary.color)
        .padding(.leading, leading).padding(.trailing, ComponentMetrics.row.horizontal)
        .frame(height: ComponentMetrics.row.height)
        .background((selected ? BeepbarStyle.Tokens.rowSelected : hovering ? BeepbarStyle.Tokens.rowHover : ComponentTokens.clear).color,
                    in: RoundedRectangle(cornerRadius: ComponentMetrics.row.radius))
        .onHover { hovering = $0 }
        .overlay(alignment: .trailing) {
            if !folder, let preview, hovering || selected || menuOpen {
                HStack(spacing: ComponentMaterialsMetrics.actionGap) {
                    IconButton(systemImage: "eye", label: tr("Anteprima (Spazio)", "Preview (Space)"), action: preview)
                    IconButton(systemImage: "pencil", label: tr("Rinomina", "Rename"), action: {})
                        .disabled(true).help(mutationHelp)
                    IconButton(systemImage: "trash", label: tr("Sposta nel Cestino", "Move to Trash"), action: {})
                        .disabled(true).help(mutationHelp)
                    IconButton(systemImage: "ellipsis", label: tr("Altre azioni", "More actions"), action: { menuOpen.toggle() })
                        .popover(isPresented: $menuOpen) { ComponentMenu(items: menuItems) }
                }
                .padding(.leading, ComponentMaterialsMetrics.actionLeading)
                .background(LinearGradient(colors: [ComponentTokens.clear.color, (selected ? BeepbarStyle.Tokens.rowSelected : BeepbarStyle.Tokens.rowHover).color], startPoint: .leading, endPoint: .trailing))
                .padding(.trailing, ComponentMaterialsMetrics.actionRight)
            }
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
