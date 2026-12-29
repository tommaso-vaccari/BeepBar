import BeepbarCore
import SwiftUI

/// .cover: course artwork is provided as an Image; the fallback remains the course identity hue.
struct ComponentCourseCover<Actions: View>: View {
    let title: String
    let detail: String
    var image: Image? = nil
    var courseID: Int64? = nil
    @Environment(\.courseArtworkCache) private var artwork
    var hueIndex = 1
    /// `.cm`'s first item (`.sw`): a status dot with its word, in white on the shade. Optional.
    var status: (word: String, dot: ColorToken)? = nil
    /// `.cm`'s items after the status, 12 pt apart (counts, folder path). When empty `detail` is
    /// shown instead, as before this parameter existed.
    var meta: [String] = []
    /// Native minimum-window variant (#339). The board's fixed-height cover stays unchanged.
    var compactLayout = false
    @ViewBuilder var actions: Actions
    @State private var settled = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        HStack(alignment: .bottom, spacing: ComponentMetrics.cover.gap) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: BeepbarStyle.TypeSize.title, weight: .bold)).tracking(-0.22)
                    .lineLimit(compactLayout ? nil : 1)
                    .fixedSize(horizontal: false, vertical: compactLayout)
                    // `.cover h1` inherits `.mac`'s line-height 1.35: a 29.7 pt line, 3 pt more than SwiftUI's own.
                    .cssLineHeight(size: BeepbarStyle.TypeSize.title)
                if status == nil && meta.isEmpty {
                    Text(detail).font(.system(size: 12)).foregroundStyle(.white.opacity(0.86))
                } else if compactLayout {
                    // Counts and a long folder path share the available text width instead of
                    // competing as single-line HStack children; the cover can grow vertically.
                    VStack(alignment: .leading, spacing: BeepbarStyle.space(1)) {
                        if let status {
                            HStack(spacing: BeepbarStyle.space(1)) {
                                StatusDot(token: status.dot)
                                Text(status.word).fontWeight(.semibold)
                            }.foregroundStyle(.white)
                        }
                        Text(meta.joined(separator: tr(" · ", " · ")))
                    }
                    .font(.system(size: BeepbarStyle.TypeSize.small))
                    .foregroundStyle(.white.opacity(0.86))
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
                } else {
                    HStack(spacing: ComponentMetrics.coverMetaGap) {
                        if let status {
                            HStack(spacing: 5) {
                                StatusDot(token: status.dot)
                                Text(status.word).fontWeight(.semibold)
                            }.foregroundStyle(.white).fixedSize()
                        }
                        ForEach(Array(meta.enumerated()), id: \.offset) { _, item in Text(item).lineLimit(1) }
                    }.font(.system(size: 12)).foregroundStyle(.white.opacity(0.86))
                        .cssLineHeight(size: 12)  // `.cm`: a 16.2 pt line
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            actions
        }.foregroundStyle(.white).padding(ComponentMetrics.cover.padding)
            .frame(minHeight: ComponentMetrics.cover.height, maxHeight: compactLayout ? nil : ComponentMetrics.cover.height, alignment: .bottom)
            .background {
                GeometryReader { proxy in
                    ZStack {
                        // `.cover .bg { animation: cover-a .45s var(--ease) }`: the picture settles from 1.06 (the shade does not).
                        ZStack {
                            CoursePalette.hues[hueIndex].light.color
                            if let image { image.resizable().scaledToFill().frame(width: proxy.size.width, height: proxy.size.height).clipped() }
                            if let artwork, let courseID {
                                CourseArtwork(cache: artwork, slot: artwork.slot(for: courseID))
                            }
                        }
                        .scaleEffect(settled || reduceMotion ? 1 : 1.06)
                        LinearGradient(stops: [.init(color: ComponentTokens.coverShade[0].color, location: 0), .init(color: ComponentTokens.coverShade[1].color, location: 0.55), .init(color: ComponentTokens.coverShade[2].color, location: 1)], startPoint: .leading, endPoint: .trailing)
                    }
                }
                // The backdrop (picture, hue, shade) is never interactive; see `CourseArtwork`. Only
                // the background: the cover's own Play buttons stay clickable.
                .allowsHitTesting(false)
            }.clipShape(RoundedRectangle(cornerRadius: ComponentMetrics.cover.radius))
            // The picture's settle replays whenever the course changes (`nv0`/`nv1`), and on first appearance.
            .onAppear { settle() }
            .onChange(of: courseID) { settle() }
    }

    private func settle() {
        guard !reduceMotion else { return }
        var instant = Transaction()
        instant.disablesAnimations = true
        withTransaction(instant) { settled = false }
        Task { @MainActor in withAnimation(BeepbarStyle.Motion.ease(0.45)) { settled = true } }
    }
}

/// .logo: reusable brand tile, separate from the installed app's existing asset catalog.
/// The glyph is the board's own outlined cap (`.logo .ic`, a 24-unit SVG at 44 or 15 pt with a
/// 1.8-unit stroke), not SF Symbols' filled `graduationcap`, which is larger and solid.
struct ComponentBrandTile: View {
    var small = false
    var body: some View {
        let glyph: CGFloat = small ? ComponentMetrics.brandGlyphSmall : ComponentMetrics.brandGlyph
        BrandCapGlyph()
            .stroke(.white, style: StrokeStyle(lineWidth: BrandCapGlyph.stroke * glyph / BrandCapGlyph.viewBox, lineCap: .round, lineJoin: .round))
            .frame(width: glyph, height: glyph)
            .frame(width: small ? ComponentMetrics.brandSmall.width : ComponentMetrics.brand.width, height: small ? ComponentMetrics.brandSmall.height : ComponentMetrics.brand.height)
            .background(LinearGradient(stops: [.init(color: ComponentTokens.brand[0].color, location: 0), .init(color: ComponentTokens.brand[1].color, location: 0.52), .init(color: ComponentTokens.brand[2].color, location: 1)], startPoint: .topLeading, endPoint: .bottomTrailing),
                        in: RoundedRectangle(cornerRadius: small ? ComponentMetrics.brandSmall.radius : ComponentMetrics.brand.radius))
            // `inset 0 1px 0 rgba(255,255,255,.45)`: a 1 pt highlight along the top edge only. The whole
            // outline (a `strokeBorder`) read as a white rim round the tile, which the boards do not have.
            .overlay {
                let shape = RoundedRectangle(cornerRadius: small ? ComponentMetrics.brandSmall.radius : ComponentMetrics.brand.radius)
                shape.fill(.white.opacity(0.45))
                    .mask { shape.fill(.white).overlay { shape.fill(.black).offset(y: 1).blendMode(.destinationOut) }.compositingGroup() }
            }
            // `box-shadow: 0 6px 16px -6px`: a negative spread shrinks the shadow's shape by 6 pt a side
            // before it is blurred (sigma 8), which `.shadow` cannot say; its plain version glowed far wider.
            .background {
                RoundedRectangle(cornerRadius: small ? ComponentMetrics.brandSmall.radius : ComponentMetrics.brand.radius)
                    .inset(by: 6).fill(ComponentTokens.brandShadow.color).blur(radius: 8).offset(y: 6)
            }
            .accessibilityElement()
            .accessibilityLabel(tr("BeepBar", "BeepBar"))
    }
}

/// The prototype's cap: `M12 5 21.5 9.5 12 14 2.5 9.5z`, the band
/// `M6.5 11.6v4.2c1.5 1.5 3.4 2.2 5.5 2.2s4-.7 5.5-2.2v-4.2` and the tassel `M21.5 9.5v5`,
/// in a 24-unit box scaled to the frame. Stroke it; it has no fill.
struct BrandCapGlyph: Shape {
    static let viewBox: CGFloat = 24
    static let stroke: CGFloat = 1.8
    func path(in rect: CGRect) -> Path {
        let k = min(rect.width, rect.height) / Self.viewBox
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * k, y: rect.minY + y * k) }
        var path = Path()
        path.move(to: p(12, 5)); path.addLine(to: p(21.5, 9.5)); path.addLine(to: p(12, 14)); path.addLine(to: p(2.5, 9.5)); path.closeSubpath()
        path.move(to: p(6.5, 11.6)); path.addLine(to: p(6.5, 15.8))
        path.addCurve(to: p(12, 18), control1: p(8, 17.3), control2: p(9.9, 18))
        path.addCurve(to: p(17.5, 15.8), control1: p(14.1, 18), control2: p(16, 17.3))
        path.addLine(to: p(17.5, 11.6))
        path.move(to: p(21.5, 9.5)); path.addLine(to: p(21.5, 14.5))
        return path
    }
}

/// .ql/.qlh/.qlb/.thumbs/.page: visual Quick Look frame only. Its owner supplies document content.
struct ComponentQuickLook<Document: View>: View {
    let title: String
    let subtitle: String
    let pages: Int
    @Binding var selectedPage: Int
    var close: () -> Void = {}
    var open: () -> Void = {}
    var previous: (() -> Void)? = nil
    var next: (() -> Void)? = nil
    var reveal: () -> Void = {}
    var mutationHelp = ""
    var maximumSize: CGSize? = nil
    @ViewBuilder var document: Document
    @State private var pageDirection: CGFloat = 1
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: ComponentMetrics.quickHeader.gap) {
                IconButton(systemImage: "xmark", label: tr("Chiudi", "Close"), action: close)
                IconButton(systemImage: "chevron.left", label: tr("File precedente", "Previous file"), action: { pageDirection = -1; previous?() })
                    .disabled(previous == nil).accessibilityIdentifier("materials-previous")
                IconButton(systemImage: "chevron.right", label: tr("File successivo", "Next file"), action: { pageDirection = 1; next?() })
                    .disabled(next == nil).accessibilityIdentifier("materials-next")
                VStack(spacing: 0) {
                    Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1).cssLineHeight(size: 13)
                    Text(subtitle).font(.system(size: 11)).foregroundStyle(BeepbarStyle.Tokens.secondary.color).cssLineHeight(size: 11)
                }.frame(maxWidth: .infinity)
                    .modifier(QuickLookPageMotion(token: title, dx: 8 * pageDirection))
                IconButton(systemImage: "pencil", label: tr("Rinomina", "Rename"), action: {})
                    .disabled(true).help(mutationHelp)
                IconButton(systemImage: "trash", label: tr("Sposta nel Cestino", "Move to Trash"), action: {})
                    .disabled(true).help(mutationHelp)
                IconButton(systemImage: "folder", label: tr("Mostra nel Finder", "Show in Finder"), action: reveal)
                    .accessibilityIdentifier("materials-finder")
                ComponentButton(title: tr("Apri", "Open"), action: open).accessibilityIdentifier("component-quicklook-open")
            }.padding(.horizontal, ComponentMetrics.quickHeader.horizontal).frame(height: ComponentMetrics.quickHeader.height)
                .overlay(alignment: .bottom) { Rectangle().fill(BeepbarStyle.Tokens.hair.color).frame(height: 0.5) }
            HStack(alignment: .top, spacing: ComponentMetrics.quickBody.gap) {
                // `.thumbs`: buttons and their number labels are siblings of one column, all 8 pt apart.
                VStack(spacing: ComponentMetrics.quickThumbs.gap) {
                    ForEach(0..<max(0, pages), id: \.self) { page in
                        Button { selectedPage = page } label: {
                            let ring: CGFloat = selectedPage == page ? 2.5 : 0.5
                            RoundedRectangle(cornerRadius: ComponentMetrics.quickThumb.radius).fill(Color.white).frame(height: ComponentMetrics.quickThumb.height)
                                // `.thumbs button` (7 Dec): a page preview drawn as three text lines, the
                                // three background gradients at 10 pt from the top-left (46% x 4, 70% x 3, 60% x 3).
                                .overlay(alignment: .topLeading) { QuickLookThumbLines() }
                                // `box-shadow: 0 0 0 2.5px var(--new)` / `0 0 0 .5px var(--hair)`: a ring outside the box.
                                .overlay(RoundedRectangle(cornerRadius: ComponentMetrics.quickThumb.radius).inset(by: -ring / 2)
                                    .stroke(selectedPage == page ? BeepbarStyle.Tokens.new.color : BeepbarStyle.Tokens.hair.color, lineWidth: ring))
                        }.buttonStyle(.plain).componentFocus(6)
                        Text(tr("\(page + 1)", "\(page + 1)")).font(.system(size: 10)).foregroundStyle(BeepbarStyle.Tokens.secondary.color)
                            .cssLineHeight(size: 10)
                    }
                }.frame(width: ComponentMetrics.quickThumbs.width)
                document.modifier(QuickLookPageMotion(token: title, dx: 28 * pageDirection)).frame(maxWidth: .infinity, maxHeight: .infinity).clipShape(RoundedRectangle(cornerRadius: 8)).hairlineRing(cornerRadius: 8)
            }.padding(ComponentMetrics.quickBody.padding).background(BeepbarStyle.Tokens.fill.color)
        }.foregroundStyle(BeepbarStyle.Tokens.label.color).frame(width: min(ComponentMetrics.quickLook.width, maximumSize?.width ?? ComponentMetrics.quickLook.width),
                      height: min(ComponentMetrics.quickLook.height, maximumSize?.height ?? ComponentMetrics.quickLook.height))
            .componentGlass(ComponentMetrics.quickLook.radius, menu: true)
            .accessibilityElement(children: .contain)
    }
}

/// The line placeholders of a Quick Look thumbnail (`.thumbs button` background gradients).
private struct QuickLookThumbLines: View {
    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            ZStack(alignment: .topLeading) {
                bar(y: 10, widthFraction: 0.46, height: 4, color: RGBA(hex: 0xd6d6de), of: width)
                bar(y: 22, widthFraction: 0.70, height: 3, color: RGBA(hex: 0xe6e6ec), of: width)
                bar(y: 30, widthFraction: 0.60, height: 3, color: RGBA(hex: 0xe6e6ec), of: width)
            }
        }.allowsHitTesting(false)
    }
    private func bar(y: CGFloat, widthFraction: CGFloat, height: CGFloat, color: RGBA, of width: CGFloat) -> some View {
        Rectangle().fill(color.color).frame(width: width * widthFraction, height: height).offset(x: 10, y: y)
    }
}

/// `.vpop`, `.mi.au`: player menus are CSS-drawn, independent of system menu/glass styling.
/// Both appearances use the same dark surface. Audio has its own 14 pt check column and
/// 5 pt row padding even for the Off row, which has no description.
struct ComponentVideoMenu: View {
    nonisolated static let width: CGFloat = 248
    let heading: String
    let items: [ComponentMenu.Item]
    var audio = false
    var dismiss: () -> Void = {}
    @State private var hovered: String?
    @Environment(\.colorScheme) private var scheme
    @FocusState private var focused: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(heading).font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white.opacity(0.6)).cssLineHeight(size: 11)
                .padding(.horizontal, 9).padding(.top, 4).padding(.bottom, 2)
            ForEach(items) { item in
                row(item).focused($focused, equals: item.id).focusEffectDisabled()
                    .onHover { inside in hovered = inside ? item.id : nil }
            }
        }.padding(5).frame(width: Self.width)
            .background(RGBA(36, 36, 44, 0.86).color, in: RoundedRectangle(cornerRadius: 12))
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(.white.opacity(0.12), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.6), radius: 20, y: 18)
            .fixedSize(horizontal: false, vertical: true).environment(\.colorScheme, .dark)
            .accessibilityElement(children: .contain).accessibilityLabel(heading)
            .onExitCommand(perform: dismiss)
    }

    private func row(_ item: ComponentMenu.Item) -> some View {
        let active = (hovered ?? focused) == item.id && !item.disabled
        return Button(action: item.action) {
            HStack(alignment: audio ? .top : .center, spacing: audio ? 6 : 8) {
                if let checked = item.checked {
                    Text(checked ? "✓" : "").font(.system(size: 12))
                        .frame(width: audio ? 14 : 12, height: audio ? 18 : 16.2)
                        .padding(.leading, audio ? 0 : -3)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.title).font(.system(size: 13, weight: audio ? .medium : .regular))
                        .cssLineHeight(size: 13)
                    if let subtitle = item.subtitle {
                        Text(subtitle).font(.system(size: 11)).foregroundStyle(.white.opacity(0.6))
                            .cssLineHeight(size: 11)
                    }
                }.fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                if !item.shortcut.isEmpty {
                    Text(item.shortcut).font(.system(size: 12.5)).tracking(0.5)
                        .foregroundStyle(.white.opacity(active ? 0.85 : 0.6)).fixedSize()
                }
            }.foregroundStyle(.white.opacity(item.disabled ? 0.4 : 1))
                .padding(.horizontal, 9).padding(.vertical, audio ? 5 : 2).frame(minHeight: 24)
                .background(active ? RGBA(hex: scheme == .dark ? 0x3b9bff : 0x0a7aff).color : .clear, in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(item.disabled)
            .accessibilityIdentifier("component-menu-item-\(item.id)")
            .accessibilityAddTraits(item.checked == true ? .isSelected : [])
    }
}

/// `.nxt`: the prototype's suggestion stays dark in both appearances. The solid course
/// colour is the CSS fallback when no thumbnail artwork is supplied.
struct ComponentNextCard: View {
    let title: String
    let subtitle: String
    var detail: String? = nil
    var hueIndex = 1
    var action: () -> Void = {}
    var body: some View {
        Button(action: action) {
            HStack(alignment: .center, spacing: 10) {
                CourseTileIcon(abbreviation: "", hueIndex: hueIndex, size: 44, cornerRadius: 8, showsLabel: false)
                VStack(alignment: .leading, spacing: 2) {
                    Text(subtitle).font(.system(size: 11)).foregroundStyle(.white.opacity(0.66)).cssLineHeight(size: 11)
                    Text(title).font(.system(size: 12, weight: .bold)).cssLineHeight(size: 12)
                        .fixedSize(horizontal: false, vertical: true)
                    if let detail { Text(detail).font(.system(size: 11)).foregroundStyle(.white.opacity(0.66)).cssLineHeight(size: 11) }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.foregroundStyle(.white).padding(10).frame(width: 220)
                .background(LinearGradient(colors: [RGBA(60, 60, 72, 0.55).color, RGBA(24, 24, 32, 0.5).color],
                                           startPoint: .top, endPoint: .bottom), in: RoundedRectangle(cornerRadius: 14))
                .background {
                    RoundedRectangle(cornerRadius: 14).fill(.ultraThinMaterial).environment(\.colorScheme, .dark)
                }
                .overlay(alignment: .top) {
                    RoundedRectangle(cornerRadius: 14).strokeBorder(.white.opacity(0.2), lineWidth: 1)
                        .mask(LinearGradient(colors: [.white, .clear], startPoint: .top, endPoint: .bottom))
                }
        }.buttonStyle(ComponentPressStyle()).componentFocus(14)
    }
}

/// A toast owns only its presentation lifetime, never the action's Undo record (#335).
/// Hover consumes no remaining time; replacement gets fresh state through the owner's `.id`.
struct ComponentToast<Content: View>: View {
    @ViewBuilder var content: (_ dismiss: @escaping () -> Void) -> Content
    @State private var mounted = true
    @State private var shown = true
    @State private var hovering = false
    @State private var remaining: Duration = .seconds(6)
    @State private var started: ContinuousClock.Instant?

    var body: some View {
        ZStack {
            if mounted {
                content({ mounted = false })
                    .toastMotion(isShown: shown)
                    .allowsHitTesting(shown)
                    .onHover { inside in
                        guard shown, hovering != inside else { return }
                        if inside, let started {
                            remaining = max(.zero, remaining - started.duration(to: .now))
                        }
                        started = nil
                        hovering = inside
                    }
            }
        }
        .task(id: mounted && !hovering) {
            guard mounted, shown, !hovering else { return }
            started = .now
            do {
                try await Task.sleep(for: remaining)
                try Task.checkCancellation()
                started = nil
                shown = false
                // Keep the glass mounted for `.toast.out` before removing presentation only.
                try await Task.sleep(for: .seconds(OverlayToast.exitDuration))
                try Task.checkCancellation()
                mounted = false
            } catch { /* Hover or removal cancels the one-shot wait. */ }
        }
    }
}


private struct QuickLookPageMotion: ViewModifier {
    let token: String
    let dx: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func body(content: Content) -> some View {
        content.keyframeAnimator(initialValue: 1.0, trigger: token) { [reduceMotion, dx] view, progress in
            let p = reduceMotion ? 1 : BeepbarStyle.Motion.Curve.ease.value(progress)
            view.opacity(p).offset(x: dx * (1 - p))
        } keyframes: { _ in
            LinearKeyframe(0, duration: 0)
            LinearKeyframe(1, duration: 0.26)
        }
    }
}
