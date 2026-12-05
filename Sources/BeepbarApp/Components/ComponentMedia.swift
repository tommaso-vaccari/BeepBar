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
    var action: () -> Void = {}
    @State private var hovering = false
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let cover = variant != .card
        let ghost = variant == .coverGlass
        Button(action: action) {
            HStack(spacing: cover ? ComponentMetrics.coverButton.gap : ComponentMetrics.cta.gap) {
                if !ghost {
                    // `.cta.alt .pl`: a person outline (`ic xs`) for the sign-in, not a key.
                    Image(systemName: loginRequired ? "person" : "play.fill").font(.system(size: loginRequired ? 9 : 10, weight: loginRequired ? .semibold : .regular))
                        .frame(width: ComponentMetrics.playDisc.width, height: ComponentMetrics.playDisc.height)
                        .foregroundStyle(loginRequired ? ShellMetrics.badgeWarningInk.color : .white)
                        .background(loginRequired ? BeepbarStyle.Tokens.warn.color : CoursePalette.hues[hueIndex].light.color, in: Circle())
                        .scaleEffect(hovering ? (cover ? 1.12 : 1.1) : 1)
                }
                if ghost { Image(systemName: "checkmark").frame(width: 14, height: 14) }
                // The grid card hides the title (`.grid .cta .ct{display:none}`) and lets the
                // detail take its place beside the disc (`.grid .cta .cp{flex:1}`).
                if !title.isEmpty || cover { Text(title).font(.system(size: cover ? 13 : 12, weight: cover ? .semibold : .regular)).lineLimit(1) }
                if !cover, !title.isEmpty { Spacer(minLength: 0) }
                if !detail.isEmpty { Text(detail).font(.system(size: 11)).monospacedDigit().foregroundStyle(BeepbarStyle.Tokens.secondary.color) }
                if !cover, title.isEmpty { Spacer(minLength: 0) }
            }.foregroundStyle(ghost ? .white : cover ? ComponentTokens.coverInk.color : BeepbarStyle.Tokens.label.color)
                .padding(ghost ? ComponentMetrics.coverGhostPadding : cover ? ComponentMetrics.coverButtonPadding : ComponentMetrics.ctaPadding)
                .frame(height: cover ? ComponentMetrics.coverButton.height : ComponentMetrics.cta.height)
                .background((ghost ? ComponentTokens.coverGhost : cover ? ComponentTokens.coverButton : hovering ? ComponentTokens.ctaHover : ComponentTokens.cta).color, in: RoundedRectangle(cornerRadius: cover ? ComponentMetrics.coverButton.radius : ComponentMetrics.cta.radius))
                .overlay(Capsule().strokeBorder(ghost ? .white.opacity(0.3) : cover ? .clear : BeepbarStyle.Tokens.hair.color, lineWidth: 0.5))
        }.buttonStyle(ComponentPressStyle(scale: cover ? 0.96 : 0.97)).onHover { hovering = $0 }.animation(BeepbarStyle.Motion.control, value: hovering).componentFocus(cover ? ComponentMetrics.coverButton.radius : ComponentMetrics.cta.radius)
    }
}

/// .vchip/.donechip: video controls stay white over the dark player regardless of app appearance.
struct ComponentVideoChip: View {
    let title: String
    var symbol: String? = nil
    var done = false
    var action: () -> Void = {}
    @State private var hovering = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: ComponentMetrics.videoChip.gap) {
                if let symbol { Image(systemName: symbol).frame(width: 14, height: 14) }
                Text(title)
            }.font(.system(size: ComponentMetrics.videoChip.font, weight: .semibold)).foregroundStyle(.white)
                .padding(.horizontal, ComponentMetrics.videoChip.horizontal).frame(height: ComponentMetrics.videoChip.height)
                .background((done ? ComponentTokens.videoDone : hovering ? ComponentTokens.videoChipHover : ComponentTokens.videoChip).color, in: Capsule())
        }.buttonStyle(ComponentPressStyle(scale: 0.9)).onHover { hovering = $0 }.animation(BeepbarStyle.Motion.control, value: hovering).componentFocus(ComponentMetrics.videoChip.radius)
            .accessibilityAddTraits(done ? .isSelected : [])
    }
}

/// .mk: In class and its Undo state are actions supplied by the containing page.
struct ComponentMarkButton: View {
    var undo = false
    var action: () -> Void = {}
    @State private var hovering = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: ComponentMetrics.mark.gap) {
                Image(systemName: undo ? "arrow.uturn.backward" : "checkmark")
                Text(undo ? tr("Annulla", "Undo") : tr("In aula", "In class"))
            }.font(.system(size: ComponentMetrics.mark.font, weight: .semibold))
                .foregroundStyle((undo ? BeepbarStyle.Tokens.label : BeepbarStyle.Tokens.okInk).color)
                .padding(undo ? ComponentMetrics.undoPadding : ComponentMetrics.markPadding).frame(height: ComponentMetrics.mark.height)
                .background((undo ? BeepbarStyle.Tokens.fill2 : hovering ? ComponentTokens.markHover : BeepbarStyle.Tokens.okBackground).color, in: Capsule())
        }.buttonStyle(ComponentPressStyle(scale: 0.95)).onHover { hovering = $0 }.animation(BeepbarStyle.Motion.control, value: hovering).componentFocus(ComponentMetrics.mark.radius)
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
            Image(systemName: symbol).font(.system(size: 16))
                .frame(width: ComponentMetrics.footerIcon.width, height: ComponentMetrics.footerIcon.height)
                .foregroundStyle((hovering ? BeepbarStyle.Tokens.label : BeepbarStyle.Tokens.secondary).color)
                .background(hovering ? BeepbarStyle.Tokens.fill2.color : .clear, in: Circle())
        }.buttonStyle(ComponentPressStyle(scale: ComponentInteraction.tileScale)).onHover { hovering = $0 }.animation(BeepbarStyle.Motion.control, value: hovering).componentFocus(16).help(label).accessibilityLabel(label)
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
    @State private var hovering = false
    var body: some View {
        GeometryReader { proxy in
            let x = proxy.size.width * min(1, max(0, fraction))
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.25)).frame(height: hovering ? 6 : 4)
                Capsule().fill(CoursePalette.hues[hueIndex].dark.color).frame(width: x, height: hovering ? 6 : 4)
                Circle().fill(.white).frame(width: 14, height: 14).shadow(color: .black.opacity(0.4), radius: 4, y: 1)
                    .scaleEffect(hovering ? 1.15 : 1).offset(x: x - 7)
            }.frame(height: ComponentMetrics.scrubber.height).contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { fraction = min(1, max(0, $0.location.x / max(1, proxy.size.width))) })
        }.frame(height: ComponentMetrics.scrubber.height).onHover { hovering = $0 }.animation(BeepbarStyle.Motion.control, value: hovering)
            .accessibilityElement(children: .ignore).accessibilityLabel(tr("Posizione", "Position"))
            .accessibilityValue("\(Int(min(1, max(0, fraction)) * 100))%")
            .focusable().componentFocus(2)
            .onKeyPress(.leftArrow) { fraction = max(0, fraction - 0.05); return .handled }
            .onKeyPress(.rightArrow) { fraction = min(1, fraction + 0.05); return .handled }
            .accessibilityAdjustableAction { direction in fraction = min(1, max(0, fraction + (direction == .increment ? 0.05 : -0.05))) }
    }
}

/// .vctl: the player glass bar. Contents are supplied by the player slice, not this library.
struct ComponentPlayerBar<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        HStack(spacing: ComponentMetrics.player.gap) { content }
            .padding(.horizontal, ComponentMetrics.player.horizontal).frame(height: ComponentMetrics.player.height)
            .environment(\.componentVideoControls, true).environment(\.colorScheme, .dark).componentGlass(ComponentMetrics.player.radius, tint: ComponentTokens.videoBar)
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
