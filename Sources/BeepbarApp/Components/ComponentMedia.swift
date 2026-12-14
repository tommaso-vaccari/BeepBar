import BeepbarCore
import SwiftUI

/// .cta/.cbtn: course play actions use the light course hue on the play disc in both appearances.
struct ComponentPlayButton: View {
    enum Variant { case card, cover, coverGlass }
    let title: String
    var detail = ""
    var hueIndex = 1
    var variant: Variant = .card
    var loginRequired = false
    var confirmation = 0
    var action: () -> Void = {}
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let cover = variant != .card
        let ghost = variant == .coverGlass
        let calm = reduceMotion
        Button(action: action) {
            HStack(spacing: cover ? ComponentMetrics.coverButton.gap : ComponentMetrics.cta.gap) {
                if !ghost {
                    // `.cta.alt .pl`: a person outline (`ic xs`) for the sign-in, not a key.
                    Group {
                        if loginRequired { PanelSVGGlyph.person(size: 10) }
                        else { PlayGlyph(size: 10) }   // the mockup's own 10 pt glyph, not the larger SF Symbol
                    }
                        .frame(width: ComponentMetrics.playDisc.width, height: ComponentMetrics.playDisc.height)
                        .foregroundStyle(loginRequired ? ShellMetrics.badgeWarningInk.color : .white)
                        .background(loginRequired ? BeepbarStyle.Tokens.warn.color : CoursePalette.hues[hueIndex].light.color, in: Circle())
                        .scaleEffect(hovering ? (cover ? 1.12 : 1.1) : 1)
                }
                if ghost {
                    DrawnCheck(size: 14, color: .white, draws: confirmation > 0, delay: 0.08, duration: 0.26)
                        .id(confirmation)
                }
                // The grid card hides the title (`.grid .cta .ct{display:none}`) and lets the
                // detail take its place beside the disc (`.grid .cta .cp{flex:1}`).
                if !title.isEmpty || cover { Text(title).font(.system(size: cover ? 13 : 12, weight: cover ? .semibold : .regular))
                    // `.cta .ct{flex:1}`: the title takes the room itself. A trailing Spacer added a second 8 pt
                    // gap before the detail and cut «L17 · MPI collective operations» beside «38%».
                    .lineLimit(1).frame(maxWidth: cover ? nil : .infinity, alignment: .leading) }
                if !detail.isEmpty { Text(detail).font(.system(size: 11)).monospacedDigit().foregroundStyle(BeepbarStyle.Tokens.secondary.color).lineLimit(1).fixedSize() }
                if !cover, title.isEmpty { Spacer(minLength: 0) }
            }.foregroundStyle(ghost ? .white : cover ? ComponentTokens.coverInk.color : BeepbarStyle.Tokens.label.color)
                .padding(ghost ? ComponentMetrics.coverGhostPadding : cover ? ComponentMetrics.coverButtonPadding : ComponentMetrics.ctaPadding)
                .frame(height: cover ? ComponentMetrics.coverButton.height : ComponentMetrics.cta.height)
                .background {
                    if ghost {
                        Capsule().fill(BeepbarStyle.Tokens.ok.color)
                            .overlay(Capsule().strokeBorder(.white.opacity(0.45), lineWidth: 0.5))
                            // `@keyframes aula-ok`: the green flash exists only while the animation runs. The
                            // rest value is 1 (flash finished, opacity 0): starting at 0 left the pill solid
                            // green at rest, while `.cbtn.gl` is translucent white (fidelity AppCourse).
                            .keyframeAnimator(initialValue: 1.0, trigger: confirmation) { view, progress in
                                view.opacity(calm ? 0 : 1 - BeepbarStyle.Motion.Curve.easeOut.value(progress))
                            } keyframes: { _ in
                                LinearKeyframe(0, duration: 0)
                                LinearKeyframe(1, duration: 0.45)
                            }
                            .allowsHitTesting(false)
                    }
                }
                .background((ghost ? ComponentTokens.coverGhost : cover ? ComponentTokens.coverButton : hovering ? ComponentTokens.ctaHover : ComponentTokens.cta).color, in: RoundedRectangle(cornerRadius: cover ? ComponentMetrics.coverButton.radius : ComponentMetrics.cta.radius))
                .overlay(Capsule().strokeBorder(ghost ? .white.opacity(0.3) : cover ? .clear : BeepbarStyle.Tokens.hair.color, lineWidth: 0.5))
        }
        .buttonStyle(ComponentPressStyle(scale: cover ? 0.96 : 0.97)).onHover { hovering = $0 }.motionAnimation(BeepbarStyle.Motion.hover(hovering), value: hovering).componentFocus(cover ? ComponentMetrics.coverButton.radius : ComponentMetrics.cta.radius)
    }
}

/// .vchip/.donechip: video controls stay white over the dark player regardless of app appearance.
struct ComponentVideoChip: View {
    let title: String
    var symbol: String? = nil
    var done = false
    /// Video chrome is dark, but `.donechip` retains the app appearance’s semantic green.
    var doneTint: Color? = nil
    /// A changed title ticks in (`.vlab`: .26 s ease, 6 pt up and a 2 pt blur): speed and audio.
    var ticks = false
    /// Names what the chip controls when its title is only the value ("1,25×"): VoiceOver then
    /// reads «Speed, 1.25×» instead of the bare value.
    var accessibilityName: String? = nil
    var action: () -> Void = {}
    @State private var hovering = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: ComponentMetrics.videoChip.gap) {
                if let symbol {
                    if symbol == "checkmark" { DrawnCheck(size: 14, color: .white) }
                    else if let layers = ProtoGlyph.layers(for: symbol) { PanelSVGGlyph(layers, size: 14).bookmarkDrop(symbol == "bookmark.fill") }
                    else { Image(systemName: symbol).frame(width: 14, height: 14).bookmarkDrop(symbol == "bookmark.fill") }
                }
                Text(title)
                    .id(ticks ? title : "")
                    .transition(ticks ? .asymmetric(insertion: .modifier(active: TickPose(active: true), identity: TickPose(active: false)), removal: .identity) : .identity)
                    .motionAnimation(ticks ? BeepbarStyle.Motion.ease(0.26) : nil, value: title)
            }.font(.system(size: ComponentMetrics.videoChip.font, weight: .semibold)).foregroundStyle(.white)
                .padding(.horizontal, ComponentMetrics.videoChip.horizontal).frame(height: ComponentMetrics.videoChip.height)
                .background(done ? (doneTint ?? ComponentTokens.videoDone.color) : (hovering ? ComponentTokens.videoChipHover : ComponentTokens.videoChip).color, in: Capsule())
        }.buttonStyle(ComponentPressStyle(scale: 0.9)).onHover { hovering = $0 }.componentFocus(ComponentMetrics.videoChip.radius)
            // `.vchip.donechip.just`: `donepulse` (.42 s spring, 6 % at 40 %) when the lesson becomes done.
            .confirmationPulse(done, amount: 1.06, peak: 0.4)
            .motionAnimation(BeepbarStyle.Motion.control, value: done)
            .motionAnimation(BeepbarStyle.Motion.hover(hovering), value: hovering)
            .accessibilityAddTraits(done ? .isSelected : [])
            .accessibilityLabel(accessibilityName ?? title)
            .accessibilityValue(accessibilityName == nil ? "" : title)
    }
}

/// `tick0..2`: opacity 0, 6 pt down and a 2 pt blur at the start.
private struct TickPose: ViewModifier {
    let active: Bool
    func body(content: Content) -> some View {
        content.opacity(active ? 0 : 1).offset(y: active ? 6 : 0).blur(radius: active ? 2 : 0)
    }
}

/// .mk: In class and its Undo state are actions supplied by the containing page.
struct ComponentMarkButton: View {
    var undo = false
    /// `bb-tick` on the «In aula» glyph while another card offers «Annulla» (`.rcw:has(.mk.undo) .mk:not(.undo) .ic`).
    var ticks = false
    /// Names the lesson «In aula» marks («L24») when it is not the one shown next to the button, so
    /// the button never reads as acting on another lesson (the Home card shows the lesson to play).
    var lesson: String? = nil
    /// `.pn-foot .mk`: the hero's 28 pt «Fatta» (padding 0 11 0 8) instead of the 32 pt «In aula».
    var compact = false
    var action: () -> Void = {}
    @State private var hovering = false
    /// `.mk.undo { animation: bb-grow .34s var(--ease) }`: from no width and no opacity to its own width.
    @State private var naturalWidth: CGFloat?
    @State private var grown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        if undo { button.fixedSize().onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width in
                if naturalWidth == nil {
                    naturalWidth = width
                    withAnimation(reduceMotion ? nil : BeepbarStyle.Motion.ease(0.34)) { grown = true }
                }
            }
            .frame(width: grown || naturalWidth == nil ? naturalWidth : 0, alignment: .leading).clipped()
            .opacity(grown ? 1 : 0)
        } else { button }
    }
    private var button: some View {
        Button(action: action) {
            HStack(spacing: ComponentMetrics.mark.gap) {
                // `.mk .ic.s`: the mockup's 14 pt heavy check (stroke 2.6 of 24), drawn in; undo is the mockup's SVG.
                Group {
                    if undo { PanelSVGGlyph.undo(size: 12) }
                    else { DrawnCheck(size: 14, color: BeepbarStyle.Tokens.okInk.color) }
                }.confirmationPulse(ticks && !undo, amount: 1.35)
                Text(undo ? tr("Annulla", "Undo") : lesson.map { tr("In aula · \($0)", "In class · \($0)") } ?? (compact ? tr("Fatta", "Done") : tr("In aula", "In class")))
            }.font(.system(size: ComponentMetrics.mark.font, weight: .semibold))
                .foregroundStyle((undo ? BeepbarStyle.Tokens.label : BeepbarStyle.Tokens.okInk).color)
                .padding(undo ? ComponentMetrics.undoPadding : compact ? EdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 11) : ComponentMetrics.markPadding).frame(height: compact ? 28 : ComponentMetrics.mark.height)
                .background((undo ? BeepbarStyle.Tokens.fill2 : hovering ? ComponentTokens.markHover : BeepbarStyle.Tokens.okBackground).color, in: Capsule())
        }.buttonStyle(ComponentPressStyle(scale: 0.95)).onHover { hovering = $0 }.motionAnimation(BeepbarStyle.Motion.hover(hovering), value: hovering).componentFocus(ComponentMetrics.mark.radius)
    }
}

/// .tile: the panel footer's circular icon, distinct from the 28 pt row icon (.icb).
struct ComponentTileButton: View {
    let symbol: String
    let label: String
    var action: () -> Void = {}
    @State private var hovering = false
    var body: some View {
        Button(action: action) {
            Group {
                // `.tile .ic`: the prototype's own 16 pt glyphs for the footer's three tiles.
                switch symbol {
                case "folder": PanelSVGGlyph.folder(size: 16)
                case "gearshape": PanelSVGGlyph.gear(size: 16)
                case "power": PanelSVGGlyph.power(size: 16)
                default: Image(systemName: symbol).font(.system(size: 16))
                }
            }
                .frame(width: ComponentMetrics.footerIcon.width, height: ComponentMetrics.footerIcon.height)
                .foregroundStyle((hovering ? BeepbarStyle.Tokens.label : BeepbarStyle.Tokens.secondary).color)
                .background(hovering ? BeepbarStyle.Tokens.fill2.color : .clear, in: Circle())
        }.buttonStyle(ComponentPressStyle(scale: ComponentInteraction.tileScale)).onHover { hovering = $0 }.motionAnimation(BeepbarStyle.Motion.hover(hovering), value: hovering).componentFocus(16).help(label).accessibilityLabel(label)
    }
}

/// .pbar: flexible progress; .prog is the fixed 44 pt lesson bar.
struct ComponentProgressTrack: View {
    let fraction: Double
    var hueIndex = 1
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        GeometryReader { proxy in
            Capsule().fill(BeepbarStyle.Tokens.fill2.color)
                .overlay(alignment: .leading) {
                    Capsule().fill(CoursePalette.hues[hueIndex].solid(for: scheme).color)
                        .frame(width: proxy.size.width * min(1, max(0, fraction)))
                }
        }.frame(height: 4).accessibilityHidden(true)
    }
}

/// .scrub: a bounded slider with keyboard and assistive adjustable actions. Position is a value; it never seeks a player itself.
struct ComponentScrubber: View {
    @Binding var fraction: Double
    var hueIndex = 1
    var showsThumb = true
    /// What VoiceOver reads as the value ("12 min of 90 min"); the percentage when nil.
    var valueText: String? = nil
    @State private var hovering = false
    @State private var dragging = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        GeometryReader { proxy in
            let x = proxy.size.width * min(1, max(0, fraction))
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.25)).frame(height: hovering ? 6 : 4)
                Capsule().fill(CoursePalette.hues[hueIndex].dark.color).frame(width: x, height: hovering ? 6 : 4)
                if showsThumb {
                    Circle().fill(.white).frame(width: 14, height: 14).shadow(color: .black.opacity(0.4), radius: 4, y: 1)
                        .scaleEffect(hovering ? 1.15 : 1)
                        .motionAnimation(BeepbarStyle.Motion.spring(0.2), value: hovering)
                        .offset(x: x - 7)
                }
            }.frame(height: ComponentMetrics.scrubber.height).contentShape(Rectangle())
                // `.scrub i/b` grow .18 s ease; `.scrub b` and the thumb follow the position in .5 s ease
                // (not while it is dragged, which must stay under the pointer); the thumb scales on a spring.
                .motionAnimation(reduceMotion || dragging ? nil : BeepbarStyle.Motion.ease(0.5), value: fraction)
                .motionAnimation(reduceMotion ? nil : BeepbarStyle.Motion.ease(0.18), value: hovering)
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { dragging = true; fraction = min(1, max(0, $0.location.x / max(1, proxy.size.width))) }
                    .onEnded { _ in dragging = false })
        }.frame(height: ComponentMetrics.scrubber.height).onHover { hovering = $0 }
            .accessibilityElement(children: .ignore).accessibilityLabel(tr("Posizione", "Position"))
            .accessibilityValue(valueText ?? "\(Int(min(1, max(0, fraction)) * 100))%")
            .focusable().componentFocus(2)
            .onKeyPress(.leftArrow) { fraction = max(0, fraction - 0.05); return .handled }
            .onKeyPress(.rightArrow) { fraction = min(1, fraction + 0.05); return .handled }
            .accessibilityAdjustableAction { direction in fraction = min(1, max(0, fraction + (direction == .increment ? 0.05 : -0.05))) }
    }
}

/// .vctl: the player glass bar. Contents are supplied by the player slice, not this library.
struct ComponentPlayerBar<Content: View>: View {
    var height: CGFloat = ComponentMetrics.player.height
    @ViewBuilder var content: Content
    var body: some View {
        HStack(spacing: ComponentMetrics.player.gap) { content }
            .padding(.horizontal, ComponentMetrics.player.horizontal).frame(height: height)
            .environment(\.componentVideoControls, true).environment(\.colorScheme, .dark).videoBarGlass(ComponentMetrics.player.radius)
    }
}

/// .resume: a course-tinted preview with title, metadata, progress and an action slot.
struct ComponentResumeCard<Actions: View>: View {
    let title: String
    let subtitle: String
    let detail: String
    let fraction: Double
    var abbreviation = ""
    var hueIndex = 1
    @ViewBuilder var actions: Actions
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let wash = CoursePalette.hues[hueIndex].tileWash(for: scheme)
        HStack(spacing: ComponentMetrics.resume.gap) {
            CourseTileIcon(abbreviation: abbreviation, hueIndex: hueIndex, size: 48, cornerRadius: 10)
            VStack(alignment: .leading, spacing: 4) {
                Text(subtitle).font(.system(size: 11, weight: .semibold)).foregroundStyle(BeepbarStyle.Tokens.secondary.color)
                Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(2)
                HStack(spacing: 8) {
                    ComponentProgressTrack(fraction: fraction, hueIndex: hueIndex)
                    Text(detail).font(.system(size: 11)).foregroundStyle(BeepbarStyle.Tokens.secondary.color)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            actions
        }.foregroundStyle(BeepbarStyle.Tokens.label.color).padding(ComponentMetrics.resume.padding)
            .background(LinearGradient(colors: [wash.0.color, wash.1.color], startPoint: .topLeading, endPoint: .bottomTrailing),
                        in: RoundedRectangle(cornerRadius: ComponentMetrics.resume.radius))
            .hairlineRing(cornerRadius: ComponentMetrics.resume.radius)
    }
}
