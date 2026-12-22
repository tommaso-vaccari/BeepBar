import BeepbarCore
import SwiftUI

/// .choice: a radio choice with optional supporting text, shared by onboarding and Organize.
struct ComponentChoice: View {
    let title: String
    let subtitle: String
    var selected = false
    /// `.pill.ex` tags after the title, 8 pt apart («Consigliato», «Adesso» in Organize).
    var badges: [String] = []
    var action: () -> Void = {}
    @Environment(\.isEnabled) private var enabled
    var body: some View {
        Button(action: action) {
            HStack(spacing: ComponentMetrics.choice.gap) {
                ComponentRadio(selected: selected)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(title).font(.system(size: 13, weight: .semibold)).cssLineHeight(size: 13)
                            .offset(y: OnboardingMetrics.choiceTitleNudge)
                        ForEach(badges, id: \.self) { Pill(text: $0) }
                    }
                    Text(subtitle).font(.system(size: 12)).foregroundStyle(BeepbarStyle.Tokens.secondary.color).cssLineHeight(size: 12)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.foregroundStyle(BeepbarStyle.Tokens.label.color)
                .padding(.horizontal, ComponentMetrics.choice.horizontal).padding(.vertical, ComponentMetrics.choice.vertical)
                .background(BeepbarStyle.Tokens.surface.color, in: RoundedRectangle(cornerRadius: ComponentMetrics.choice.radius))
                .overlay(ComponentChoiceRing(selected: selected))
        }.buttonStyle(ComponentPressStyle()).componentFocus(ComponentMetrics.choice.radius)
            .motionAnimation(BeepbarStyle.Motion.radio, value: selected)
            .opacity(enabled ? 1 : ComponentInteraction.choiceDisabledOpacity).accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// .opt: a resolution action. Recommended choices use graphite, never the course's hue.
struct ComponentOption: View {
    let title: String
    let subtitle: String
    var recommended = false
    var action: () -> Void = {}
    @State private var hovering = false
    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: ComponentMetrics.option.gap) {
                Text(title).font(.system(size: 12, weight: .semibold))
                Text(subtitle).font(.system(size: 11))
                    .foregroundStyle(recommended ? BeepbarStyle.Tokens.onAccent.color.opacity(0.75) : BeepbarStyle.Tokens.secondary.color)
            }.frame(maxWidth: .infinity, alignment: .leading)
                .foregroundStyle((recommended ? BeepbarStyle.Tokens.onAccent : BeepbarStyle.Tokens.label).color)
                .padding(.horizontal, ComponentMetrics.option.horizontal).padding(.vertical, ComponentMetrics.option.vertical)
                .background((recommended ? BeepbarStyle.Tokens.accent : hovering ? BeepbarStyle.Tokens.fill2 : BeepbarStyle.Tokens.fill).color,
                            in: RoundedRectangle(cornerRadius: ComponentMetrics.option.radius))
                .opacity(recommended && hovering ? 0.92 : 1)
        }.buttonStyle(ComponentPressStyle()).onHover { hovering = $0 }.motionAnimation(BeepbarStyle.Motion.hover(hovering), value: hovering).componentFocus(ComponentMetrics.option.radius)
    }
}

/// .rc: a file that needs a decision. Rendering it performs no file or sync operation.
struct ComponentResolutionCard<Actions: View>: View {
    let title: String
    let subtitle: String
    let message: String
    var fileExtension = "pdf"
    var subtitleDot: ColorToken? = nil
    var note: String? = nil
    @ViewBuilder var actions: Actions
    var body: some View {
        VStack(alignment: .leading, spacing: ComponentMetrics.resolve.gap) {
            HStack(spacing: 10) {
                ComponentFileIcon(fileExtension: fileExtension)
                VStack(alignment: .leading, spacing: 0) {
                    Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    HStack(spacing: ComponentMetrics.dot.width) {
                        if let subtitleDot { StatusDot(token: subtitleDot) }
                        Text(subtitle)
                    }.font(.system(size: 11)).foregroundStyle(BeepbarStyle.Tokens.secondary.color)
                }
            }
            Text(message).font(.system(size: 12)).foregroundStyle(BeepbarStyle.Tokens.secondary.color)
                .lineSpacing(2).frame(minHeight: 34, alignment: .topLeading)
            if let note {
                Text(note).font(.system(size: 11)).foregroundStyle(BeepbarStyle.Tokens.secondary.color)
            }
            VStack(spacing: 6) { actions }
        }.foregroundStyle(BeepbarStyle.Tokens.label.color).padding(ComponentMetrics.resolve.padding)
            .background(BeepbarStyle.Tokens.surface.color, in: RoundedRectangle(cornerRadius: ComponentMetrics.resolve.radius))
            .hairlineRing(cornerRadius: ComponentMetrics.resolve.radius)
    }
}

/// .fr: a settings row; only rows after the first have a top separator. `leading` is the optional
/// avatar or folder glyph that precedes `.fl` in the prototype, `dot` the status dot some detail
/// lines start with.
struct ComponentFormRow<Leading: View, Controls: View>: View {
    let title: String
    var subtitle: String? = nil
    var first = false
    var dot: ColorToken? = nil
    @ViewBuilder var leading: Leading
    @ViewBuilder var controls: Controls
    var body: some View {
        HStack(spacing: ComponentMetrics.formRow.gap) {
            leading
            VStack(alignment: .leading, spacing: 2) {
                // `.fr .fl`: the title inherits the body's line-height 1.35, `small` sets 1.4 (a row's
                // height, 51 pt with a subtitle, comes from these line boxes, not the natural ones).
                Text(title).font(.system(size: 13)).cssLineHeight(size: 13)
                if let subtitle {
                    ((dot.map { Text("\(Image(systemName: "circle.fill")) ").font(.system(size: 6)).foregroundColor($0.color).baselineOffset(2) } ?? Text(""))
                        .font(.system(size: 11)).foregroundColor(BeepbarStyle.Tokens.secondary.color)
                    + Text(subtitle).font(.system(size: 11)).foregroundColor(BeepbarStyle.Tokens.secondary.color))
                        .cssLineHeight(1.4, size: 11)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            controls
        }.foregroundStyle(BeepbarStyle.Tokens.label.color)
            .padding(.horizontal, ComponentMetrics.formRow.horizontal).padding(.vertical, ComponentMetrics.formRow.vertical)
            .frame(minHeight: ComponentMetrics.formRow.height)
            .overlay(alignment: .top) { if !first { Rectangle().fill(BeepbarStyle.Tokens.hair.color).frame(height: 0.5) } }
    }
}

extension ComponentFormRow where Leading == EmptyView {
    init(title: String, subtitle: String? = nil, first: Bool = false, dot: ColorToken? = nil,
         @ViewBuilder controls: () -> Controls) {
        self.init(title: title, subtitle: subtitle, first: first, dot: dot, leading: { EmptyView() }, controls: controls)
    }
}

/// .calm: the quiet attention row used on Home and in the panel.
struct ComponentCalmRow: View {
    let title: String
    let detail: String
    var actionTitle: String = ""
    /// `.dot` before the title (`<i class="dot w">` for «file da risolvere»): the state it asks about.
    var dot: Color? = nil
    var action: () -> Void = {}
    @State private var hovering = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: ComponentMetrics.calm.gap) {
                if let dot { Circle().fill(dot).frame(width: ComponentMetrics.statusDot, height: ComponentMetrics.statusDot) }
                Text(title).fontWeight(.semibold).foregroundStyle(BeepbarStyle.Tokens.label.color)
                Text(detail).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                Text(actionTitle).fontWeight(.semibold).foregroundStyle(BeepbarStyle.Tokens.label.color)
                PanelSVGGlyph.chevron(size: 12).foregroundStyle(BeepbarStyle.Tokens.tertiary.color)
            }.font(.system(size: ComponentMetrics.calm.font)).foregroundStyle(BeepbarStyle.Tokens.secondary.color)
                .padding(.leading, 12).padding(.trailing, 10).frame(minHeight: ComponentMetrics.calm.height)
                .background((hovering ? BeepbarStyle.Tokens.fill2 : BeepbarStyle.Tokens.fill).color,
                            in: RoundedRectangle(cornerRadius: ComponentMetrics.calm.radius))
        }.buttonStyle(ComponentPressStyle(scale: 0.985)).onHover { hovering = $0 }.motionAnimation(BeepbarStyle.Motion.hover(hovering), value: hovering).componentFocus(ComponentMetrics.calm.radius)
    }
}

/// .selbar: a floating selection bar, with selection and actions entirely owned by the caller.
struct ComponentSelectionBar<Actions: View>: View {
    let title: String
    @ViewBuilder var actions: Actions
    var body: some View {
        HStack(spacing: ComponentMetrics.selection.gap) {
            Text(title).font(.system(size: 13, weight: .semibold))
            Spacer(minLength: 0)
            actions
        }.foregroundStyle(BeepbarStyle.Tokens.label.color).padding(.leading, 16).padding(.trailing, 6)
            .frame(height: ComponentMetrics.selection.height).componentGlass(ComponentMetrics.selection.radius)
    }
}

/// .hi: a status icon always paired with caller-supplied words by its containing component.
struct ComponentStatusIcon: View {
    enum Kind { case ok, warning, offline, progress(Double) }
    let kind: Kind
    var body: some View {
        Group {
            switch kind {
            // `.hi.ok`: the disc pops in (`ok-pop` .45 s spring) and its heavy check is drawn (`chk-draw`/`draw` .3 s after .12 s).
            case .ok: Circle().fill(BeepbarStyle.Tokens.ok.color).overlay(DrawnCheck(size: 10, color: .white, draws: true))
                .popInMotion(duration: 0.45)
            // `.hi.warn` / `.hi.off`: the prototype's own strokes (an exclamation mark, two pause bars), 10 pt in the 16 pt disc.
            case .warning: Circle().fill(BeepbarStyle.Tokens.warn.color).overlay(PanelSVGGlyph(["M12 7v6", "M12 16.8v.2"].map { PanelSVGGlyph.Layer(d: $0, width: 3) }, size: 10).foregroundStyle(ShellMetrics.badgeWarningInk.color))
            case .offline: Circle().fill(BeepbarStyle.Tokens.tertiary.color).overlay(PanelSVGGlyph(["M9.5 7v10", "M14.5 7v10"].map { PanelSVGGlyph.Layer(d: $0, width: 3) }, size: 10).foregroundStyle(.white))
            case .progress(let value): Circle().stroke(BeepbarStyle.Tokens.fill2.color, lineWidth: 1.6)
                .overlay(Circle().trim(from: 0, to: min(1, max(0, value))).stroke(BeepbarStyle.Tokens.new.color, lineWidth: 1.6).rotationEffect(.degrees(-90)))
            }
        }.frame(width: ComponentMetrics.statusIcon.width, height: ComponentMetrics.statusIcon.height).accessibilityHidden(true)
    }
}

/// .bn: the panel's warning banner, also useful above page content.
struct ComponentWarningBanner<Actions: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder var actions: Actions
    var body: some View {
        HStack(spacing: ComponentMetrics.banner.gap) {
            Image(systemName: "exclamationmark.triangle").font(.system(size: 17)).foregroundStyle(BeepbarStyle.Tokens.warnInk.color)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 12, weight: .semibold))
                Text(subtitle).font(.system(size: 11)).foregroundStyle(BeepbarStyle.Tokens.secondary.color).lineLimit(1)
            }.frame(maxWidth: .infinity, alignment: .leading)
            actions
        }.foregroundStyle(BeepbarStyle.Tokens.label.color).padding(.leading, 12).padding([.vertical, .trailing], 6)
            .frame(minHeight: ComponentMetrics.banner.height)
            .background(BeepbarStyle.Tokens.warnBackground.color, in: RoundedRectangle(cornerRadius: ComponentMetrics.banner.radius))
    }
}

/// .osteps: the Organize wizard's progress. A completed step keeps its number on the green
/// `.ok i` disc, as the boards draw it (AppOrganize2–4), not a check mark.
struct ComponentSteps: View {
    let titles: [String]
    let current: Int
    var body: some View {
        HStack(spacing: ComponentMetrics.steps.gap) {
            ForEach(Array(titles.enumerated()), id: \.offset) { index, title in
                HStack(spacing: 6) {
                    ComponentStepDisc(number: index + 1, state: index < current ? .done : index == current ? .current : .todo)
                    Text(title).fontWeight(index == current ? .semibold : .regular)
                }.foregroundStyle((index == current ? BeepbarStyle.Tokens.label : BeepbarStyle.Tokens.secondary).color)
            }
        }.font(.system(size: ComponentMetrics.steps.font)).padding(.bottom, 2)
            // `.osteps span, .osteps i { transition: color .25s, background-color .25s }`
            .motionAnimation(BeepbarStyle.Motion.ease, value: current)
    }
}

/// One `.osteps i`: colours cross-fade over .25 s, and a step that becomes done pops from scale .6
/// (`step-ok`, .36 s spring). Plays only when the state changes, never on first appearance.
private struct ComponentStepDisc: View {
    enum State { case todo, current, done }
    let number: Int
    let state: State
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @SwiftUI.State private var pop: CGFloat = 1
    var body: some View {
        Text("\(number)")
            .font(.system(size: ComponentMetrics.step.font, weight: .bold))
            .frame(width: ComponentMetrics.step.width, height: ComponentMetrics.step.height)
            .foregroundStyle((state == .done ? BeepbarStyle.Tokens.okInk : state == .current ? BeepbarStyle.Tokens.onAccent : BeepbarStyle.Tokens.secondary).color)
            .background((state == .done ? BeepbarStyle.Tokens.okBackground : state == .current ? BeepbarStyle.Tokens.accent : BeepbarStyle.Tokens.fill2).color, in: Circle())
            .scaleEffect(pop)
            .onChange(of: state) { _, new in
                guard new == .done, !reduceMotion else { return }
                pop = 0.6
                withAnimation(BeepbarStyle.Motion.spring(0.36)) { pop = 1 }
            }
    }
}

/// .tree/.otree and .tr/.ofl: a presentation-only folder preview, never a filesystem traversal.
struct ComponentTree: View {
    struct Entry: Identifiable { let id: String; let title: String; var folder = false; var moved = false; var count: String = "" }
    var heading: String? = nil
    let entries: [Entry]
    var organize = false
    var body: some View {
        VStack(alignment: .leading, spacing: ComponentMetrics.tree.gap) {
            if let heading { Text(heading).font(.system(size: 11, weight: .semibold)).foregroundStyle(BeepbarStyle.Tokens.secondary.color).padding(.bottom, 4) }
            ForEach(entries) { entry in
                HStack(spacing: 6) {
                    if entry.folder { Image(systemName: "folder").foregroundStyle(BeepbarStyle.Tokens.secondary.color) }
                    Text(entry.title).fontWeight(entry.folder ? .semibold : .regular).lineLimit(1)
                    Spacer(minLength: 0)
                    Text(entry.count).font(.system(size: 11)).foregroundStyle(BeepbarStyle.Tokens.secondary.color)
                }.font(.system(size: organize && !entry.folder ? 11 : ComponentMetrics.tree.font))
                    .foregroundStyle((entry.moved ? BeepbarStyle.Tokens.newInk : entry.folder ? BeepbarStyle.Tokens.label : BeepbarStyle.Tokens.secondary).color)
                    .padding(.leading, entry.folder ? 0 : 18)
            }
        }.padding(.horizontal, organize ? 12 : ComponentMetrics.tree.horizontal)
            .padding(.vertical, organize ? 10 : ComponentMetrics.tree.vertical)
            .background(BeepbarStyle.Tokens.fill.color, in: RoundedRectangle(cornerRadius: ComponentMetrics.tree.radius))
    }
}

/// .row/.ttl2/.m: a neutral row for News and excluded files, sharing the lesson row's dimensions.
struct ComponentRow<Leading: View, Trailing: View>: View {
    let title: String
    let subtitle: String
    var subtitleLineLimit: Int? = 1
    var problem: String? = nil
    /// An opening problem stays separate from the explanatory subtitle and keeps its warning paint.
    var problemToken: ColorToken { BeepbarStyle.Tokens.warn }
    var selected = false
    var fresh = false
    @ViewBuilder var leading: Leading
    @ViewBuilder var trailing: Trailing
    @State private var hovering = false
    var body: some View {
        HStack(spacing: ComponentMetrics.row.gap) {
            leading
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(.system(size: 13, weight: fresh ? .bold : .medium)).lineLimit(1)
                Text(subtitle).font(.system(size: 11)).foregroundStyle(BeepbarStyle.Tokens.secondary.color).lineLimit(subtitleLineLimit)
                if let problem {
                    Text(problem).font(.system(size: 11)).foregroundStyle(problemToken.color)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            trailing
        }.foregroundStyle(BeepbarStyle.Tokens.label.color)
            .padding(.horizontal, ComponentMetrics.row.horizontal).frame(minHeight: ComponentMetrics.row.height)
            .background((selected ? BeepbarStyle.Tokens.rowSelected : hovering ? BeepbarStyle.Tokens.rowHover : ComponentTokens.clear).color,
                        in: RoundedRectangle(cornerRadius: ComponentMetrics.row.radius))
            .onHover { hovering = $0 }.motionAnimation(BeepbarStyle.Motion.hover(hovering), value: hovering)
    }
}

/// .swr: the ten palette choices, without persistence or account access.
struct ComponentSwatches: View {
    let selected: Int
    var choose: (Int) -> Void = { _ in }
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        HStack(spacing: ComponentMetrics.swatches.gap) {
            ForEach(Array(CoursePalette.hues.enumerated()), id: \.offset) { index, hue in
                Button { choose(index) } label: {
                    Circle().fill(hue.solid(for: scheme).color).frame(width: ComponentMetrics.swatch.width, height: ComponentMetrics.swatch.height)
                        .overlay(Circle().strokeBorder(.black.opacity(0.2), lineWidth: 0.5))
                        .overlay { if selected == index {
                            Circle().stroke(BeepbarStyle.Tokens.surface2.color, lineWidth: 2).padding(-1)
                            Circle().stroke(BeepbarStyle.Tokens.label.color, lineWidth: 1.5).padding(-2.75)
                        } }
                }.buttonStyle(ComponentPressStyle()).componentFocus(8).accessibilityLabel(hue.name)
                    .accessibilityAddTraits(selected == index ? .isSelected : [])
            }
        }.padding(.horizontal, 9).padding(.top, 4).padding(.bottom, 6)
    }
}

/// .vtg: the compact icon switch used by course cards in the panel and in Home.
///
/// The selected pill slides between the buttons (`.vtg::before`); the glyphs only recolour.
/// Reduce Motion moves the pill immediately.
struct ComponentViewToggle<Value: Hashable>: View {
    struct Item: Identifiable {
        let id: Value
        let title: String
        let glyph: PanelSVGGlyph
    }

    let items: [Item]
    @Binding var selection: Value
    var dimensions = ComponentMetrics.viewToggle
    var showsHelp = false
    /// Shows only the chosen item until the pointer (or keyboard focus) reaches the control, then
    /// opens to every choice. Home uses it so the switch reads as one setting, not four buttons.
    var collapsesUntilHover = false

    @State private var hovering = false
    @FocusState private var focused: Value?

    /// The other choices keep their place in the row and their accessibility element while
    /// collapsed: they only lose their width, so VoiceOver still lists and presses every choice.
    private var expanded: Bool { !collapsesUntilHover || hovering || focused != nil }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                let shown = expanded || item.id == selection
                button(item)
                    .padding(.leading, index == 0 || !expanded ? 0 : 2)
                    .frame(width: shown ? nil : 0, alignment: .center)
                    .opacity(shown ? 1 : 0)
                    .clipped()
            }
        }
        .background(alignment: .leading) {
            if let index = items.firstIndex(where: { $0.id == selection }) {
                RoundedRectangle(cornerRadius: dimensions.radius)
                    .fill(ComponentTokens.viewSelected.color)
                    .frame(width: dimensions.width, height: dimensions.height)
                    .shadow(color: .black.opacity(0.15), radius: 0.75, y: 0.5)
                    .offset(x: expanded ? CGFloat(index) * (dimensions.width + 2) : 0)
                    .motionAnimation(BeepbarStyle.Motion.selection, value: selection)
            }
        }
        .padding(2).background(BeepbarStyle.Tokens.fill2.color, in: RoundedRectangle(cornerRadius: 9))
        .contentShape(RoundedRectangle(cornerRadius: 9))
        .onHover { inside in if collapsesUntilHover { hovering = inside } }
        .motionAnimation(BeepbarStyle.Motion.selection, value: expanded)
    }

    @ViewBuilder private func button(_ item: Item) -> some View {
        let selected = item.id == selection
        let button = Button { selection = item.id } label: {
            item.glyph
                .frame(width: dimensions.width, height: dimensions.height)
                .foregroundStyle((selected ? BeepbarStyle.Tokens.label : BeepbarStyle.Tokens.secondary).color)
                .motionAnimation(BeepbarStyle.Motion.selection, value: selected)
                .contentShape(RoundedRectangle(cornerRadius: dimensions.radius))
        }.buttonStyle(ComponentPressStyle(scale: ComponentInteraction.tileScale))
            .componentFocus(dimensions.radius).accessibilityLabel(item.title).accessibilityAddTraits(selected ? .isSelected : [])
            .focused($focused, equals: item.id)
        if showsHelp { button.help(item.title) } else { button }
    }
}

extension ComponentViewToggle where Value == Bool {
    init(grid: Binding<Bool>) {
        self.init(items: [
            .init(id: false, title: tr("Elenco", "List"), glyph: PanelSVGGlyph.list(size: 12)),
            .init(id: true, title: tr("Griglia", "Grid"), glyph: PanelSVGGlyph.grid(size: 12))
        ], selection: grid)
    }
}

/// .ppl: new-lesson and file chips, with the file action supplied by the caller.
struct ComponentMaterialChips: View {
    /// The new-lesson chip's words: «1 nuova» but «2 nuove» (the board's `recText`). A plain
    /// «N nuove» once read «1 nuove» on the menu bar panel (#347).
    nonisolated static func newLessonsText(_ count: Int) -> String {
        tr(italianCount(count, "nuova", "nuove"), englishCount(count, "new", "new"))
    }

    let newLessons: Int
    let files: Int
    var openFiles: () -> Void = {}
    @State private var hovering = false
    var body: some View {
        HStack(spacing: ComponentMetrics.materialChip.gap) {
            if newLessons > 0 {
                HStack(spacing: 4) {
                    PingDot(color: BeepbarStyle.Tokens.new.color)
                    Text(Self.newLessonsText(newLessons))
                }.padding(.horizontal, ComponentMetrics.materialChip.horizontal).frame(height: ComponentMetrics.materialChip.height).background(BeepbarStyle.Tokens.newBackground.color, in: RoundedRectangle(cornerRadius: ComponentMetrics.materialChip.radius))
                    .foregroundStyle(BeepbarStyle.Tokens.newInk.color)
            }
            if files > 0 {
                Button(action: openFiles) {
                    // `.ppl .fl` draws a page glyph (the boards' «3 file»), not a folder.
                    HStack(spacing: 4) { PanelSVGGlyph.document(size: 11); Text(tr("\(files) file", englishCount(files, "file", "files"))) }
                        .padding(.horizontal, ComponentMetrics.materialChip.horizontal).frame(height: ComponentMetrics.materialChip.height)
                        .foregroundStyle(hovering ? .white : BeepbarStyle.Tokens.label.color)
                        .background((hovering ? BeepbarStyle.Tokens.new : BeepbarStyle.Tokens.surface2).color, in: Capsule())
                        .overlay(Capsule().strokeBorder(BeepbarStyle.Tokens.hair.color, lineWidth: 0.5))
                }.buttonStyle(ComponentPressStyle(scale: 0.95)).onHover { hovering = $0 }.motionAnimation(BeepbarStyle.Motion.hover(hovering), value: hovering).componentFocus(10)
            }
        }.font(.system(size: ComponentMetrics.materialChip.font, weight: .semibold))
            .fixedSize()  // `.ppl { flex: none }`: the chips keep their width, the histogram gives way
    }
}

/// The mockup's page glyph (`M7 3.5h6.5L18 8v12.5H7z` and the folded corner, stroke 1.8 of 24) at `size`
/// points: the `.fl` chip's «3 file» icon, drawn like the SVG rather than the SF Symbol «doc».
struct PageGlyph: View {
    var size: CGFloat = 11
    private struct Outline: Shape {
        func path(in rect: CGRect) -> Path {
            let s = min(rect.width, rect.height) / 24
            let ox = rect.midX - 12 * s, oy = rect.midY - 12 * s
            func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: ox + x * s, y: oy + y * s) }
            var path = Path()
            path.move(to: pt(7, 3.5)); path.addLine(to: pt(13.5, 3.5)); path.addLine(to: pt(18, 8))
            path.addLine(to: pt(18, 20.5)); path.addLine(to: pt(7, 20.5)); path.closeSubpath()
            path.move(to: pt(13, 3.5)); path.addLine(to: pt(13, 8)); path.addLine(to: pt(18, 8))
            return path
        }
    }
    var body: some View {
        Outline().stroke(style: StrokeStyle(lineWidth: 1.8 / 24 * size, lineCap: .round, lineJoin: .round))
            .frame(width: size, height: size)
    }
}

/// .pdone: a completed or muted course summary in place of its play action.
struct ComponentDoneSummary: View {
    let title: String
    var muted = false
    var body: some View {
        // `.pdone.muted` («Niente di nuovo») is the words alone; only the done summary has a tick.
        HStack(spacing: ComponentMetrics.doneSummary.gap) { if !muted { PanelSVGGlyph.check(size: 14) }; Text(title) }
            .font(.system(size: ComponentMetrics.doneSummary.font, weight: muted ? .medium : .semibold))
            .foregroundStyle((muted ? BeepbarStyle.Tokens.secondary : BeepbarStyle.Tokens.okInk).color)
            .padding(.horizontal, ComponentMetrics.doneSummary.horizontal).frame(height: ComponentMetrics.doneSummary.height)
    }
}
