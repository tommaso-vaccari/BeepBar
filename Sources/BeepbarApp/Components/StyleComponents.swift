import BeepbarCore
import SwiftUI

// Building blocks of the new visual system (issue #336), each matching a class of
// docs/new-ui/design/app.css in size, radius and colour. They are fed plain values: none of them
// reads a controller, so a page adopts them by mapping its own model onto these structs, and the
// gallery (`StyleGallery`) can show them with the prototype's sample data.
//
// Colour rules: the course hue is identity (tile, bars, play); status is a dot
// plus a word; blue means new; graphite means action and selection.

extension View {
    /// Sets the hairline-ring background used by cards, fields and floating pieces.
    func hairlineRing(cornerRadius: CGFloat) -> some View {
        overlay(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).strokeBorder(BeepbarStyle.Tokens.hair.color, lineWidth: BeepbarStyle.hairline))
    }
}

// MARK: Status

/// The status dot, `.dot` / `.sw::before`: 6 pt.
struct StatusDot: View {
    let token: ColorToken
    var body: some View {
        Circle().fill(token.color).frame(width: ComponentMetrics.dot.width, height: ComponentMetrics.dot.height)
            // `.dot, .sw::before { transition: background-color .3s }`: a status changing colour fades.
            .motionAnimation(BeepbarStyle.Motion.Curve.css.animation(0.3), value: token)
            .accessibilityHidden(true)
    }
}

/// The syncing dot, `.stt .dot.n, .who .dot.n`: the "new" blue dot breathing, `bb-breathe`
/// (1.4 s `ease-in-out`, infinite, opacity 1 → .35 at 50% → 1). Only while it is on screen; a
/// clock-driven timeline, so nothing runs once it leaves. Under Reduce Motion
/// (`animation: none !important`) it stays at full opacity.
struct BreathingDot: View {
    var token: ColorToken = BeepbarStyle.Tokens.new
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var born = Date()
    var body: some View {
        Group {
            if reduceMotion { dot(1) } else {
                TimelineView(.animation(minimumInterval: 1.0 / 30)) { context in
                    let cycle = BeepbarStyle.Motion.breatheDuration
                    let p = context.date.timeIntervalSince(born).truncatingRemainder(dividingBy: cycle) / cycle
                    dot(BeepbarStyle.Motion.keyframes(p, BeepbarStyle.Motion.Frames.breathe, curve: .easeInOut))
                }
            }
        }
        .accessibilityHidden(true)
    }
    private func dot(_ opacity: Double) -> some View {
        Circle().fill(token.color).frame(width: ComponentMetrics.dot.width, height: ComponentMetrics.dot.height).opacity(opacity)
    }
}

/// A status as a dot plus its word (`.sw`): the word is what carries the meaning, so colour is
/// never the only signal.
struct StatusIndicator: View {
    let status: ProgressStatus

    var body: some View {
        HStack(spacing: 5) {
            StatusDot(token: status.dot).caughtUpSignal(status == .caughtUp)
            Text(status.word)
                .font(BeepbarStyle.font(BeepbarStyle.TypeSize.caption, .semibold))
                .foregroundStyle(BeepbarStyle.Tokens.secondary.color)
                .lineLimit(1)
        }
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}

// MARK: Progress

/// One bar per lesson (`.hist` / `.hb`): the height is how much of the lesson was watched, a
/// half-height bar means started, and a blue outline means new. Colour is the course hue.
struct ProgressHistogram: View {
    let lessons: [LessonProgress]
    let hueIndex: Int
    var height: CGFloat = ComponentMetrics.histogram.height
    var barSpacing: CGFloat = ComponentMetrics.histogram.gap
    var barRadius: CGFloat = ComponentMetrics.histogramBar.radius
    /// `bb-wipe` (`.pcard .hist`): when set, the bars are revealed from the left after this many
    /// seconds the first time they appear. nil draws them at once.
    var entranceDelay: Double? = nil
    /// How a new lesson is marked: the cards' blue outline, or (the panel's compact histogram,
    /// `.phist .hb.nw`) the bar's own background turned half blue, with no outline.
    enum NewStyle { case outline, tint }
    var newStyle: NewStyle = .outline
    /// The widest a bar gets. A course with few lessons on a wide Home card had square 18 pt
    /// blocks; with a cap the bars keep their slim shape and the row starts at the left.
    var maxBarWidth: CGFloat? = nil
    @Environment(\.colorScheme) private var scheme

    /// The most bars one histogram draws. The mockup's `.hist` has `flex: 1` bars and no limit
    /// (its boards show 20), but a real course has 45-80 lessons: at 2 pt of gap the bars of a
    /// grid card would shrink to hairlines, so past this many lessons neighbouring ones share a
    /// bar (`barLessons`). One rule for every histogram: Home, the panel and the gallery.
    nonisolated static let maxBars = 30

    /// What the histogram draws for `lessons`: all of them up to `maxBars`; beyond that,
    /// consecutive lessons are merged into `maxBars` buckets keeping their order. A bucket's
    /// height is the mean of its lessons' bar fill (so the overall shape and the share watched
    /// survive) and it is outlined blue when any lesson in it is new, so a new lesson is never
    /// hidden by the merge. Pure and cheap: O(lessons), run once per body.
    nonisolated static func barLessons(_ lessons: [LessonProgress]) -> [LessonProgress] {
        guard lessons.count > maxBars else { return lessons }
        return (0..<maxBars).map { bucket in
            let slice = lessons[(bucket * lessons.count / maxBars)..<((bucket + 1) * lessons.count / maxBars)]
            let mean = slice.reduce(0.0) { $0 + $1.barFill } / Double(slice.count)
            return LessonProgress(watched: mean, isNew: slice.contains { $0.isNew && !$0.isDone })
        }
    }

    var body: some View {
        let fill = CoursePalette.hues[hueIndex].solid(for: scheme).color
        HStack(alignment: .bottom, spacing: barSpacing) {
            ForEach(Array(Self.barLessons(lessons).enumerated()), id: \.offset) { _, lesson in
                RoundedRectangle(cornerRadius: barRadius, style: .continuous)
                    .fill(newStyle == .tint && lesson.isNew && !lesson.isDone ? BeepbarStyle.Tokens.new.color.opacity(0.5) : BeepbarStyle.Tokens.fill2.color)
                    // `.hb{flex:1}`: a bar is as wide as the row leaves it, never as wide as it
                    // would like to be. A shape's ideal width is 10 pt, and an HStack of many bars
                    // reported the sum to the panel's grid, which grew its columns past the panel.
                    .frame(minWidth: 0, idealWidth: 0, maxWidth: maxBarWidth ?? .infinity)
                    .overlay(alignment: .bottom) {
                        GeometryReader { proxy in
                            RoundedRectangle(cornerRadius: barRadius, style: .continuous)
                                .fill(fill)
                                .frame(height: proxy.size.height * lesson.barFill)
                                .frame(maxHeight: .infinity, alignment: .bottom)
                                // `.hb span { transition: height .45s var(--ease) }`
                                .motionAnimation(BeepbarStyle.Motion.progress, value: lesson.barFill)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: barRadius, style: .continuous))
                    .overlay {
                        if lesson.isNew, newStyle == .outline {
                            RoundedRectangle(cornerRadius: barRadius, style: .continuous).strokeBorder(BeepbarStyle.Tokens.new.color, lineWidth: 1.5)
                        }
                    }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: height)
        .wipeEntrance(delay: entranceDelay)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tr("\(lessons.filter(\.isDone).count) di \(lessons.count) lezioni viste", "\(lessons.filter(\.isDone).count) of \(lessons.count) lessons watched"))
    }
}

/// A filled sector, starting at 12 o'clock.
struct PieSlice: Shape {
    var fraction: Double
    var animatableData: Double {
        get { fraction }
        set { fraction = newValue }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard fraction > 0 else { return path }
        let center = CGPoint(x: rect.midX, y: rect.midY)
        path.move(to: center)
        path.addArc(center: center, radius: min(rect.width, rect.height) / 2, startAngle: .degrees(-90), endAngle: .degrees(-90 + 360 * min(1, fraction)), clockwise: false)
        path.closeSubpath()
        return path
    }
}

/// How much of the course was watched, as a pie (`.pie`): calmer than the histogram, it says how
/// many lessons were seen, not which are missing or new.
struct ProgressPie: View {
    let fraction: Double
    let hueIndex: Int
    var size: CGFloat = ComponentMetrics.pie.width
    /// `bb-pie` (`.pcard .pie`): when set, the slice grows from empty over .7 s after this many seconds.
    var entranceDelay: Double? = nil
    @State private var filled = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack {
            Circle().fill(BeepbarStyle.Tokens.fill2.color)
            PieSlice(fraction: entranceDelay == nil || filled ? fraction : 0).fill(CoursePalette.hues[hueIndex].solid(for: scheme).color)
        }
        .onAppear {
            guard let entranceDelay, !filled else { return }
            if reduceMotion { filled = true } else { withAnimation(BeepbarStyle.Motion.ease(0.7, delay: entranceDelay)) { filled = true } }
        }
        .frame(width: size, height: size * ComponentMetrics.pie.height / ComponentMetrics.pie.width)
        .overlay(Circle().strokeBorder(BeepbarStyle.Tokens.hair.color, lineWidth: BeepbarStyle.hairline))
        // `transition: --p .45s var(--ease)`
        .motionAnimation(BeepbarStyle.Motion.progress, value: fraction)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tr("\(Int((fraction * 100).rounded()))% visto", "\(Int((fraction * 100).rounded()))% watched"))
    }
}

/// The thin progress bar inside a lesson row (`.prog`): 44 x 4.
struct LessonProgressBar: View {
    let fraction: Double
    let hueIndex: Int
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        RoundedRectangle(cornerRadius: ComponentMetrics.progress.radius)
            .fill(BeepbarStyle.Tokens.fill2.color)
            .frame(width: ComponentMetrics.progress.width, height: ComponentMetrics.progress.height)
            .overlay(alignment: .leading) {
                RoundedRectangle(cornerRadius: ComponentMetrics.progress.radius).fill(CoursePalette.hues[hueIndex].solid(for: scheme).color)
                    .frame(width: ComponentMetrics.progress.width * min(1, max(0, fraction)), height: ComponentMetrics.progress.height)
            }
            .clipShape(Capsule())
            .accessibilityHidden(true)
    }
}

// MARK: Course tile

/// The square at the head of a course tile.
/// - With `image` (the course's own picture, `.ci` in the mockup) the picture fills the square,
///   clipped to the same rounded shape.
/// - Without it (`nil`, the default) the tile shows the course colour with the abbreviation. This is
///   the documented fallback, used while no picture is available or when loading one failed.
///
/// The abbreviation is drawn whole or not at all (`fallbackLabelSize`), never cut to «N…»: a
/// 18 pt tile once showed NAML that way in the sidebar (wave 1 fix, issue #337). It takes the
/// type of the abbreviation chip (`.cab`: bold, tracking .02 em) at 10.5 pt, or smaller down to
/// `minimumLabelSize` to fit; a tile too small for the whole abbreviation shows its colour alone,
/// as the mockup's 20 pt sidebar tile (`.th`) carries no text beside the name.
/// The cover of a course without a picture: a few soft shapes in the course colour and its
/// neighbour in the palette, laid out from the course id. Every course keeps its own composition
/// across launches and palettes (the seed is the id, the colours are read from the palette in use).
struct CourseGeneratedArt: View {
    struct Shape: Equatable {
        enum Kind: Equatable { case circle, roundedRect }
        var kind: Kind
        /// Centre, as fractions of the cover's width and height.
        var x: Double, y: Double
        /// Size, as a fraction of the cover's longer side.
        var width: Double, height: Double
        /// Corner radius as a fraction of the shorter side of the shape.
        var corner: Double
        var rotation: Double
        /// 0 and 1 lighten and darken the course colour, 2 and 3 its neighbour.
        var tone: Int
        var opacity: Double
    }

    let seed: UInt64
    let hue: CourseHue
    /// The appearance whose colours are drawn; `nil` follows the view. Home's mosaic draws its
    /// covers in the light colours in both appearances.
    var scheme: ColorScheme? = nil
    @Environment(\.colorScheme) private var environmentScheme

    /// The course id when there is one; otherwise a stable hash of the abbreviation (not
    /// `hashValue`, which changes on every launch).
    nonisolated static func seed(courseID: Int64?, abbreviation: String) -> UInt64 {
        if let courseID { return UInt64(bitPattern: courseID) }
        return abbreviation.utf8.reduce(0xcbf29ce484222325 as UInt64) { ($0 ^ UInt64($1)) &* 0x100000001b3 }
    }

    /// The composition for `seed`: deterministic, so tests and the gallery can pin it.
    nonisolated static func shapes(seed: UInt64, count: Int = 5) -> [Shape] {
        var state = seed &+ 0x632BE59BD9B4E019
        func next() -> Double {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            z ^= z >> 31
            return Double(z >> 11) / Double(UInt64(1) << 53)
        }
        return (0..<count).map { index in
            let circle = next() < 0.5
            let size = 0.3 + next() * 0.5
            let aspect = circle ? 1 : 0.6 + next() * 0.8
            return Shape(kind: circle ? .circle : .roundedRect,
                         x: next(), y: next(), width: size, height: size * aspect,
                         corner: circle ? 0.5 : 0.1 + next() * 0.3, rotation: next() * 90,
                         tone: (index + Int(next() * 4)) % 4, opacity: 0.55 + next() * 0.35)
        }
    }

    var body: some View {
        let scheme = scheme ?? environmentScheme
        let hues = CoursePalette.hues
        let index = hues.firstIndex { $0.id == hue.id } ?? 0
        let neighbour = hues.isEmpty ? hue : hues[(index + 1) % hues.count]
        let base = hue.solid(for: scheme), other = neighbour.solid(for: scheme)
        let tones = [base.mixed(0.7, with: .white(1)), base.shaded(0.24), other.mixed(0.72, with: .white(1)), other.shaded(0.2)]
        let shapes = Self.shapes(seed: seed)
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(base.color))
            let side = max(size.width, size.height)
            for shape in shapes {
                let width = shape.width * side, height = shape.height * side
                var layer = context
                layer.translateBy(x: shape.x * size.width, y: shape.y * size.height)
                layer.rotate(by: .degrees(shape.rotation))
                let rect = CGRect(x: -width / 2, y: -height / 2, width: width, height: height)
                let path = shape.kind == .circle ? Path(ellipseIn: rect)
                    : Path(roundedRect: rect, cornerRadius: min(width, height) * shape.corner, style: .continuous)
                layer.fill(path, with: .color(tones[shape.tone].color.opacity(shape.opacity)))
            }
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

struct CourseTileIcon: View {
    /// The `.cab` type size, the largest the label takes.
    nonisolated static let labelSize: CGFloat = BeepbarStyle.TypeSize.badge
    /// Below this the label is no longer legible, so the tile draws none. 7 pt, not 7.5: at 7.5
    /// a five-letter abbreviation (NMPDE) did not fit the menu bar panel's 34 pt tile, which then
    /// showed its colour alone (#347).
    nonisolated static let minimumLabelSize: CGFloat = 7
    /// Room kept on each side of the label inside the tile.
    nonisolated static let labelInset: CGFloat = 3

    /// The point size at which `abbreviation` fits whole in a `size` pt tile, or `nil` when it
    /// would have to go below `minimumLabelSize` (the tile then shows only its colour).
    /// `width(text, pointSize)` measures the label; AppKit's measurement in the app.
    nonisolated static func fallbackLabelSize(_ abbreviation: String, size: CGFloat,
                                              width: (String, CGFloat) -> CGFloat = measuredWidth) -> CGFloat? {
        guard !abbreviation.isEmpty else { return nil }
        let room = size - 2 * labelInset
        let natural = width(abbreviation, labelSize)
        guard natural > 0 else { return nil }
        let fitted = natural <= room ? labelSize : (labelSize * room / natural * 2).rounded(.down) / 2
        return fitted >= minimumLabelSize ? fitted : nil
    }

    /// The label's width in its font (bold system, tracking .02 em), rounded up.
    nonisolated static func measuredWidth(_ text: String, _ pointSize: CGFloat) -> CGFloat {
        let font = NSFont.systemFont(ofSize: pointSize, weight: .bold)
        let attributed = NSAttributedString(string: text, attributes: [.font: font, .kern: pointSize * 0.02])
        return ceil(attributed.size().width)
    }

    let abbreviation: String
    let hueIndex: Int
    /// The course picture, or `nil` for the colour + abbreviation fallback.
    var image: Image? = nil
    var courseID: Int64? = nil
    @Environment(\.courseArtworkCache) private var artwork
    var size: CGFloat = 40
    var cornerRadius: CGFloat = BeepbarStyle.Radius.tile
    /// Compact panel artwork uses the CSS circular border radius.
    var cornerStyle: RoundedCornerStyle = .continuous
    /// The grid card's `.nbg` count on the icon's corner; the list tile shows its count beside the name.
    var cornerCount = 0
    /// `false` where the abbreviation is already written beside the tile (the sidebar row), so
    /// every row's tile looks alike instead of only the short abbreviations fitting.
    var showsLabel = true
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let hue = CoursePalette.hues[hueIndex]
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: cornerStyle)
        shape
            .fill(hue.solid(for: scheme).color)
            .frame(width: size, height: size)
            .overlay {
                if image == nil {
                    CourseGeneratedArt(seed: CourseGeneratedArt.seed(courseID: courseID, abbreviation: abbreviation), hue: hue)
                        .clipShape(shape)
                }
            }
            .overlay {
                if let image {
                    image.resizable().scaledToFill()
                        .frame(width: size, height: size)
                        .clipShape(shape)
                } else if showsLabel, let labelSize = Self.fallbackLabelSize(abbreviation, size: size) {
                    // `fixedSize` so the text is never cut: `fallbackLabelSize` chose a size at
                    // which it fits whole.
                    Text(abbreviation)
                        .font(BeepbarStyle.font(labelSize, .bold))
                        .tracking(labelSize * 0.02)
                        .foregroundStyle(hue.onSolid(for: scheme).color)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .overlay {
                if let artwork, let courseID {
                    CourseArtwork(cache: artwork, slot: artwork.slot(for: courseID)).clipShape(shape)
                }
            }
            .overlay(alignment: .topTrailing) {
                if cornerCount > 0 { CornerCountBadge(count: cornerCount).offset(x: 5, y: -5) }
            }
            .accessibilityHidden(true)
    }
}

/// The count on a grid card's icon (`.nbg`): 16 pt, blue, ringed in the surface colour.
struct CornerCountBadge: View {
    let count: Int
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        RollingText("\(count)")
            .font(BeepbarStyle.font(BeepbarStyle.TypeSize.micro, .bold))
            .foregroundStyle(scheme == .dark ? RGBA(hex: 0x06162B).color : .white)
            .padding(.horizontal, 4)
            .frame(minWidth: 16, minHeight: 16)
            .background(BeepbarStyle.Tokens.new.color, in: Capsule())
            .overlay(Capsule().strokeBorder(BeepbarStyle.Tokens.surface2.color, lineWidth: 1.5).padding(-1.5))
            // `.nbg { animation: bb-pop .4s var(--spring) both; animation-delay: .2 s + stagger }`
            .popInMotion(delay: 0.2)
    }
}

/// A small count (`.bdg`): blue for new items, amber for things that need attention.
struct CountBadge: View {
    enum Style { case new, warning }
    let count: Int
    var style: Style = .new
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let background = (style == .new ? BeepbarStyle.Tokens.new : BeepbarStyle.Tokens.warn).color
        // `.bdg.w` is dark brown on amber, `.bdg.n` white on blue (near-black on the lighter dark blue).
        let ink: Color = style == .new ? (scheme == .dark ? ShellMetrics.badgeNewInkDark.color : .white) : ShellMetrics.badgeWarningInk.color
        RollingText("\(count)")
            .font(BeepbarStyle.font(ShellMetrics.badgeTextSize, .semibold))
            .monospacedDigit()
            .foregroundStyle(ink)
            .padding(.horizontal, ShellMetrics.badgePadding)
            .frame(minWidth: ShellMetrics.badgeSize, minHeight: ShellMetrics.badgeSize)
            .background(background, in: Capsule())
    }
}

/// Everything a course tile shows, as plain values.
struct CourseTileModel: Identifiable, Equatable {
    let id: Int64
    var abbreviation: String
    var name: String
    /// The line under the name ("12 da guardare · ~4 h").
    var meta: String
    var hueIndex: Int
    var newCount = 0
    var lessons: [LessonProgress]
}

/// A course on the Home page, in two pieces with their own styling (app.css):
/// - list (`.cc`): 64 pt row, 14 pt radius, `surface` fill (`surface-2` on hover), 40 pt icon with a
///   10 pt radius, the new-count badge beside the name;
/// - grid (`.pcard`): 16 pt radius, `fill` (`fill-2` on hover), 12 pt padding, 34 pt icon with a 9 pt
///   radius, the count on the icon's corner, a chevron, then the progress row.
/// A wash of the course hue sits over the fill; the status is a dot and a word.
struct CourseTile: View {
    enum Variant { case list, grid }
    enum Progress { case histogram, pie }

    let model: CourseTileModel
    var variant: Variant = .list
    var progress: Progress = .histogram
    /// The course's own picture, shown in the icon square of both variants. `nil` (the default) keeps
    /// the course colour with the abbreviation, the documented fallback. Kept out of the model so
    /// `CourseTileModel` stays plain, `Equatable` data.
    var image: Image? = nil
    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false

    /// The sizes that differ between the two pieces (`.cc` vs `.pcard`), kept pure so a test can
    /// pin them to app.css: the grid card is not the list row at another width.
    nonisolated static func metrics(for variant: Variant) -> (radius: CGFloat, icon: CGFloat, iconRadius: CGFloat) {
        switch variant {
        case .list: (BeepbarStyle.Radius.course, 40, 10)
        case .grid: (ComponentMetrics.card.radius, 34, 9)
        }
    }

    /// The list row sits on `surface` (`surface-2` on hover), the grid card on `fill` (`fill-2`).
    nonisolated static func backgroundToken(for variant: Variant, hovering: Bool) -> ColorToken {
        switch variant {
        case .list: hovering ? BeepbarStyle.Tokens.surface2 : BeepbarStyle.Tokens.surface
        case .grid: hovering ? BeepbarStyle.Tokens.fill2 : BeepbarStyle.Tokens.fill
        }
    }

    var body: some View {
        let hue = CoursePalette.hues[model.hueIndex]
        let wash = hue.tileWash(for: scheme)
        let status = model.lessons.status
        let radius = Self.metrics(for: variant).radius
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let base = Self.backgroundToken(for: variant, hovering: hovering)
        Group {
            switch variant {
            case .list:
                HStack(spacing: BeepbarStyle.space(3)) {
                    CourseTileIcon(abbreviation: model.abbreviation, hueIndex: model.hueIndex, image: image)
                    titleBlock(status: status)
                    Spacer(minLength: 0)
                    if model.newCount > 0 { CountBadge(count: model.newCount, style: .new).padding(.top, 12).frame(maxHeight: .infinity, alignment: .top) }
                }
                .padding(.horizontal, BeepbarStyle.space(3))
                .frame(height: 64)
            case .grid:
                VStack(alignment: .leading, spacing: ComponentMetrics.card.gap) {
                    HStack(spacing: 10) {
                        CourseTileIcon(abbreviation: model.abbreviation, hueIndex: model.hueIndex, image: image, size: Self.metrics(for: .grid).icon, cornerRadius: Self.metrics(for: .grid).iconRadius, cornerCount: model.newCount)
                        titleBlock(status: status, showsStatus: false, spacing: 1)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").font(BeepbarStyle.font(BeepbarStyle.TypeSize.small, .semibold)).foregroundStyle(BeepbarStyle.Tokens.tertiary.color)
                    }
                    .frame(height: 34)
                    HStack(spacing: 10) {
                        switch progress {
                        case .histogram: ProgressHistogram(lessons: model.lessons, hueIndex: model.hueIndex)
                        case .pie:
                            ProgressPie(fraction: model.lessons.watchedFraction, hueIndex: model.hueIndex)
                            Text("\(model.lessons.filter(\.isDone).count)/\(model.lessons.count)")
                                .font(BeepbarStyle.font(BeepbarStyle.TypeSize.caption)).monospacedDigit()
                                .foregroundStyle(BeepbarStyle.Tokens.secondary.color)
                            Spacer(minLength: 0)
                        }
                        StatusIndicator(status: status)
                    }
                }
                .padding(ComponentMetrics.card.padding)
            }
        }
        .background {
            shape.fill(base.color)
            shape.fill(LinearGradient(colors: [wash.0.color, wash.1.color], startPoint: .topLeading, endPoint: .bottomTrailing))
        }
        .hairlineRing(cornerRadius: radius)
        .contentShape(shape)
        .onHover { hovering = $0 }
        .motionAnimation(BeepbarStyle.Motion.hover(hovering), value: hovering)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func titleBlock(status: ProgressStatus, showsStatus: Bool = true, spacing: CGFloat = 2) -> some View {
        VStack(alignment: .leading, spacing: spacing) {
            Text(model.name)
                .font(BeepbarStyle.font(BeepbarStyle.TypeSize.body, .semibold))
                .foregroundStyle(BeepbarStyle.Tokens.label.color)
                .lineLimit(1)
            HStack(spacing: 8) {
                Text(model.meta)
                    .font(BeepbarStyle.font(BeepbarStyle.TypeSize.caption))
                    .foregroundStyle(BeepbarStyle.Tokens.secondary.color)
                    .lineLimit(1)
                if showsStatus { StatusIndicator(status: status) }
            }
        }
    }
}

// MARK: Rows

/// The prototype's own icons (`Prototipo.dc.html`, drawn from their SVG paths on a 24-unit grid with
/// 1.8 strokes, round caps) for the SF Symbol names the shared controls are given: SF Symbols are
/// heavier and differently shaped than the boards' glyphs, so `IconButton` and `ToolbarButton` draw
/// these when the name is listed and fall back to the symbol otherwise.
nonisolated enum ProtoGlyph {
    private static func dot(_ cx: Double) -> String { "M\(cx + 1.4) 12a1.4 1.4 0 1 1-2.8 0a1.4 1.4 0 1 1 2.8 0z" }
    static func layers(for systemName: String) -> [PanelSVGGlyph.Layer]? {
        func stroke(_ d: String..., width: CGFloat = 1.8) -> [PanelSVGGlyph.Layer] { d.map { .init(d: $0, width: width) } }
        switch systemName {
        case "chevron.left": return stroke("m14.5 6-6 6 6 6", width: 2.2)
        case "chevron.right": return stroke("m9.5 6 6 6-6 6", width: 2.2)
        case "play.fill": return [.init(d: "M8 5.2v13.6a.6.6 0 0 0 .9.5l10.6-6.8a.6.6 0 0 0 0-1L8.9 4.7a.6.6 0 0 0-.9.5z", filled: true)]
        case "bookmark", "bookmark.fill":
            return [.init(d: "M7 3.5h10a1 1 0 0 1 1 1v16l-6-4-6 4v-16a1 1 0 0 1 1-1z", filled: systemName == "bookmark.fill")]
        case "plus": return stroke("M12 5v14M5 12h14", width: 2)
        case "xmark": return stroke("m6.5 6.5 11 11M17.5 6.5l-11 11", width: 2)
        case "eye": return stroke("M2.5 12s3.5-6.5 9.5-6.5S21.5 12 21.5 12 18 18.5 12 18.5 2.5 12 2.5 12z", "M15 12a3 3 0 1 1-6 0a3 3 0 1 1 6 0z")
        case "pencil": return stroke("M15.2 4.8a2 2 0 0 1 2.8 0l1.2 1.2a2 2 0 0 1 0 2.8L8.5 19.5 4 20.5l1-4.5z", "m13.5 6.5 4 4")
        case "trash": return stroke("M4.5 6.5h15", "M9.5 6.5V4.5h5v2", "M6.5 6.5l1 13h9l1-13", "M10.2 10.5v5.5M13.8 10.5v5.5")
        case "ellipsis": return [dot(6), dot(12), dot(18)].map { .init(d: $0, filled: true) }
        case "folder": return stroke("M3.5 7.5a2 2 0 0 1 2-2h3.6l2 2h7.4a2 2 0 0 1 2 2v7a2 2 0 0 1-2 2h-13a2 2 0 0 1-2-2z")
        case "rectangle.3.group":
            return stroke("M5 4.5h4a1.5 1.5 0 0 1 1.5 1.5v12a1.5 1.5 0 0 1-1.5 1.5H5A1.5 1.5 0 0 1 3.5 18V6A1.5 1.5 0 0 1 5 4.5z",
                          "M15 4.5h4A1.5 1.5 0 0 1 20.5 6v3.5A1.5 1.5 0 0 1 19 11h-4a1.5 1.5 0 0 1-1.5-1.5V6A1.5 1.5 0 0 1 15 4.5z",
                          "M15 13.5h4a1.5 1.5 0 0 1 1.5 1.5v3a1.5 1.5 0 0 1-1.5 1.5h-4a1.5 1.5 0 0 1-1.5-1.5v-3A1.5 1.5 0 0 1 15 13.5z")
        case "arrow.triangle.2.circlepath": return stroke("M19.5 12a7.5 7.5 0 0 1-13 5.1", "M4.5 12a7.5 7.5 0 0 1 13-5.1", "M17.8 3.8v3.4h-3.4M6.2 20.2v-3.4h3.4")
        // Settings toolbar tabs (`.tab .ic`, 20 pt): gear, play circle, person and sliders of the prototype.
        case "tab.general":
            return stroke("M12.22 2h-.44a2 2 0 0 0-2 2v.18a2 2 0 0 1-1 1.73l-.43.25a2 2 0 0 1-2 0l-.15-.08a2 2 0 0 0-2.73.73l-.22.38a2 2 0 0 0 .73 2.73l.15.1a2 2 0 0 1 1 1.72v.51a2 2 0 0 1-1 1.74l-.15.09a2 2 0 0 0-.73 2.73l.22.38a2 2 0 0 0 2.73.73l.15-.08a2 2 0 0 1 2 0l.43.25a2 2 0 0 1 1 1.73V20a2 2 0 0 0 2 2h.44a2 2 0 0 0 2-2v-.18a2 2 0 0 1 1-1.73l.43-.25a2 2 0 0 1 2 0l.15.08a2 2 0 0 0 2.73-.73l.22-.39a2 2 0 0 0-.73-2.73l-.15-.08a2 2 0 0 1-1-1.74v-.5a2 2 0 0 1 1-1.74l.15-.09a2 2 0 0 0 .73-2.73l-.22-.38a2 2 0 0 0-2.73-.73l-.15.08a2 2 0 0 1-2 0l-.43-.25a2 2 0 0 1-1-1.73V4a2 2 0 0 0-2-2z",
                          "M15 12a3 3 0 1 1-6 0a3 3 0 1 1 6 0z")
        case "tab.look":
            return stroke("M12 3.5a8.5 8.5 0 1 0 0 17c1.2 0 1.9-.8 1.9-1.8 0-.5-.2-.9-.5-1.3-.3-.4-.5-.8-.5-1.3 0-1 .8-1.8 1.9-1.8H17a3.5 3.5 0 0 0 3.5-3.5C20.5 6.7 16.7 3.5 12 3.5z")
                + [.init(d: "M8.7 11.4a1.1 1.1 0 1 1-2.2 0a1.1 1.1 0 1 1 2.2 0z", filled: true),
                   .init(d: "M11.3 7.4a1.1 1.1 0 1 1-2.2 0a1.1 1.1 0 1 1 2.2 0z", filled: true),
                   .init(d: "M15.9 7.4a1.1 1.1 0 1 1-2.2 0a1.1 1.1 0 1 1 2.2 0z", filled: true)]
        case "tab.lessons":
            return stroke("M20.5 12a8.5 8.5 0 1 1-17 0a8.5 8.5 0 1 1 17 0z") + [.init(d: "M10 8.5v7l5.5-3.5z", filled: true)]
        case "tab.account": return stroke("M15.5 8.5a3.5 3.5 0 1 1-7 0a3.5 3.5 0 1 1 7 0z", "M5 20c1.3-3.4 4-5 7-5s5.7 1.6 7 5")
        // A four-point spark with a small one: the assistant (#985).
        case "tab.agents": return stroke("M10 4c.8 4.2 2.8 6.2 7 7c-4.2.8-6.2 2.8-7 7c-.8-4.2-2.8-6.2-7-7c4.2-.8 6.2-2.8 7-7z", "M18.5 3.5v4M16.5 5.5h4")
        case "tab.advanced": return stroke("M4 7h10M18 7h2M4 17h4M12 17h8", "M18 7a2 2 0 1 1-4 0a2 2 0 1 1 4 0z", "M12 17a2 2 0 1 1-4 0a2 2 0 1 1 4 0z")
        case "stop.fill": return [.init(d: "M9 7h6a2 2 0 0 1 2 2v6a2 2 0 0 1-2 2H9a2 2 0 0 1-2-2V9a2 2 0 0 1 2-2z", filled: true)]
        case "keyboard":
            return [.init(d: "M4.5 6h15a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2h-15a2 2 0 0 1-2-2V8a2 2 0 0 1 2-2z"),
                    .init(d: "M6 9.5h.01M9.5 9.5h.01M13 9.5h.01M16.5 9.5h.01M6 12.5h.01M18 12.5h.01M9.5 12.5h5M8 15.5h8", width: 2)]
        case "magnifyingglass": return stroke("M16.5 10.5a6 6 0 1 1-12 0a6 6 0 1 1 12 0z", "m15 15 5 5")
        case "globe": return stroke("M20.5 12a8.5 8.5 0 1 1-17 0a8.5 8.5 0 1 1 17 0z", "M3.5 12h17M12 3.5c2.4 2.3 3.6 5.1 3.6 8.5s-1.2 6.2-3.6 8.5c-2.4-2.3-3.6-5.1-3.6-8.5s1.2-6.2 3.6-8.5z")
        // Player chrome (`.vctl`): the same SVGs as the prototype; the skip glyphs' «10» is drawn as paths
        // (the mockup sets it as 7 pt bold text, which a path layer cannot carry).
        case "pause.fill":
            return [.init(d: "M7.5 5h2a1 1 0 0 1 1 1v12a1 1 0 0 1-1 1h-2a1 1 0 0 1-1-1V6a1 1 0 0 1 1-1z", filled: true),
                    .init(d: "M14.5 5h2a1 1 0 0 1 1 1v12a1 1 0 0 1-1 1h-2a1 1 0 0 1-1-1V6a1 1 0 0 1 1-1z", filled: true)]
        case "gobackward.10":
            return stroke("M5.5 9.5A7.5 7.5 0 1 1 4.5 13", "M5.5 4.5v5h5") + [.init(d: "m10.4 11.9 1.3-.8v4.9", width: 1.2), .init(d: "M14.7 11a1.2 1.2 0 0 1 1.2 1.2v2.6a1.2 1.2 0 0 1-2.4 0v-2.6a1.2 1.2 0 0 1 1.2-1.2z", width: 1.2)]
        case "goforward.10":
            return stroke("M18.5 9.5A7.5 7.5 0 1 0 19.5 13", "M18.5 4.5v5h-5") + [.init(d: "m9.8 11.9 1.3-.8v4.9", width: 1.2), .init(d: "M14.1 11a1.2 1.2 0 0 1 1.2 1.2v2.6a1.2 1.2 0 0 1-2.4 0v-2.6a1.2 1.2 0 0 1 1.2-1.2z", width: 1.2)]
        case "waveform": return stroke("M4 10v4M8 7v10M12 4v16M16 7v10M20 10v4", width: 2)
        case "arrow.up.left.and.arrow.down.right": return stroke("M4 9V4h5M20 9V4h-5M4 15v5h5M20 15v5h-5")
        case "plus.magnifyingglass": return stroke("M16.5 10.5a6 6 0 1 1-12 0a6 6 0 1 1 12 0z", "m15 15 5 5", "M8 10.5h5M10.5 8v5")
        case "pip":
            return stroke("M5.5 5h13a2 2 0 0 1 2 2v10a2 2 0 0 1-2 2h-13a2 2 0 0 1-2-2V7a2 2 0 0 1 2-2z")
                + [.init(d: "M13 12h4a1 1 0 0 1 1 1v2.5a1 1 0 0 1-1 1h-4a1 1 0 0 1-1-1V13a1 1 0 0 1 1-1z", filled: true)]
        case "link": return stroke("M10 14a4.2 4.2 0 0 0 6 0l3-3a4.2 4.2 0 0 0-6-6l-1 1", "M14 10a4.2 4.2 0 0 0-6 0l-3 3a4.2 4.2 0 0 0 6 6l1-1")
        default: return nil
        }
    }
}

/// A small round icon button inside a row or toolbar (`.icb`): 28 pt, quiet until hovered.
struct IconButton: View {
    let systemImage: String
    let label: String
    var isOn = false
    var role: Role = .normal
    /// The new glyph appears with `swap` (.26 s spring from scale .5, blurred) when `systemImage`
    /// changes: the player's play/pause button.
    var swapsSymbol = false
    /// Degrees the glyph turns while pressed (`.vctl .icb[aria-label^="Indietro di 10"]:active .ic`).
    var pressRotation: Double = 0
    /// The prototype's `.ic` is 16 pt, `.ic.s` (row actions) 14 pt.
    var glyphSize: CGFloat = 16
    let action: () -> Void
    enum Role { case normal, destructive }
    @Environment(\.componentVideoControls) private var video
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            glyph
                .bookmarkDrop(systemImage == "bookmark.fill")
                .id(swapsSymbol ? systemImage : "")
                .transition(swapsSymbol ? .asymmetric(insertion: .modifier(active: SwapPose(active: true), identity: SwapPose(active: false)), removal: .identity) : .identity)
                .motionAnimation(swapsSymbol ? BeepbarStyle.Motion.spring(0.26) : nil, value: systemImage)
                .frame(width: ComponentMetrics.icon.width, height: ComponentMetrics.icon.height)
                .foregroundStyle(foreground)
                .background(background, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(IconPressStyle(scale: ComponentInteraction.iconScale, rotation: pressRotation))
        .componentFocus(ComponentMetrics.icon.radius)
        .onHover { hovering = $0 }
        .motionAnimation(BeepbarStyle.Motion.hover(hovering), value: hovering)
        .help(label)
        .accessibilityLabel(label)
    }

    @ViewBuilder private var glyph: some View {
        if let layers = ProtoGlyph.layers(for: systemImage) {
            PanelSVGGlyph(layers, size: glyphSize)
        } else {
            Image(systemName: systemImage).font(BeepbarStyle.font(BeepbarStyle.TypeSize.body))
        }
    }

    private var foreground: Color {
        if video { return ComponentTokens.white.color }
        if role == .destructive, hovering { return BeepbarStyle.Tokens.badInk.color }
        return (hovering || isOn ? BeepbarStyle.Tokens.label : BeepbarStyle.Tokens.secondary).color
    }

    private var background: Color {
        guard hovering else { return .clear }
        if video { return ComponentTokens.videoIconHover.color }
        return (role == .destructive ? BeepbarStyle.Tokens.badBackground : BeepbarStyle.Tokens.fill2).color
    }
}

/// `swap`: opacity 0, scale .5 and a 2 pt blur at the start.
private struct SwapPose: ViewModifier {
    let active: Bool
    func body(content: Content) -> some View {
        content.opacity(active ? 0 : 1).scaleEffect(active ? 0.5 : 1).blur(radius: active ? 2 : 0)
    }
}

/// Press feedback of `IconButton`: the shared scale (see `ComponentPressStyle`) plus an optional
/// turn of the glyph, quick on press (.08 s) and sprung back on release (.32 s).
private struct IconPressStyle: ButtonStyle {
    var scale: CGFloat
    var rotation: Double
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed && enabled && !reduceMotion
        configuration.label
            .rotationEffect(.degrees(pressed ? rotation : 0))
            .motionAnimation(reduceMotion ? nil : BeepbarStyle.Motion.spring(configuration.isPressed ? 0.1 : 0.35), value: configuration.isPressed)
            .scaleEffect(ComponentInteraction.scale(pressed: configuration.isPressed, enabled: enabled, reduceMotion: reduceMotion, amount: scale))
            .motionAnimation(reduceMotion ? nil : (configuration.isPressed ? BeepbarStyle.Motion.press : BeepbarStyle.Motion.release), value: configuration.isPressed)
    }
}

/// The handoff's `.chk`: 20 pt Reminders-style circle inside a 24 pt target.
///
/// The resting look (off, hover, on, on+hover, in any row state) is a pure function of `isDone` and
/// `hovering`, drawn by implicit animations that always converge on the target: it cannot be left
/// half-drawn (a white tick on no green fill, owner bug of 6 Dec). Only the one-shot extras of a
/// false->true change (`chk-pop` scale, `chk-ring` ripple) run in a keyframe animator, and their
/// resting values draw nothing, so a stalled animator is invisible. The cascade delay staggers a
/// multi-select. No task or timer runs while idle.
struct DoneCheckbox: View {
    let isDone: Bool
    let label: String
    let toggle: () -> Void
    var cascade = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false
    @State private var pulse = 0

    /// `chk-pop`'s scale and `chk-ring`'s progress; at rest 1 and 1 (ring invisible).
    private struct Phase {
        var scale = 1.0
        var ring = 1.0
    }

    var body: some View {
        let calm = reduceMotion
        let hovered = hovering
        let delay = Double(min(cascade, 5)) * 0.045
        // `.chk i::before` scale .3 -> 1 (`chk-fill`, spring .3 s) and `.ic path` draw (`chk-stroke`,
        // .24 s from 110 ms) on; `ease-in` .16 s back off.
        let fillAnimation: Animation? = calm ? nil : .linear(duration: isDone ? 0.3 : 0.16).delay(isDone ? delay : 0)
        let strokeAnimation: Animation? = calm ? nil : .linear(duration: isDone ? 0.24 : 0.12).delay(isDone ? delay + 0.11 : 0)
        Button(action: toggle) {
            Color.clear.frame(width: 20, height: 20)
                .overlay {
                    Circle().strokeBorder((hovered ? BeepbarStyle.Tokens.secondary : BeepbarStyle.Tokens.tertiary).color, lineWidth: 1.25)
                        .opacity(isDone ? 0 : 1)
                    Circle().stroke(BeepbarStyle.Tokens.ok.color.opacity(hovered && !isDone ? 0.1 : 0), lineWidth: 3)
                        .padding(-1.5)
                    Circle()
                        .fill(LinearGradient(stops: [
                            .init(color: BeepbarStyle.Tokens.ok.color.opacity(0.8), location: 0),
                            .init(color: BeepbarStyle.Tokens.ok.color, location: 0.7)
                        ], startPoint: .top, endPoint: .bottom))
                        .overlay(Circle().strokeBorder(.black.opacity(0.1), lineWidth: 0.5))
                        .overlay {
                            Circle().strokeBorder(.white.opacity(0.45), lineWidth: 0.5)
                                .mask(LinearGradient(colors: [.white, .clear], startPoint: .top, endPoint: .bottom))
                        }
                        .shadow(color: BeepbarStyle.Tokens.ok.color.opacity(0.55), radius: 0.75, y: 0.5)
                        .modifier(CheckboxFillPose(progress: isDone ? 1 : 0, entering: isDone, reduceMotion: calm))
                        .animation(fillAnimation, value: isDone)
                    CheckboxStroke(progress: isDone ? 1 : 0, entering: isDone, reduceMotion: calm)
                        .frame(width: 12, height: 12)
                        .animation(strokeAnimation, value: isDone)
                }
                .keyframeAnimator(initialValue: Phase(), trigger: pulse) { view, phase in
                    view.scaleEffect(calm ? 1 : BeepbarStyle.Motion.keyframes(phase.scale, BeepbarStyle.Motion.Frames.checkbox))
                        .overlay {
                            Circle().stroke(BeepbarStyle.Tokens.ok.color, lineWidth: 1.5 - phase.ring)
                                .scaleEffect(1 + BeepbarStyle.Motion.Curve.ease.value(phase.ring) * 0.75)
                                .opacity(calm ? 0 : 0.55 * (1 - BeepbarStyle.Motion.Curve.ease.value(phase.ring)))
                        }
                } keyframes: { _ in
                    KeyframeTrack(\.scale) {
                        LinearKeyframe(0, duration: 0)
                        LinearKeyframe(0, duration: delay)
                        LinearKeyframe(1, duration: 0.42)
                    }
                    KeyframeTrack(\.ring) {
                        LinearKeyframe(0, duration: 0)
                        LinearKeyframe(0, duration: delay + 0.06)
                        LinearKeyframe(1, duration: 0.4)
                    }
                }
                .frame(width: 24, height: 24).contentShape(Circle())
        }
        .buttonStyle(ComponentPressStyle(scale: 0.86))
        .componentFocus(12)
        .onHover { hovering = $0 }
        .motionAnimation(BeepbarStyle.Motion.hover(hovering), value: hovering)
        .onChange(of: isDone) { _, done in if done && !reduceMotion { pulse += 1 } }
        .accessibilityLabel(label)
        .accessibilityValue(isDone ? tr("Fatta", "Done") : tr("Da fare", "To do"))
        .accessibilityAddTraits(.isToggle)
    }
}

/// The course abbreviation chip on a lesson row (`.cab`): course colour at low opacity.
struct CourseAbbreviationBadge: View {
    let text: String
    let hueIndex: Int
    var accessibilityName: String? = nil
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let hue = CoursePalette.hues[hueIndex]
        Text(text)
            .font(BeepbarStyle.font(ComponentMetrics.badge.font, .bold))
            .tracking(ComponentMetrics.badge.font * 0.02)
            .foregroundStyle(hue.badgeInk(for: scheme).color)
            // Whole, never «N…» in a narrow column: the chip grows past its 50 pt minimum
            // instead (`.cab` has no truncation; wave 1 fix, #337).
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, ComponentMetrics.badge.horizontal)
            .frame(minWidth: ComponentMetrics.badge.width, minHeight: ComponentMetrics.badge.height)
            .background(hue.badgeFill(for: scheme).color, in: RoundedRectangle(cornerRadius: ComponentMetrics.badge.radius, style: .continuous))
            .accessibilityLabel(accessibilityName ?? text)
            .accessibilityHidden(accessibilityName == nil)
    }
}

/// What a lesson row shows (`.row`).
struct LessonRowModel: Identifiable, Equatable {
    let id: String
    var title: String
    /// The line under the title (date, kind).
    var subtitle: String
    var courseAbbreviation: String
    var hueIndex: Int
    var isDone = false
    var isNew = false
    /// 0...1 for a lesson started and not finished; nil draws no bar.
    var progress: Double?
    /// The right-hand text (duration).
    var meta: String
    /// The checkbox keeps its place but is hidden while the lesson's saved state is unknown, and
    /// disabled while a save of it is in flight (as the Recordings table's).
    var checkboxVisible = true
    var checkboxEnabled = true
    var courseAccessibilityName: String? = nil
}

extension LessonRowModel {
    /// A retained snapshot keeps its title and place while showing the confirmed checked state.
    /// Progress and «Nuova» cease to apply as soon as the existing owner commits completion.
    func completionVisual(_ completing: Bool) -> Self {
        guard completing else { return self }
        var result = self
        result.isDone = true
        result.progress = nil
        let prefix = tr("Nuova · ", "New · ")
        if result.subtitle.hasPrefix(prefix) { result.subtitle.removeFirst(prefix.count) }
        return result
    }
}

/// A lesson as a 40 pt row: done checkbox, course chip, title and subtitle, optional progress bar,
/// duration, and play / watchlist actions that appear on hover, focus or selection. Structure only:
/// the caller supplies the actions.
struct LessonRow: View {
    let model: LessonRowModel
    var isSelected = false
    var isInWatchlist = false
    var isCompleting = false
    var completionOrder = 0
    var playInRow = false
    var playEnabled = true
    var playLabel: String = LessonRow.playActionLabel
    var play: () -> Void = {}
    var toggleDone: () -> Void = {}
    var toggleWatchlist: () -> Void = {}
    @State private var hovering = false
    /// Which control of the row has keyboard focus: the row's actions show then, as `.row:focus-within`.
    @FocusState private var focused: Control?
    enum Control: Hashable { case done, play, watchlist }
    /// Width of the course chip's slot: the 50 pt chip plus room for a six-letter abbreviation.

    /// Whether the hover actions are visible. Pure so it is tested: they show on hover, when the
    /// row is selected, and whenever any control in the row has keyboard focus. They are never
    /// removed from the view tree, only hidden, so Tab and VoiceOver still reach them.
    nonisolated static func actionsVisible(hovering: Bool, selected: Bool, focusWithin: Bool) -> Bool {
        hovering || selected || focusWithin
    }

    var body: some View {
        let showsActions = Self.actionsVisible(hovering: hovering, selected: isSelected, focusWithin: focused != nil)
        HStack(spacing: ComponentMetrics.row.gap) {
            DoneCheckbox(isDone: model.isDone, label: model.isDone ? tr("Segna come da fare", "Mark as to do") : tr("Segna come fatta", "Mark as done"), toggle: toggleDone, cascade: completionOrder)
                .focused($focused, equals: .done)
                .disabled(!model.checkboxEnabled)
                .opacity(model.checkboxVisible ? 1 : 0)
                .accessibilityHidden(!model.checkboxVisible)
            // A fixed slot (the widest usual chip), so titles start at the same x in every row even
            // when a long abbreviation such as «NMPDE» grows its chip past the 50 pt minimum (#335 bug 21).
            // `.cab` (min 50 pt) followed by the 10 pt gap: a wider chip («NMPDE») pushes its own title, as in the mockup.
            CourseAbbreviationBadge(text: model.courseAbbreviation, hueIndex: model.hueIndex, accessibilityName: model.courseAccessibilityName)
            VStack(alignment: .leading, spacing: 0) {
                Text(model.title)
                    .font(BeepbarStyle.font(BeepbarStyle.TypeSize.body, model.isNew && !model.isDone ? .bold : .medium))
                    .foregroundStyle((model.isDone ? BeepbarStyle.Tokens.secondary : BeepbarStyle.Tokens.label).color)
                    .motionAnimation(BeepbarStyle.Motion.ease, value: model.isDone)  // `.row .ttl2 b { transition: color .25s }`
                    .lineLimit(1)
                    .cssLineHeight(size: BeepbarStyle.TypeSize.body)  // `.row` inherits line-height 1.35: 17.6 pt + 14.9 pt
                    .modifier(LessonStrikeModifier(completing: isCompleting, order: completionOrder))
                Text(model.subtitle)
                    .cssLineHeight(size: BeepbarStyle.TypeSize.caption)
                    .font(BeepbarStyle.font(BeepbarStyle.TypeSize.caption))
                    .foregroundStyle(BeepbarStyle.Tokens.secondary.color)
                    .lineLimit(1)
                    .opacity(isCompleting ? 0.55 : 1)
                    .motionAnimation(BeepbarStyle.Motion.ease(0.3).delay(0.15 + Double(completionOrder) * 0.07), value: isCompleting)
            }
            Spacer(minLength: 0)
            // While the overlaid actions are shown they cover the right edge: the length and the bar
            // step aside instead of showing through the translucent row fill (#335 bug 20).
            Group {
                if let progress = model.progress { LessonProgressBar(fraction: progress, hueIndex: model.hueIndex) }
                Text(model.meta)
                    .font(BeepbarStyle.font(BeepbarStyle.TypeSize.small)).monospacedDigit()
                    .foregroundStyle(BeepbarStyle.Tokens.secondary.color)
                    .lineLimit(1)
            }.opacity(showsActions && !playInRow ? 0 : 1)
            if playInRow {
                HStack(spacing: 2) {
                    playButton
                    watchlistButton
                        .opacity(showsActions ? 1 : 0)
                        .allowsHitTesting(showsActions)
                }
            }
        }
        .padding(.horizontal, ComponentMetrics.row.horizontal)
        .frame(height: ComponentMetrics.row.height)
        .background(rowBackground, in: RoundedRectangle(cornerRadius: BeepbarStyle.Radius.row, style: .continuous))
        .overlay(alignment: .trailing) {
            if !playInRow {
                HStack(spacing: 2) {
                    playButton
                    watchlistButton
                }
                .padding(.leading, 20)
                .padding(.trailing, 6)
                .background(LinearGradient(colors: [.clear, rowBackground], startPoint: .leading, endPoint: UnitPoint(x: 0.4, y: 0.5)))
                .opacity(showsActions ? 1 : 0)
                .motionAnimation(BeepbarStyle.Motion.rowHover, value: showsActions)
                // `.row .acts { translate: 6px 0; transition: opacity .12s, translate .22s var(--ease) }`
                .offset(x: showsActions ? 0 : 6)
                .motionAnimation(BeepbarStyle.Motion.ease(0.22), value: showsActions)
                .allowsHitTesting(showsActions)
            }
        }
        .onHover { hovering = $0 }
        .motionAnimation(BeepbarStyle.Motion.hover(showsActions), value: showsActions)
        .accessibilityElement(children: .contain)
        // The buttons are hidden with opacity 0, which removes them from the VoiceOver tree, and
        // accessibility focus does not drive `focused`. The same actions are therefore exposed on
        // the row itself, always, so VoiceOver users never depend on hover (review of #336, P1-2).
        .accessibilityAction(named: Text(playLabel)) { if playEnabled { play() } }
        .accessibilityAction(named: Text(Self.watchlistActionLabel(isInWatchlist: isInWatchlist))) { toggleWatchlist() }
    }

    private var playButton: some View {
        IconButton(systemImage: "play.fill", label: playLabel, action: play)
            .focused($focused, equals: .play)
            .disabled(!playEnabled)
    }

    private var watchlistButton: some View {
        IconButton(systemImage: isInWatchlist ? "bookmark.fill" : "bookmark",
                   label: Self.watchlistActionLabel(isInWatchlist: isInWatchlist),
                   isOn: isInWatchlist, action: toggleWatchlist)
            .focused($focused, equals: .watchlist)
    }

    nonisolated static var playActionLabel: String { tr("Riproduci", "Play") }
    nonisolated static func watchlistActionLabel(isInWatchlist: Bool) -> String {
        isInWatchlist ? tr("Togli dalla watchlist", "Remove from Watchlist") : tr("Aggiungi alla watchlist", "Add to Watchlist")
    }

    /// CSS focus-within reveals actions only; the row fill still depends on hover/selection.
    private var rowBackground: Color {
        if isSelected { return BeepbarStyle.Tokens.rowSelected.color }
        return hovering ? BeepbarStyle.Tokens.rowHover.color : .clear
    }
}

/// What a file row shows (the Materials list).
struct FileRowModel: Identifiable, Equatable {
    let id: String
    var name: String
    /// "PDF", "ZIP"... drawn on the file glyph.
    var fileExtension: String
    var modified: String
    var size: String
    var isNew = false
    var isFolder = false
    var hueIndex = 0
}

/// A file or folder as a row (`.frow`): glyph, name with a «Nuovo» pill, date and size columns of
/// 84 and 64 pt. Structure only.
struct FileRow: View {
    let model: FileRowModel
    var isSelected = false
    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            glyph
            Text(model.name)
                .font(BeepbarStyle.font(BeepbarStyle.TypeSize.body, model.isNew ? .bold : .medium))
                .foregroundStyle(BeepbarStyle.Tokens.label.color)
                .lineLimit(1)
            if model.isNew { Pill(text: tr("Nuovo", "New"), style: .new) }
            Spacer(minLength: 0)
            Text(model.modified)
                .frame(width: 84, alignment: .trailing)
            Text(model.size)
                .frame(width: 64, alignment: .trailing)
        }
        .font(BeepbarStyle.font(BeepbarStyle.TypeSize.small)).monospacedDigit()
        .foregroundStyle(BeepbarStyle.Tokens.secondary.color)
        .padding(.horizontal, ComponentMetrics.row.horizontal)
        .frame(height: ComponentMetrics.row.height)
        .background(isSelected ? BeepbarStyle.Tokens.rowSelected.color : (hovering ? BeepbarStyle.Tokens.rowHover.color : .clear),
                    in: RoundedRectangle(cornerRadius: BeepbarStyle.Radius.row, style: .continuous))
        .onHover { hovering = $0 }
        .motionAnimation(BeepbarStyle.Motion.hover(hovering), value: hovering)
        .accessibilityElement(children: .combine)
    }

    private var glyph: some View {
        ComponentFileIcon(fileExtension: model.fileExtension, folder: model.isFolder, hueIndex: model.hueIndex)
    }
}

/// The colour behind the extension on a file glyph. Presentation only, so unknown extensions get
/// a neutral grey rather than any state colour.
nonisolated enum FileKindColor {
    static func rgba(for fileExtension: String) -> RGBA {
        switch fileExtension.lowercased() {
        case "pdf": RGBA(hex: 0xc4262e)
        case "ipynb": RGBA(hex: 0xa35200)
        case "zip": RGBA(hex: 0x6b55c0)
        default: RGBA(hex: 0x5b5b66)
        }
    }

    /// The prototype has four extension labels; unsupported document kinds use DOC.
    static func label(for fileExtension: String) -> String {
        switch fileExtension.lowercased() {
        case "pdf": "PDF"
        case "ipynb": "NB"
        case "zip": "ZIP"
        case "md": "MD"
        default: "DOC"
        }
    }

    static func color(for fileExtension: String) -> Color { rgba(for: fileExtension).color }
}

/// A small label (`.pill`): «Nuovo» in blue, neutral for «Aggiornato» and the like, amber for attention.
struct Pill: View {
    enum Style { case new, neutral, warning }
    let text: String
    var style: Style = .neutral
    var compressible = false

    var body: some View {
        Text(text).lineLimit(1)
            .font(BeepbarStyle.font(ComponentMetrics.pill.font, .semibold))
            .foregroundStyle(ink.color)
            .padding(.horizontal, ComponentMetrics.pill.horizontal)
            .frame(height: ComponentMetrics.pill.height)
            .background(background.color, in: RoundedRectangle(cornerRadius: ComponentMetrics.pill.radius))
            .fixedSize(horizontal: !compressible, vertical: true)
    }

    private var ink: ColorToken {
        switch style {
        case .new: BeepbarStyle.Tokens.newInk
        case .neutral: BeepbarStyle.Tokens.secondary
        case .warning: BeepbarStyle.Tokens.warnInk
        }
    }

    private var background: ColorToken {
        switch style {
        case .new: BeepbarStyle.Tokens.newBackground
        case .neutral: BeepbarStyle.Tokens.fill2
        case .warning: BeepbarStyle.Tokens.warnBackground
        }
    }
}

// MARK: Buttons

/// The mockup's `.btn`: a 28 pt pill. `primary` is graphite, `course` takes the course hue,
/// `destructive` shows red text; `ghost` has no fill until hovered.
struct BeepbarButtonStyle: ButtonStyle {
    enum Kind: Equatable { case regular, primary, course(Int), destructive, solidDestructive, ghost }
    var kind: Kind = .regular
    var large = false

    func makeBody(configuration: Configuration) -> some View {
        BeepbarButtonBody(configuration: configuration, kind: kind, large: large)
    }
}

/// The view behind `BeepbarButtonStyle`: a style value cannot keep hover state, a view can.
private struct BeepbarButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let kind: BeepbarButtonStyle.Kind
    let large: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.componentFullWidthButtons) private var fullWidth
    /// Observe the Button's focus, not its non-focusable label, so keyboard focus draws a ring (#336).
    @Environment(\.isFocused) private var buttonFocused
    @State private var hovering = false
    /// `:focus-visible`: the ring follows keyboard focus only (see `KeyboardModality`).
    @State private var keyboardFocused = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let hue: CourseHue? = if case .course(let index) = kind { CoursePalette.hues[index] } else { nil }
        configuration.label
            .font(BeepbarStyle.font(ComponentMetrics.button.font, weight))
            .frame(maxWidth: fullWidth ? .infinity : nil)
            .foregroundStyle(foreground(hue))
            .padding(.horizontal, large ? ComponentMetrics.largeButton.horizontal : ComponentMetrics.button.horizontal)
            .frame(height: large ? ComponentMetrics.largeButton.height : ComponentMetrics.button.height)
            .background(background(hue, pressed: configuration.isPressed), in: Capsule())
            .opacity(!isEnabled ? ComponentInteraction.disabledOpacity : kind == .primary && hovering ? ComponentInteraction.primaryHoverOpacity : 1)
            .scaleEffect(ComponentInteraction.scale(pressed: configuration.isPressed, enabled: isEnabled, reduceMotion: reduceMotion, amount: ComponentInteraction.buttonScale))
            .overlay {
                if buttonFocused && keyboardFocused {
                    RoundedRectangle(cornerRadius: (large ? ComponentMetrics.largeButton.radius : ComponentMetrics.button.radius) + ComponentMetrics.focusInset)
                        .stroke(BeepbarStyle.Tokens.focus.color, lineWidth: ComponentMetrics.focusWidth)
                        .padding(-ComponentMetrics.focusInset).allowsHitTesting(false)
                }
            }
            .contentShape(Capsule())
            .focusEffectDisabled()
            .onHover { hovering = $0 }
            .onAppear { KeyboardModality.shared.start() }
            .onChange(of: buttonFocused) { _, now in keyboardFocused = now && KeyboardModality.shared.isKeyboard }
            .motionAnimation(BeepbarStyle.Motion.hover(hovering), value: hovering)
            .motionAnimation(configuration.isPressed ? BeepbarStyle.Motion.press : BeepbarStyle.Motion.release, value: configuration.isPressed)
    }

    private var weight: Font.Weight {
        switch kind {
        case .primary, .course: .semibold
        default: .medium
        }
    }

    private func foreground(_ hue: CourseHue?) -> Color {
        switch kind {
        case .primary: BeepbarStyle.Tokens.onAccent.color
        case .course: hue!.onSolid(for: scheme).shaded(hovering ? -0.06 : 0).color
        case .destructive: BeepbarStyle.Tokens.badInk.color
        case .solidDestructive: .white
        default: BeepbarStyle.Tokens.label.color
        }
    }

    private func background(_ hue: CourseHue?, pressed: Bool) -> Color {
        switch kind {
        case .primary: BeepbarStyle.Tokens.accent.color
        case .solidDestructive: BeepbarStyle.Tokens.bad.color
        case .course: hue!.solid(for: scheme).shaded(hovering ? -0.06 : 0).color
        case .ghost: hovering ? BeepbarStyle.Tokens.fill.color : .clear
        default: (hovering || pressed ? BeepbarStyle.Tokens.selectionStrong : BeepbarStyle.Tokens.fill2).color
        }
    }
}

/// A toolbar button (`.tbb`): 28 pt tall and at least 28 wide, round-ended, filled on hover and
/// graphite-filled while on. With a title it is a labelled button (`.tbb.lbl`).
struct ToolbarButton: View {
    let systemImage: String
    var title: String?
    let accessibilityLabel: String
    var isOn = false
    /// How the glyph enters when the button appears (`bb-settle`, `bb-pop`), if it does.
    var entrance: Entrance = .none
    /// The glyph's point size and weight; the mockup's 16 pt `.ic` box holds strokes of 1.8
    /// (2.2 for the chevrons, which are drawn smaller and bolder).
    var iconSize: CGFloat = 14
    var iconWeight: Font.Weight = .regular
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    enum Entrance { case none, settle, pop }

    /// The glyph in the mockup's 16 pt `.ic` box.
    @ViewBuilder private var glyph: some View {
        let icon = Group {
            if let layers = ProtoGlyph.layers(for: systemImage) {
                PanelSVGGlyph(layers, size: 16)
            } else {
                Image(systemName: systemImage).font(.system(size: iconSize, weight: iconWeight))
            }
        }
        .frame(width: 16, height: 16)
        switch entrance {
        case .none: icon
        case .settle: icon.modifier(SettleEntranceModifier())
        case .pop: icon.popEntrance(duration: 0.3)
        }
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                glyph
                if let title { Text(title).font(BeepbarStyle.font(BeepbarStyle.TypeSize.body)) }
            }
            .padding(.horizontal, title == nil ? 6 : 10)
            .frame(minWidth: 28, minHeight: 28, maxHeight: 28)
            .foregroundStyle((isEnabled ? BeepbarStyle.Tokens.label : BeepbarStyle.Tokens.tertiary).color)
            .background(isOn ? BeepbarStyle.Tokens.selectionStrong.color : (hovering && isEnabled ? BeepbarStyle.Tokens.fill2.color : .clear), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .motionAnimation(BeepbarStyle.Motion.hover(hovering), value: hovering)
        .help(accessibilityLabel)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

// MARK: Sheet and undo banner

/// The dimming layer behind a sheet (`.scrim`).
struct SheetScrim: View {
    var body: some View { BeepbarStyle.Tokens.scrim.color.ignoresSafeArea() }
}

/// The base of every sheet (`.sheet`): 18 pt radius, 20 pt padding, 14 pt rhythm, a 15 pt bold
/// title, a 12 pt secondary explanation, your content, and right-aligned actions. Background is
/// the menu glass, so the text keeps contrast on any window behind it.
struct SheetBase<Content: View, Actions: View>: View {
    let title: String
    var message: String?
    var width: CGFloat = 420
    @ViewBuilder var content: Content
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(alignment: .leading, spacing: ComponentMetrics.sheet.gap) {
            Text(title)
                .font(BeepbarStyle.font(BeepbarStyle.TypeSize.headline, .bold))
                .foregroundStyle(BeepbarStyle.Tokens.label.color)
                .cssLineHeight(size: BeepbarStyle.TypeSize.headline)
            if let message {
                Text(message)
                    .font(BeepbarStyle.font(BeepbarStyle.TypeSize.small))
                    .foregroundStyle(BeepbarStyle.Tokens.secondary.color)
                    .cssLineHeight(1.45, size: BeepbarStyle.TypeSize.small)
                    .fixedSize(horizontal: false, vertical: true)
            }
            content
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                actions
            }
            .padding(.top, 4)
        }
        .padding(ComponentMetrics.sheet.padding)
        .frame(width: width, alignment: .leading)
        .componentGlass(ComponentMetrics.sheet.radius, menu: true)
        .accessibilityElement(children: .contain)
    }
}

/// The confirmation shown after an action that can be taken back (`.toast`): an icon, a short
/// sentence and an «Annulla» button. 40 pt tall, floating glass.
struct UndoBanner: View {
    enum Icon: String { case done = "checkmark", trash = "trash" }
    let text: String
    var icon: Icon = .done
    var wraps = false
    let undo: () -> Void

    var body: some View {
        ComponentToast { dismiss in
            HStack(spacing: ComponentMetrics.toast.gap) {
                Group {
                    if icon == .done { DrawnCheck(size: 14, color: BeepbarStyle.Tokens.secondary.color) }
                    else { Image(systemName: icon.rawValue).font(.system(size: 12)) }
                }.foregroundStyle(BeepbarStyle.Tokens.secondary.color)
                Text(text)
                    .font(BeepbarStyle.font(ComponentMetrics.toast.font))
                    .foregroundStyle(BeepbarStyle.Tokens.label.color)
                    .lineLimit(wraps ? nil : 1)
                    .accessibilityIdentifier("component-undo-message")
                Button(tr("Annulla", "Undo")) { dismiss(); undo() }
                    .buttonStyle(BeepbarButtonStyle()).fixedSize()
                    .help(tr("Annulla (⌘Z)", "Undo (⌘Z)"))
            }
            .padding(ComponentMetrics.toastPadding)
            .frame(height: wraps ? nil : ComponentMetrics.toast.height)
            .frame(minHeight: ComponentMetrics.toast.height)
            .componentGlass(ComponentMetrics.toast.radius, menu: true)
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.updatesFrequently)
        }
    }
}


private struct CheckboxFillPose: AnimatableModifier {
    nonisolated var progress: Double
    let entering: Bool
    let reduceMotion: Bool
    nonisolated var animatableData: Double { get { progress } set { progress = newValue } }
    func body(content: Content) -> some View {
        let t = entering ? progress : 1 - progress
        let scale = entering ? BeepbarStyle.Motion.Curve.spring.value(t) : 1 - 0.7 * BeepbarStyle.Motion.Curve.easeIn.value(t)
        let opacity = entering ? 0.4 + 0.6 * BeepbarStyle.Motion.Curve.spring.value(t) : 1 - BeepbarStyle.Motion.Curve.easeIn.value(min(1, t * 0.16 / 0.14))
        content.scaleEffect(reduceMotion ? 1 : scale).opacity(reduceMotion ? progress : opacity)
    }
}


private struct CheckboxStroke: View, Animatable {
    nonisolated var progress: Double
    let entering: Bool
    let reduceMotion: Bool
    nonisolated var animatableData: Double { get { progress } set { progress = newValue } }
    var body: some View {
        let t = entering ? progress : 1 - progress
        let p = entering ? BeepbarStyle.Motion.Curve.ease.value(t) : 1 - BeepbarStyle.Motion.Curve.easeIn.value(t)
        CheckmarkShape().trim(from: 0, to: reduceMotion ? progress : max(0, min(1, 1.25 * p - 0.25)))
            .stroke(ComponentTokens.checkInk.color, style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
    }
}
