import BeepbarCore
import SwiftUI

// The three new dispositions of Home's course pane (Settimana, Mosaico, Semestre), drawn from the
// values `HomeLayouts.swift` computes. Nothing here decides what is shown: a layout that looks wrong
// is fixed in the plan (and its tests), not by patching a view.

/// What a layout needs from Home: the plan inputs and the actions of the page.
struct HomeLayoutActions {
    let marks: HomeMarkCoordinator
    let play: (HomeLesson) -> Void
    let signIn: () -> Void
    let open: (HomeTarget) -> Void
}

/// The body of the course pane for `layout` (the header is the pane's).
struct HomeLayoutBody: View {
    let layout: HomeLayout
    let courses: [HomeLayoutCourse]
    let context: HomeLayoutContext
    let actions: HomeLayoutActions

    var body: some View {
        let go = HomeGo.make(courses: courses, context: context)
        switch layout {
        case .colonna: EmptyView()
        case .settimana: HomeWeekView(courses: courses, plan: HomeWeekPlan.make(courses: courses, context: context), go: go, context: context, actions: actions)
        case .mosaico: HomeMosaicView(courses: courses, plan: HomeMosaicPlan.make(courses: courses, go: go, context: context), go: go, context: context, actions: actions)
        case .semestre: HomeSemesterView(courses: courses, plan: HomeSemesterPlan.make(courses: courses, context: context), go: go, context: context, actions: actions)
        }
    }
}

private func hue(_ course: HomeLayoutCourse) -> CourseHue { CoursePalette.hues[min(max(course.link.hueIndex, 0), CoursePalette.hues.count - 1)] }

// MARK: Parti da qui

/// `.hgo`: the course furthest behind and the lesson to start from, or the calm line.
private struct HomeGoStrip: View {
    let go: HomeGo
    let actions: HomeLayoutActions
    let courses: [HomeLayoutCourse]
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 10) {
            switch go {
            case .play(let play):
                let h = CoursePalette.hues[min(play.hueIndex, CoursePalette.hues.count - 1)]
                VStack(alignment: .leading, spacing: 1) {
                    Text(play.eyebrow).font(BeepbarStyle.font(BeepbarStyle.TypeSize.caption, .semibold)).foregroundStyle(h.badgeInk(for: scheme).color)
                    Text(play.title).font(BeepbarStyle.font(BeepbarStyle.TypeSize.body, .semibold)).foregroundStyle(BeepbarStyle.Tokens.label.color).lineLimit(1)
                    Text(play.why).font(BeepbarStyle.font(BeepbarStyle.TypeSize.caption)).foregroundStyle(BeepbarStyle.Tokens.secondary.color).lineLimit(1)
                }
                Spacer(minLength: 0)
                ComponentPlayButton(title: play.button, hueIndex: play.hueIndex, loginRequired: play.polimi) {
                    if play.polimi { actions.signIn() } else { actions.play(play.lesson) }
                }
            case .files(let count):
                Text(count == 1 ? tr("1 file nuovo da aprire", "1 new file to open") : tr("\(count) file nuovi da aprire", "\(count) new files to open"))
                    .font(BeepbarStyle.font(BeepbarStyle.TypeSize.body, .semibold)).foregroundStyle(BeepbarStyle.Tokens.label.color)
                Spacer(minLength: 0)
                ComponentButton(title: tr("Novità", "News"), systemImage: "newspaper") { actions.open(.newsFiles) }
            case .calm(let title, let why):
                Image(systemName: "checkmark.circle.fill").foregroundStyle(BeepbarStyle.Tokens.okInk.color)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(BeepbarStyle.font(BeepbarStyle.TypeSize.body, .semibold)).foregroundStyle(BeepbarStyle.Tokens.label.color)
                    Text(why).font(BeepbarStyle.font(BeepbarStyle.TypeSize.caption)).foregroundStyle(BeepbarStyle.Tokens.secondary.color).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(BeepbarStyle.Tokens.fill.color, in: RoundedRectangle(cornerRadius: ComponentMetrics.card.radius, style: .continuous))
        .hairlineRing(cornerRadius: ComponentMetrics.card.radius)
    }
}

// MARK: Settimana

private struct HomeWeekView: View {
    let courses: [HomeLayoutCourse]
    let plan: HomeWeekPlan
    let go: HomeGo
    let context: HomeLayoutContext
    let actions: HomeLayoutActions
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let byID = Dictionary(uniqueKeysWithValues: courses.map { ($0.id, $0) })
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(plan.weeks.enumerated()), id: \.element.id) { index, week in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(week.isCurrent ? tr("Questa settimana", "This week") : tr("Settimana scorsa", "Last week"))
                            .font(BeepbarStyle.font(BeepbarStyle.TypeSize.small, .semibold)).foregroundStyle(BeepbarStyle.Tokens.secondary.color)
                        HStack(alignment: .top, spacing: 6) {
                            ForEach(week.days) { day in
                                VStack(spacing: 4) {
                                    Text(day.date.formatted(Date.FormatStyle(locale: BeepbarStyle.locale, calendar: context.calendar, timeZone: context.calendar.timeZone).weekday(.abbreviated).day()))
                                        .font(BeepbarStyle.font(BeepbarStyle.TypeSize.caption, day.isToday ? .bold : .regular))
                                        .foregroundStyle(day.isToday ? BeepbarStyle.Tokens.accent.color : BeepbarStyle.Tokens.secondary.color)
                                        .frame(maxWidth: .infinity)
                                    ForEach(day.slots) { slot in
                                        if let course = byID[slot.courseID] { HomeWeekSlotView(slot: slot, course: course, dense: week.isDense, actions: actions) }
                                    }
                                    Spacer(minLength: 0)
                                }.frame(maxWidth: .infinity)
                            }
                        }
                    }.modifier(EntranceModifier(delay: 0.11 + Double(index) * 0.035))
                }
                if !plan.older.segments.isEmpty { older(byID) }
                Spacer(minLength: 0)
                HomeGoStrip(go: go, actions: actions, courses: courses)
            }.padding(12).frame(maxWidth: .infinity, minHeight: 0, alignment: .topLeading)
        }
    }

    /// The backlog further back than last week, one segment per course (`.hold`).
    private func older(_ byID: [Int64: HomeLayoutCourse]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(plan.older.text).font(BeepbarStyle.font(BeepbarStyle.TypeSize.caption)).foregroundStyle(BeepbarStyle.Tokens.secondary.color)
            GeometryReader { proxy in
                let total = max(plan.older.segments.reduce(0) { $0 + $1.hours }, 0.001)
                HStack(spacing: 2) {
                    ForEach(plan.older.segments) { segment in
                        if let course = byID[segment.courseID] {
                            Capsule().fill(hue(course).solid(for: scheme).color)
                                .frame(width: max(4, proxy.size.width * segment.hours / total - 2))
                        }
                    }
                }
            }.frame(height: 6)
        }
    }
}

private struct HomeWeekSlotView: View {
    let slot: HomeWeekSlot
    let course: HomeLayoutCourse
    let dense: Bool
    let actions: HomeLayoutActions
    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false

    var body: some View {
        let h = hue(course)
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        let dashed = slot.kind == .wait || slot.kind == .today || slot.kind == .next
        let faded = slot.kind == .done || slot.kind == .past
        Button {
            if let lesson = slot.lesson { actions.play(lesson) } else { actions.open(.course(course.id)) }
        } label: {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 3) {
                    Text(course.link.abbreviation).font(BeepbarStyle.font(BeepbarStyle.TypeSize.caption, .bold)).foregroundStyle(h.badgeInk(for: scheme).color)
                    if slot.isNew { Circle().fill(BeepbarStyle.Tokens.new.color).frame(width: 5, height: 5) }
                    Spacer(minLength: 0)
                    if slot.kind == .done { Image(systemName: "checkmark").font(.system(size: 8, weight: .bold)).foregroundStyle(BeepbarStyle.Tokens.okInk.color) }
                }
                if !slot.line.isEmpty {
                    Text(slot.line).font(BeepbarStyle.font(BeepbarStyle.TypeSize.micro)).foregroundStyle(BeepbarStyle.Tokens.secondary.color).lineLimit(1)
                }
                if slot.kind == .part, let f = slot.lesson?.fraction {
                    GeometryReader { p in Capsule().fill(h.solid(for: scheme).color).frame(width: p.size.width * f) }.frame(height: 2)
                }
            }
            .padding(.horizontal, dense ? 5 : 7).padding(.vertical, dense ? 3 : 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(shape.fill(h.badgeFill(for: scheme).color.opacity(slot.kind == .next || slot.kind == .past ? 0.4 : 1)))
            .overlay { if dashed { shape.strokeBorder(h.solid(for: scheme).color.opacity(0.45), style: StrokeStyle(lineWidth: 1, dash: [3, 2])) } }
            .opacity(faded ? 0.6 : 1)
            .scaleEffect(hovering ? 1.02 : 1)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .motionAnimation(BeepbarStyle.Motion.hover(hovering), value: hovering)
        .accessibilityLabel("\(course.link.name) \(slot.line)")
    }
}

// MARK: Mosaico

private struct HomeMosaicView: View {
    let courses: [HomeLayoutCourse]
    let plan: HomeMosaicPlan
    let go: HomeGo
    let context: HomeLayoutContext
    let actions: HomeLayoutActions
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let byID = Dictionary(uniqueKeysWithValues: courses.map { ($0.id, $0) })
        // `.hmtot` (big number + caption), `.hmbox` (tiles, margin 0 9), `.hmft` (pari chips + today line).
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .bottom, spacing: 12) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    if plan.allCaughtUp {
                        Text(plan.bigNumber).font(.system(size: 34, weight: .bold)).kerning(-0.85).foregroundStyle(BeepbarStyle.Tokens.okInk.color)
                    } else {
                        Text(plan.bigNumber).font(.system(size: 46, weight: .bold)).kerning(-1.6).monospacedDigit().foregroundStyle(BeepbarStyle.Tokens.label.color)
                            .frame(height: 42, alignment: .bottom)
                    }
                    if !plan.bigUnit.isEmpty { Text(plan.bigUnit).font(.system(size: 18, weight: .semibold)).foregroundStyle(BeepbarStyle.Tokens.secondary.color) }
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(plan.caption).font(.system(size: 13, weight: .semibold)).foregroundStyle(BeepbarStyle.Tokens.label.color)
                    if !plan.caption2.isEmpty { Text(plan.caption2).font(.system(size: 11.5)).foregroundStyle(BeepbarStyle.Tokens.secondary.color) }
                }.padding(.bottom, 2).lineLimit(1)
                Spacer(minLength: 0)
            }.padding(.horizontal, 16).padding(.bottom, 10)
            GeometryReader { proxy in
                ZStack(alignment: .topLeading) {
                    ForEach(plan.tiles) { tile in
                        if let course = byID[tile.courseID] {
                            HomeMosaicTileView(tile: tile, course: course, allCaughtUp: plan.allCaughtUp, recordingsOff: context.recordingsOff, context: context, actions: actions)
                                .frame(width: max(0, tile.frame.w * proxy.size.width - 6), height: max(0, tile.frame.h * proxy.size.height - 6))
                                .offset(x: tile.frame.x * proxy.size.width + 3, y: tile.frame.y * proxy.size.height + 3)
                        }
                    }
                }
                // `.tile { transition: … .5s ease }`: tiles glide to their new place when hours change.
                .motionAnimation(BeepbarStyle.Motion.ease(0.5), value: plan.tiles.map(\.frame))
            }.padding(.horizontal, 9)
            VStack(alignment: .leading, spacing: 9) {
                if !plan.caughtUp.isEmpty {
                    HStack(spacing: 6) {
                        Text(tr("In pari", "Caught up")).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(BeepbarStyle.Tokens.secondary.color).padding(.trailing, 2)
                        ForEach(plan.caughtUp, id: \.self) { id in
                            if let course = byID[id] {
                                HStack(spacing: 6) {
                                    RoundedRectangle(cornerRadius: 6, style: .continuous).fill(hue(course).solid(for: scheme).color).frame(width: 20, height: 20)
                                        .overlay { RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(.black.opacity(0.16), lineWidth: 0.5) }
                                    Text(course.link.abbreviation).font(.system(size: 12, weight: .semibold))
                                    Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(BeepbarStyle.Tokens.ok.color)
                                }.padding(.leading, 4).padding(.trailing, 9).frame(height: 28)
                                    .background(BeepbarStyle.Tokens.fill2.color, in: Capsule())
                            }
                        }
                        Spacer(minLength: 0)
                    }
                }
                HStack(spacing: 8) {
                    Text(plan.today.today).fontWeight(.semibold).foregroundStyle(BeepbarStyle.Tokens.label.color).fixedSize()
                    if !plan.today.next.isEmpty { Text("· " + plan.today.next).lineLimit(1) }
                    Spacer(minLength: 0)
                }.font(.system(size: 11.5)).foregroundStyle(BeepbarStyle.Tokens.secondary.color).lineLimit(1)
            }.padding(EdgeInsets(top: 10, leading: 14, bottom: 13, trailing: 14))
        }
    }
}

/// `.hmt`: a treemap tile (`.hmo` cover with the `::after` scrim, `.hmin` content). Sizes follow the
/// prototype's `xl/lg/md/sm` classes; the cover is the course colour gradient (artwork is not exported).
private struct HomeMosaicTileView: View {
    let tile: HomeMosaicTile
    let course: HomeLayoutCourse
    let allCaughtUp: Bool
    let recordingsOff: Bool
    let context: HomeLayoutContext
    let actions: HomeLayoutActions
    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false
    @State private var pressed = false

    private var xl: Bool { tile.size == .xl }
    private var md: Bool { tile.size == .md }
    private var sm: Bool { tile.size == .sm }
    private var compact: Bool { md || sm }

    var body: some View {
        let h = hue(course)
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        // The covers do not change in dark: the mockup draws the same artwork under the same scrim.
        let base = h.solid(for: .light)
        ZStack {
            shape.fill(LinearGradient(colors: [base.color, base.shaded(0.1).color], startPoint: .top, endPoint: .bottom))
                .scaleEffect(hovering ? 1.05 : 1)
            // `.hmo::after`: 34 % dark at the top, clear by 36 %, 78 % at the bottom.
            shape.fill(LinearGradient(stops: [.init(color: .black.opacity(0.34), location: 0), .init(color: .clear, location: 0.36), .init(color: .black.opacity(0.78), location: 1)], startPoint: .top, endPoint: .bottom))
            shape.strokeBorder(.black.opacity(0.14), lineWidth: 0.5)
            content
        }
        .clipShape(shape)
        .contentShape(shape)
        .scaleEffect(pressed ? 0.97 : 1)
        .onTapGesture { actions.open(.course(course.id)) }
        .onLongPressGesture(minimumDuration: 100, maximumDistance: .infinity, pressing: { pressed = $0 }, perform: {})
        .onHover { hovering = $0 }
        .motionAnimation(hovering ? Animation.easeOut(duration: 0.6) : Animation.easeOut(duration: 0.6), value: hovering)
        .motionAnimation(pressed ? BeepbarStyle.Motion.press : BeepbarStyle.Motion.release, value: pressed)
    }

    private var pad: CGFloat { compact ? 9 : 11 }

    private var content: some View {
        let hrsSize: CGFloat = xl ? 46 : tile.size == .lg ? 34 : md ? 23 : sm ? 19 : 26
        let nameSize: CGFloat = xl ? 19 : md ? 13 : sm ? 12.5 : 14
        let playSize: CGFloat = xl ? 48 : md ? 34 : sm ? 30 : 40
        let playBottom: CGFloat = xl ? 26 : compact ? 18 : 21
        let hot = tile.hot
        return ZStack(alignment: .topLeading) {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Spacer(minLength: 0)
                    if allCaughtUp {
                        Image(systemName: "checkmark").font(.system(size: 13, weight: .bold)).foregroundStyle(Color(red: 0.435, green: 0.89, blue: 0.69))
                            .frame(width: 26, height: 26).background(Color(red: 14 / 255, green: 18 / 255, blue: 34 / 255).opacity(0.5), in: Circle())
                    } else if hovering, !sm, let target = course.card.markTarget, target.canEdit, course.card.toWatch > 0 {
                        ComponentMarkButton { actions.marks.mark(target) }.transition(.opacity)
                    }
                }.frame(minHeight: 26)
                Spacer(minLength: 0)
                VStack(alignment: .leading, spacing: 1) {
                    if hot {
                        Text(tr("Parti da qui", "Start here").uppercased()).font(BeepbarStyle.font(10.5, .bold)).tracking(0.74).opacity(0.82).padding(.bottom, 2)
                    }
                    Text(tile.fullName ? HomeFormat.courseTitle(course.link) : course.link.abbreviation)
                        .font(BeepbarStyle.font(nameSize, .semibold)).lineLimit(1).padding(.trailing, xl ? 52 : 44)
                    if !allCaughtUp {
                        HStack(alignment: .firstTextBaseline, spacing: 5) {
                            Text(recordingsOff ? "\(course.files)" : "\(course.hours) h").font(.system(size: hrsSize, weight: .bold)).kerning(-0.02 * hrsSize).monospacedDigit()
                            if xl || recordingsOff && !compact {
                                Text(recordingsOff ? (course.files == 1 ? tr("file nuovo", "new file") : tr("file nuovi", "new files")) : tr("da guardare", "to watch"))
                                    .font(BeepbarStyle.font(xl ? 13 : 11.5, .medium)).opacity(0.82)
                            }
                        }
                    }
                    if !recordingsOff {
                        HStack(spacing: 9) {
                            HStack(spacing: 5) {
                                StatusDot(token: course.card.status.dot)
                                Text(course.card.status.word).font(.system(size: compact ? 10.5 : xl ? 12 : 11, weight: .semibold)).lineLimit(1)
                            }.fixedSize().opacity(0.92)
                            if xl, !allCaughtUp, course.card.toWatch > 0 {
                                Text(course.card.toWatch == 1 ? tr("1 lezione", "1 lesson") : tr("\(course.card.toWatch) lezioni", "\(course.card.toWatch) lessons"))
                                    .font(.system(size: 12, weight: .medium)).opacity(0.86)
                            }
                        }
                    }
                }.shadow(color: .black.opacity(0.4), radius: 4, y: 1)
            }
            .padding(pad)
            if !sm, course.card.newLessons > 0 {
                Text(tr("\(course.card.newLessons) nuova", "\(course.card.newLessons) new")).font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 9).frame(height: 20).background(BeepbarStyle.Tokens.new.color, in: Capsule()).padding(pad)
            } else if sm, course.card.newLessons > 0 {
                Text(tr("\(course.card.newLessons) nuova", "\(course.card.newLessons) new")).font(.system(size: 10, weight: .semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 7).frame(height: 18).background(BeepbarStyle.Tokens.new.color, in: Capsule()).padding(9)
            }
            if let next = course.card.next, course.isLive {
                Button {
                    if course.card.needsPlaySignIn { actions.signIn() } else { actions.play(next) }
                } label: {
                    Image(systemName: "play.fill").font(.system(size: sm ? 12 : 15)).foregroundStyle(Color(red: 10 / 255, green: 22 / 255, blue: 48 / 255))
                        .offset(x: 1.5)
                        .frame(width: playSize, height: playSize).background(Color.white.opacity(0.94), in: Circle())
                        .shadow(color: .black.opacity(0.45), radius: 7, y: 4)
                }.buttonStyle(.plain).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing).padding(.trailing, pad).padding(.bottom, pad + playBottom)
                    .accessibilityLabel(tr("Riprendi \(next.title)", "Resume \(next.title)"))
            }
        }.foregroundStyle(.white)
    }
}

// MARK: Semestre

private struct HomeSemesterView: View {
    let courses: [HomeLayoutCourse]
    let plan: HomeSemesterPlan
    let go: HomeGo
    let context: HomeLayoutContext
    let actions: HomeLayoutActions
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let byID = Dictionary(uniqueKeysWithValues: courses.map { ($0.id, $0) })
        VStack(alignment: .leading, spacing: 8) {
            Text(plan.subtitle).font(BeepbarStyle.font(BeepbarStyle.TypeSize.caption)).foregroundStyle(BeepbarStyle.Tokens.secondary.color)
            GeometryReader { proxy in
                ZStack(alignment: .bottomLeading) {
                    ForEach(plan.gridHours, id: \.self) { hours in
                        Rectangle().fill(BeepbarStyle.Tokens.hair.color).frame(height: 0.5)
                            .offset(y: -proxy.size.height * Double(hours) / Double(plan.maxHours))
                    }
                    HStack(alignment: .bottom, spacing: 4) {
                        ForEach(Array(plan.columns.enumerated()), id: \.element.id) { index, column in
                            VStack(spacing: 1) {
                                Spacer(minLength: 0)
                                ForEach(column.segments.reversed()) { segment in
                                    if let course = byID[segment.courseID] {
                                        HomeSemesterSegmentView(segment: segment, color: hue(course).solid(for: scheme).color)
                                            .frame(height: max(3, proxy.size.height * segment.share - 1))
                                    }
                                }
                            }.frame(maxWidth: .infinity)
                                .modifier(EntranceModifier(delay: 0.11 + Double(min(index, 8)) * 0.02, duration: 0.34))
                        }
                    }
                }
            }
            HStack(spacing: 4) {
                ForEach(Array(plan.columns.enumerated()), id: \.element.id) { index, _ in
                    Text(plan.months.first { $0.column == index }?.label ?? "").font(BeepbarStyle.font(BeepbarStyle.TypeSize.micro))
                        .foregroundStyle(BeepbarStyle.Tokens.tertiary.color).frame(maxWidth: .infinity, alignment: .leading).lineLimit(1).fixedSize()
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            HStack(spacing: 12) {
                key(tr("visto", "watched"), filled: true); key(tr("da guardare", "to watch"), filled: false); key(tr("in arrivo", "coming"), dashed: true)
            }
            FlowChips(courses: courses)
            HomeGoStrip(go: go, actions: actions, courses: courses)
        }.padding(12)
    }

    private func key(_ text: String, filled: Bool = false, dashed: Bool = false) -> some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 2).fill(filled ? BeepbarStyle.Tokens.secondary.color.opacity(0.6) : .clear)
                .overlay { RoundedRectangle(cornerRadius: 2).strokeBorder(BeepbarStyle.Tokens.secondary.color, style: StrokeStyle(lineWidth: 1, dash: dashed ? [2, 2] : [])) }.frame(width: 10, height: 8)
            Text(text).font(BeepbarStyle.font(BeepbarStyle.TypeSize.caption)).foregroundStyle(BeepbarStyle.Tokens.secondary.color)
        }
    }
}

private struct HomeSemesterSegmentView: View {
    let segment: HomeSemesterSegment
    let color: Color
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 2, style: .continuous)
        switch segment.state {
        case .done: shape.fill(color.opacity(0.45))
        case .part: shape.fill(color.opacity(0.15)).overlay(alignment: .bottom) { GeometryReader { p in shape.fill(color.opacity(0.45)).frame(height: p.size.height * segment.progress).frame(maxHeight: .infinity, alignment: .bottom) } }
        case .todo: shape.fill(color).overlay { if segment.isNew { shape.strokeBorder(BeepbarStyle.Tokens.new.color, lineWidth: 1.5) } }
        case .wait, .future: shape.strokeBorder(color.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
        case .none: shape.fill(color.opacity(0.25))
        }
    }
}

/// The course chips under the chart (`.hchips`): abbreviation and about the hours left.
private struct FlowChips: View {
    let courses: [HomeLayoutCourse]
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        HStack(spacing: 6) {
            ForEach(courses) { course in
                let h = hue(course)
                HStack(spacing: 4) {
                    Circle().fill(h.solid(for: scheme).color).frame(width: 6, height: 6)
                    Text(course.link.abbreviation + (course.isLive ? " ~\(course.hours)h" : "")).font(BeepbarStyle.font(BeepbarStyle.TypeSize.caption, .semibold))
                        .foregroundStyle(h.badgeInk(for: scheme).color)
                }.padding(.horizontal, 7).padding(.vertical, 3).background(h.badgeFill(for: scheme).color, in: Capsule())
            }
            Spacer(minLength: 0)
        }
    }
}
