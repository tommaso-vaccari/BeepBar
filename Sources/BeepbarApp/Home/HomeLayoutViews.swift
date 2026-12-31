import BeepbarCore
import SwiftUI

// The three new dispositions of Home's course pane (Settimana, Mosaico, Semestre), drawn from the
// values `HomeLayouts.swift` computes. Nothing here decides what is shown: a layout that looks wrong
// is fixed in the plan (and its tests), not by patching a view.

/// What a layout needs from Home: the plan inputs and the actions of the page.
struct HomeLayoutActions {
    let marks: HomeMarkCoordinator
    let play: (HomeLesson) -> Void
    /// The pointer rests on or leaves a lesson's Play surface (`HomeSource.hint`).
    var hint: (HomeLesson, Bool) -> Void = { _, _ in }
    let signIn: () -> Void
    let policy: HomePlayPolicy
    let open: (HomeTarget) -> Void
}

extension HomePlayPolicy {
    /// A Semester segment that could do nothing: it holds a lesson to play and playing is
    /// unavailable. Without a lesson, or with recordings off, it opens its course.
    func leavesSegmentInert(hasLesson: Bool, recordingsOff: Bool) -> Bool {
        self == .disabled && hasLesson && !recordingsOff
    }
}

/// Home's four-way version of the menu panel's layout switch.
struct HomeLayoutPicker: View {
    @Binding var selection: HomeLayout

    var body: some View {
        ComponentViewToggle(items: HomeLayout.allCases.map { layout in
            .init(id: layout, title: layout.title, glyph: glyph(layout))
        }, selection: $selection, dimensions: ComponentMetrics.homeLayoutToggle, showsHelp: true,
                            collapsesUntilHover: true)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(tr("Disposizione dei corsi", "Course layout"))
    }

    private func glyph(_ layout: HomeLayout) -> PanelSVGGlyph {
        let size: CGFloat = 16
        switch layout {
        case .colonna:
            return PanelSVGGlyph("M5 4.5h14a1 1 0 0 1 1 1v5H4v-5a1 1 0 0 1 1-1zM4 14h16v4.5a1 1 0 0 1-1 1H5a1 1 0 0 1-1-1z", size: size)
        case .settimana:
            return PanelSVGGlyph("M5 6h14a1.5 1.5 0 0 1 1.5 1.5v11A1.5 1.5 0 0 1 19 20H5a1.5 1.5 0 0 1-1.5-1.5v-11A1.5 1.5 0 0 1 5 6zM8 3.5V8M16 3.5V8M4 10.5h16M9.5 10.5V20M14.5 10.5V20", size: size)
        case .mosaico:
            return PanelSVGGlyph("M5 4h7a1 1 0 0 1 1 1v14a1 1 0 0 1-1 1H5a1 1 0 0 1-1-1V5a1 1 0 0 1 1-1zM16 4h3a1 1 0 0 1 1 1v5a1 1 0 0 1-1 1h-3zM16 14h3a1 1 0 0 1 1 1v4a1 1 0 0 1-1 1h-3z", size: size)
        case .semestre:
            return PanelSVGGlyph("M4 20h16M6 17v-6h3v6zM11 17V4h3v13zM16 17V8h3v9z", size: size)
        }
    }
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

/// `.hgow > .hgo`: «Parti da qui», pinned under the pane's scrolling content (12 pt side and bottom
/// padding): a 16 pt card tinted by the course colour, its 44 pt cover, eyebrow, title, reason and the
/// action (label then a 36 pt accent disc). The calm and files variants have no tint.
struct HomeGoStrip: View {
    let go: HomeGo
    let actions: HomeLayoutActions
    let courses: [HomeLayoutCourse]
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false
    @State private var pressed = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        Group {
            switch go {
            case .play(let play):
                let h = CoursePalette.hues[min(play.hueIndex, CoursePalette.hues.count - 1)]
                let tint = h.badgeFill(for: scheme).color
                row(cover: AnyView(CourseGeneratedArt(seed: CourseGeneratedArt.seed(courseID: play.courseID, abbreviation: play.abbreviation), hue: h)
                        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .overlay { RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(.black.opacity(0.14), lineWidth: 0.5) }),
                    eyebrow: play.eyebrow, title: play.title, why: play.why, label: nil, trailing: AnyView(disc(login: play.polimi))) {
                    if play.polimi { actions.signIn() } else { actions.play(play.lesson) }
                }
                .disabled(actions.policy == .disabled)
                .accessibilityHint(actions.policy == .signIn ? actions.policy.label : "")
                .background(shape.fill(LinearGradient(colors: [tint.opacity(0.55), tint.opacity(0.18)], startPoint: .topLeading, endPoint: .bottomTrailing)))
            case .files(let count):
                row(cover: AnyView(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(BeepbarStyle.Tokens.fill2.color)
                        .overlay { Image(systemName: "doc").font(.system(size: 18)).foregroundStyle(BeepbarStyle.Tokens.secondary.color) }),
                    eyebrow: count == 1 ? tr("1 file nuovo da aprire", "1 new file to open") : tr("\(count) file nuovi da aprire", "\(count) new files to open"),
                    title: nil, why: nil, label: tr("Novità", "News"), trailing: nil) { actions.open(.newsFiles) }
            case .pending(let title):
                row(cover: AnyView(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(BeepbarStyle.Tokens.fill2.color)
                        .overlay { Image(systemName: "clock").font(.system(size: 18)).foregroundStyle(BeepbarStyle.Tokens.secondary.color) }),
                    eyebrow: title, title: nil, why: nil, label: nil, trailing: nil, action: nil)
            case .calm(let title, let why):
                row(cover: AnyView(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(BeepbarStyle.Tokens.okBackground.color)
                        .overlay { Image(systemName: "checkmark").font(.system(size: 18, weight: .bold)).foregroundStyle(BeepbarStyle.Tokens.okInk.color) }),
                    eyebrow: title, title: nil, why: why, label: nil, trailing: nil, action: nil)
            }
        }
        .background(shape.fill(hovering ? BeepbarStyle.Tokens.fill2.color : BeepbarStyle.Tokens.fill.color))
        .motionAnimation(BeepbarStyle.Motion.Curve.css.animation(0.2), value: hovering)
        .clipShape(shape)
        .hairlineRing(cornerRadius: 16)
        .scaleEffect(pressed && !reduceMotion ? 0.98 : 1)
        .onHover {
            hovering = $0
            if case .play(let play) = go, !play.polimi, actions.policy != .disabled { actions.hint(play.lesson, $0) }
        }
        .motionAnimation(pressed ? BeepbarStyle.Motion.press : BeepbarStyle.Motion.release, value: pressed)
        .pageEntrance()
        .padding(.horizontal, 12).padding(.bottom, 12)
    }

    private func disc(login: Bool) -> some View {
        Group {
            if login { Image(systemName: "person").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color(red: 42 / 255, green: 26 / 255, blue: 0)) }
            else { Image(systemName: "play.fill").font(.system(size: 14)).foregroundStyle(BeepbarStyle.Tokens.onAccent.color).offset(x: 1.5) }
        }.frame(width: 36, height: 36)
            .background(login ? BeepbarStyle.Tokens.warn.color : BeepbarStyle.Tokens.accent.color, in: Circle())
            .shadow(color: Color(red: 10 / 255, green: 25 / 255, blue: 80 / 255).opacity(0.45), radius: 5, y: 3)
            .scaleEffect(hovering && !reduceMotion ? 1.08 : 1)
            .motionAnimation(BeepbarStyle.Motion.springSoft(0.3), value: hovering)
    }

    /// `.hgm`: min 62 pt, gap 11, padding 9 10 9 9.
    @ViewBuilder private func row(cover: AnyView, eyebrow: String, title: String?, why: String?, label: String?, trailing: AnyView?, action: (() -> Void)?) -> some View {
        let content = HStack(spacing: 11) {
            cover.frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 1) {
                Text(eyebrow).font(.system(size: 11, weight: .semibold)).foregroundStyle(BeepbarStyle.Tokens.secondary.color).lineLimit(1)
                if let title { Text(title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(BeepbarStyle.Tokens.label.color).lineLimit(1) }
                if let why { Text(why).font(.system(size: 11)).foregroundStyle(BeepbarStyle.Tokens.secondary.color).lineLimit(1) }
            }.frame(maxWidth: .infinity, alignment: .leading)
            if let label { Text(label).font(.system(size: 12, weight: .semibold)).foregroundStyle(BeepbarStyle.Tokens.newInk.color) }
            else if trailing != nil, case .play(let play) = go { Text(play.button).font(.system(size: 12, weight: .semibold)).foregroundStyle(BeepbarStyle.Tokens.secondary.color) }
            if let trailing { trailing }
        }.padding(EdgeInsets(top: 9, leading: 9, bottom: 9, trailing: 10)).frame(minHeight: 62).contentShape(Rectangle())
        if let action {
            Button(action: action) { content }.buttonStyle(HomeLayoutPressTracking(pressed: $pressed))
        } else { content }
    }
}

// MARK: Settimana

/// `.hwp`: the weeks (`.hwbody`, scrolls only when it must) and «Parti da qui» pinned below (`.hgow`).
/// The current week's grid takes the room left (`.hwk.cur{flex:1}`), its slots between 68 and 128 pt.
private struct HomeWeekView: View {
    let courses: [HomeLayoutCourse]
    let plan: HomeWeekPlan
    let go: HomeGo
    let context: HomeLayoutContext
    let actions: HomeLayoutActions
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let byID = Dictionary(uniqueKeysWithValues: courses.map { ($0.id, $0) })
        VStack(spacing: 0) {
            // Fits: the current week stretches. Does not (7 courses): the body scrolls at natural size.
            ViewThatFits(in: .vertical) {
                weeks(byID, flexible: true)
                ScrollView { weeks(byID, flexible: false) }.scrollIndicators(.automatic)
            }
            HomeGoStrip(go: go, actions: actions, courses: courses)
        }
    }

    private func weeks(_ byID: [Int64: HomeLayoutCourse], flexible: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(plan.weeks) { week in
                VStack(alignment: .leading, spacing: 6) {
                    if !week.isCurrent {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(tr("Settimana scorsa", "Last week")).font(.system(size: 12, weight: .semibold))
                            Text(range(week.monday)).font(.system(size: 11.5)).foregroundStyle(BeepbarStyle.Tokens.secondary.color)
                        }.padding(.horizontal, 4)
                    }
                    HStack(alignment: .top, spacing: 6) {
                        ForEach(week.days) { day in HomeWeekDayView(day: day, week: week, byID: byID, context: context, actions: actions) }
                    }
                    .frame(maxHeight: week.isCurrent && flexible ? .infinity : nil)
                }.frame(maxHeight: week.isCurrent && flexible ? .infinity : nil, alignment: .top)

            }
            if !plan.older.segments.isEmpty { older(byID) }
        }.padding(EdgeInsets(top: 2, leading: 12, bottom: 12, trailing: 12))
    }

    private func range(_ monday: Date) -> String {
        HomeLayoutMath.weekRange(monday: monday, calendar: context.calendar)
    }

    /// `.hwo`: the backlog further back than last week, one segment per course (8 pt bar, 3 pt gaps).
    private func older(_ byID: [Int64: HomeLayoutCourse]) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(plan.older.text).font(.system(size: 12, weight: .semibold))
                Spacer(minLength: 8)
                Text(tr("le trovi a destra", "you'll find them on the right")).font(.system(size: 11)).foregroundStyle(BeepbarStyle.Tokens.secondary.color)
            }
            GeometryReader { proxy in
                let total = max(plan.older.segments.reduce(0) { $0 + max($1.hours, 0.3) }, 0.001)
                let usable = proxy.size.width - 3 * Double(max(plan.older.segments.count - 1, 0))
                HStack(spacing: 3) {
                    ForEach(plan.older.segments) { segment in
                        if let course = byID[segment.courseID] {
                            Button { actions.open(.course(course.id)) } label: {
                                RoundedRectangle(cornerRadius: 4, style: .continuous).fill(hue(course).solid(for: scheme).color)
                            }.buttonStyle(HomeLayoutBrightnessStyle()).frame(width: max(6, usable * max(segment.hours, 0.3) / total))
                        }
                    }
                }
            }.frame(height: 8)
        }.padding(EdgeInsets(top: 2, leading: 4, bottom: 0, trailing: 4))
    }
}

/// `.hwd`: one weekday column, 15 pt radius, 6/5 padding; today's is tinted and ringed.
private struct HomeWeekDayView: View {
    let day: HomeWeekDay
    let week: HomeWeek
    let byID: [Int64: HomeLayoutCourse]
    let context: HomeLayoutContext
    let actions: HomeLayoutActions

    var body: some View {
        let prev = !week.isCurrent
        let weekday = day.date.formatted(Date.FormatStyle(locale: BeepbarStyle.locale, calendar: context.calendar, timeZone: context.calendar.timeZone).weekday(.abbreviated))
            .replacingOccurrences(of: ".", with: "").uppercased()
        let shape = RoundedRectangle(cornerRadius: 15, style: .continuous)
        VStack(spacing: prev ? 4 : 6) {
            HStack(spacing: 5) {
                Text(weekday).font(.system(size: 11, weight: .semibold)).tracking(0.44)
                    .foregroundStyle(day.isToday ? BeepbarStyle.Tokens.label.color : BeepbarStyle.Tokens.secondary.color)
                Text("\(context.calendar.component(.day, from: day.date))").font(.system(size: 13, weight: .semibold)).monospacedDigit()
                    .foregroundStyle(day.isToday ? BeepbarStyle.Tokens.onAccent.color : BeepbarStyle.Tokens.label.color)
                    .padding(.horizontal, 3).frame(minWidth: 22, minHeight: 22)
                    .background(day.isToday ? BeepbarStyle.Tokens.accent.color : .clear, in: Capsule())
            }.frame(maxWidth: .infinity).frame(height: prev ? 18 : 22)
            ForEach(day.slots) { slot in
                if let course = byID[slot.courseID] {
                    HomeWeekSlotView(slot: slot, course: course, dense: week.isDense, small: prev, actions: actions)
                        .frame(minHeight: prev ? 64 : 68, maxHeight: prev ? 64 : 128)
                }
            }
            if !prev { Spacer(minLength: 0) }
        }
        .padding(.horizontal, prev ? 4 : 5).padding(.vertical, prev ? 4 : 6)
        .frame(maxWidth: .infinity, maxHeight: prev ? nil : .infinity, alignment: .top)
        .background { if day.isToday { shape.fill(BeepbarStyle.Tokens.selection.color).overlay { shape.strokeBorder(BeepbarStyle.Tokens.hair.color, lineWidth: 0.5) } } }
    }
}

/// `.hwb`: a lesson of the grid. Tinted for done/part/todo, dashed and bare for what has not
/// happened (`wait`, `next`, `past`), ringed in the accent for today in class; the check is the
/// course's lesson tick, «Nuova» sits at the bottom left.
private struct HomeWeekSlotView: View {
    let slot: HomeWeekSlot
    let course: HomeLayoutCourse
    let dense: Bool
    let small: Bool
    let actions: HomeLayoutActions
    @Environment(\.colorScheme) private var scheme
    @State private var pressed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let h = hue(course)
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let bare = slot.kind == .wait || slot.kind == .next || slot.kind == .past
        let tint = h.badgeFill(for: scheme).color
        let tile = small ? 22.0 : 26.0
        ZStack(alignment: .topLeading) {
            Button {
                if let lesson = slot.lesson { actions.play(lesson) } else { actions.open(.course(course.id)) }
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    CourseGeneratedArt(seed: CourseGeneratedArt.seed(courseID: course.id, abbreviation: course.link.abbreviation), hue: h)
                        .clipShape(RoundedRectangle(cornerRadius: small ? 7 : 8, style: .continuous)).frame(width: tile, height: tile)
                        .overlay { RoundedRectangle(cornerRadius: small ? 7 : 8, style: .continuous).strokeBorder(.black.opacity(0.16), lineWidth: 0.5) }
                        .opacity(bare ? 0.7 : 1).padding(.bottom, small ? 2 : 3)
                    Text(course.link.abbreviation).font(.system(size: small ? 11.5 : 12, weight: .semibold)).lineLimit(1)
                    if !slot.line.isEmpty, !small, !(slot.isNew && slot.lesson != nil && dense) {
                        Text(slot.line).font(.system(size: 10.5)).monospacedDigit().lineLimit(1).fixedSize(horizontal: true, vertical: false)
                            .foregroundStyle(slot.kind == .today ? BeepbarStyle.Tokens.label.color : BeepbarStyle.Tokens.secondary.color)
                            .fontWeight(slot.kind == .today ? .semibold : .regular)
                    }
                    Spacer(minLength: 0)
                }.padding(small ? EdgeInsets(top: 7, leading: 7, bottom: 6, trailing: 7) : dense ? EdgeInsets(top: 7, leading: 8, bottom: 7, trailing: 8) : EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).contentShape(shape)
                    .opacity(slot.kind == .done ? 0.5 : 1)
                    .motionAnimation(BeepbarStyle.Motion.Curve.css.animation(0.2), value: slot.kind)
            }.buttonStyle(HomeLayoutPressTracking(pressed: $pressed))
                .disabled(slot.lesson != nil && actions.policy == .disabled)
            if let lesson = slot.lesson, lesson.known {
                HStack { Spacer(); VStack { checkbox(lesson); Spacer() } }.padding(.top, 3).padding(.trailing, 2)
            }
            if slot.isNew, slot.kind != .done {
                if small {
                    Circle().fill(BeepbarStyle.Tokens.new.color).frame(width: 7, height: 7).offset(x: 34, y: 10)
                } else {
                    Text(tr("Nuova", "New")).font(.system(size: 10, weight: .bold)).foregroundStyle(.white).padding(.horizontal, 6).frame(height: dense ? 15 : 16)
                        .background(BeepbarStyle.Tokens.new.color, in: Capsule())
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading).padding(dense ? 7 : 8).allowsHitTesting(false)
                }
            }
            if slot.kind == .part, !small, let f = slot.lesson?.fraction {
                Capsule().fill(BeepbarStyle.Tokens.fill2.color).frame(height: 3).overlay(alignment: .leading) {
                    GeometryReader { p in Capsule().fill(h.solid(for: scheme).color).frame(width: p.size.width * f) }
                }.frame(maxHeight: .infinity, alignment: .bottom).padding(.horizontal, 8).padding(.bottom, 8).allowsHitTesting(false)
            }
        }
        .background {
            if !bare {
                shape.fill(BeepbarStyle.Tokens.surface2.color)
                    .overlay { shape.fill(LinearGradient(colors: [tint.opacity(0.5), tint.opacity(0.15)], startPoint: .topLeading, endPoint: .bottomTrailing)) }
                    .overlay { shape.strokeBorder(BeepbarStyle.Tokens.hair.color, lineWidth: 0.5) }
            }
        }
        .overlay {
            if bare { shape.strokeBorder(BeepbarStyle.Tokens.secondary.color.opacity(slot.kind == .wait ? 0.38 : 0.26), style: StrokeStyle(lineWidth: 1, dash: [4, 3])) }
            if slot.kind == .today { shape.strokeBorder(BeepbarStyle.Tokens.accent.color, lineWidth: 1.5) }
        }
        .clipShape(shape)
        .scaleEffect(pressed && !reduceMotion ? 0.96 : 1)
        .motionAnimation(pressed ? BeepbarStyle.Motion.press : BeepbarStyle.Motion.release, value: pressed)
        .accessibilityLabel("\(course.link.name) \(slot.line)")
        .accessibilityHint(slot.lesson != nil && actions.policy == .signIn ? actions.policy.label : "")
    }

    private func checkbox(_ lesson: HomeLesson) -> some View {
        DoneCheckbox(isDone: lesson.isDone, label: lesson.isDone ? tr("Segna come da fare", "Mark as to do") : tr("Segna come fatta", "Mark as done")) {
            actions.marks.toggle(lesson)
        }.disabled(!lesson.canEdit).scaleEffect(0.9)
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
                                .motionAnimation(BeepbarStyle.Motion.ease(0.5), value: tile.frame)
                                .motionAnimation(BeepbarStyle.Motion.ease(0.5), value: proxy.size)
                        }
                    }
                }
            }.padding(.horizontal, 9)
            VStack(alignment: .leading, spacing: 9) {
                if !plan.caughtUp.isEmpty {
                    HStack(spacing: 6) {
                        Text(tr("In pari", "Caught up")).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(BeepbarStyle.Tokens.secondary.color).padding(.trailing, 2)
                        ForEach(plan.caughtUp, id: \.self) { id in
                            if let course = byID[id] {
                                Button { actions.open(.course(course.id)) } label: {
                                HStack(spacing: 6) {
                                    RoundedRectangle(cornerRadius: 6, style: .continuous).fill(hue(course).solid(for: scheme).color).frame(width: 20, height: 20)
                                        .overlay { RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(.black.opacity(0.16), lineWidth: 0.5) }
                                    Text(course.link.abbreviation).font(.system(size: 12, weight: .semibold))
                                    Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(BeepbarStyle.Tokens.ok.color)
                                }.padding(.leading, 4).padding(.trailing, 9).frame(height: 28)
                                }.buttonStyle(HomeLayoutChipStyle(mosaic: true))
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    private var xl: Bool { tile.size == .xl }
    private var md: Bool { tile.size == .md }
    private var sm: Bool { tile.size == .sm }
    private var compact: Bool { md || sm }

    var body: some View {
        let h = hue(course)
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        // The covers do not change in dark: the mockup draws the same artwork under the same scrim.
        ZStack {
            Button { actions.open(.course(course.id)) } label: {
                ZStack {
                    CourseGeneratedArt(seed: CourseGeneratedArt.seed(courseID: course.id, abbreviation: course.link.abbreviation), hue: h, scheme: .light)
                        .scaleEffect(hovering && !reduceMotion ? 1.05 : 1)
                        .motionAnimation(BeepbarStyle.Motion.ease(0.6), value: hovering)
                    // `.hmo::after` stays still while the cover zooms underneath it.
                    shape.fill(LinearGradient(stops: [.init(color: .black.opacity(0.34), location: 0), .init(color: .clear, location: 0.36), .init(color: .black.opacity(0.78), location: 1)], startPoint: .top, endPoint: .bottom))
                    shape.strokeBorder(.black.opacity(0.14), lineWidth: 0.5)
                }.clipShape(shape)
            }.buttonStyle(HomeLayoutScaleStyle(amount: 0.97))
            content
        }
        .clipShape(shape)
        .contentShape(shape)
        .onHover { hovering = $0 }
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
                    } else if !sm, let target = course.card.markTarget, target.canEdit, course.card.toWatch > 0 {
                        ComponentMarkButton { actions.marks.mark(target) }
                            .opacity(hovering ? 1 : 0)
                            .motionAnimation(BeepbarStyle.Motion.ease(0.2), value: hovering)
                            .offset(y: hovering || reduceMotion ? 0 : -3)
                            .motionAnimation(BeepbarStyle.Motion.springSoft(0.3), value: hovering)
                            .allowsHitTesting(hovering)
                            .accessibilityHidden(!hovering)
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
                                if course.card.isPending { Image(systemName: "clock").font(.system(size: 10)) } else { StatusDot(token: course.card.status.dot) }
                                Text(course.card.pendingNote ?? course.card.status.word).font(.system(size: compact ? 10.5 : xl ? 12 : 11, weight: .semibold)).lineLimit(1)
                            }.fixedSize().opacity(0.92)
                            if xl, !allCaughtUp, course.card.toWatch > 0 {
                                Text(course.card.toWatch == 1 ? tr("1 lezione", "1 lesson") : tr("\(course.card.toWatch) lezioni", "\(course.card.toWatch) lessons"))
                                    .font(.system(size: 12, weight: .medium)).opacity(0.86)
                            }
                        }
                    }
                }.shadow(color: .black.opacity(0.4), radius: 4, y: 1).allowsHitTesting(false)
            }
            .padding(pad)
            if !sm, course.card.newLessons > 0 {
                Text(tr("\(course.card.newLessons) nuova", "\(course.card.newLessons) new")).font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 9).frame(height: 20).background(BeepbarStyle.Tokens.new.color, in: Capsule()).padding(pad).allowsHitTesting(false)
            } else if sm, course.card.newLessons > 0 {
                Text(tr("\(course.card.newLessons) nuova", "\(course.card.newLessons) new")).font(.system(size: 10, weight: .semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 7).frame(height: 18).background(BeepbarStyle.Tokens.new.color, in: Capsule()).padding(9).allowsHitTesting(false)
            }
            if let next = course.card.next, course.isLive {
                Button {
                    if course.card.needsPlaySignIn { actions.signIn() } else { actions.play(next) }
                } label: {
                    Image(systemName: "play.fill").font(.system(size: sm ? 12 : 15)).foregroundStyle(Color(red: 10 / 255, green: 22 / 255, blue: 48 / 255))
                        .offset(x: 1.5)
                        .frame(width: playSize, height: playSize).background(Color.white.opacity(0.94), in: Circle())
                        .shadow(color: .black.opacity(0.45), radius: 7, y: 4)
                }.buttonStyle(HomeLayoutScaleStyle(amount: 0.94, hover: 1.1)).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing).padding(.trailing, pad).padding(.bottom, pad + playBottom)
                    .disabled(actions.policy == .disabled)
                    .accessibilityLabel(actions.policy == .signIn ? "\(actions.policy.label) · \(next.title)" : tr("Riprendi \(next.title)", "Resume \(next.title)"))
            }
        }.foregroundStyle(.white)
    }
}

// MARK: Semestre

/// `.hsp`: the chart (`.hsb`) and «Parti da qui» pinned under it. Each week is a column of one box per
/// lesson (`.hsg`, its height the lesson's length against the chart's top); the left 30 pt carry the
/// hour gridlines' labels (`.hsch{margin-left:30px}`).
private struct HomeSemesterView: View {
    let courses: [HomeLayoutCourse]
    let plan: HomeSemesterPlan
    let go: HomeGo
    let context: HomeLayoutContext
    let actions: HomeLayoutActions
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let byID = Dictionary(uniqueKeysWithValues: courses.map { ($0.id, $0) })
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                VStack(spacing: 6) {
                    chart(byID)
                    axis
                }.frame(minHeight: 170)
                if !context.recordingsOff {
                    HStack(spacing: 14) {
                        key(tr("visto", "watched")) { RoundedRectangle(cornerRadius: 3).fill(BeepbarStyle.Tokens.secondary.color.opacity(0.32)) }
                        key(tr("da guardare", "to watch")) { RoundedRectangle(cornerRadius: 3).fill(BeepbarStyle.Tokens.secondary.color) }
                        key(tr("in arrivo", "coming")) { RoundedRectangle(cornerRadius: 3).strokeBorder(BeepbarStyle.Tokens.secondary.color.opacity(0.6), style: StrokeStyle(lineWidth: 1.5, dash: [3, 2])) }
                    }
                } else {
                    Text(tr("Registrazioni non attive: qui vedi solo il ritmo delle lezioni.", "Recordings are off: you only see the rhythm of the lectures here."))
                        .font(.system(size: 11.5)).foregroundStyle(BeepbarStyle.Tokens.secondary.color)
                }
                FlowChips(courses: courses, actions: actions, recordingsOff: context.recordingsOff)
            }.padding(EdgeInsets(top: 6, leading: 14, bottom: 12, trailing: 14)).frame(maxHeight: .infinity, alignment: .top)
            HomeGoStrip(go: go, actions: actions, courses: courses)
        }
    }

    private func chart(_ byID: [Int64: HomeLayoutCourse]) -> some View {
        GeometryReader { proxy in
            let height = proxy.size.height
            let plotWidth = max(0, proxy.size.width - 30)
            ZStack(alignment: .topLeading) {
                ForEach(plan.gridHours, id: \.self) { hours in
                    let y = height * (1 - Double(hours) / Double(plan.maxHours))
                    Path { path in path.move(to: CGPoint(x: 30, y: y)); path.addLine(to: CGPoint(x: proxy.size.width, y: y)) }
                        .stroke(BeepbarStyle.Tokens.hair.color, style: StrokeStyle(lineWidth: 0.5, dash: [3, 3]))
                    Text("\(hours) h").font(.system(size: 10)).monospacedDigit().foregroundStyle(BeepbarStyle.Tokens.tertiary.color)
                        .frame(width: 30, alignment: .leading).position(x: 15, y: y)
                }
                HStack(alignment: .bottom, spacing: 3) {
                    ForEach(plan.columns) { column in
                        VStack(spacing: 0) {
                            Spacer(minLength: 0)
                            ForEach(column.segments.reversed()) { segment in
                                if let course = byID[segment.courseID] {
                                    // A button, not a tap gesture: VoiceOver and the keyboard reach it (#918 A11-F06).
                                    Button { if let lesson = segment.lesson, !context.recordingsOff { if actions.policy != .disabled { actions.play(lesson) } } else { actions.open(.course(course.id)) } } label: {
                                        HomeSemesterSegmentView(segment: segment, color: hue(course).solid(for: scheme).color)
                                            .frame(height: max(3, height * segment.share))
                                    }
                                    .buttonStyle(HomeSegmentButtonStyle()).padding(.vertical, 1)
                                    .disabled(actions.policy.leavesSegmentInert(hasLesson: segment.lesson != nil, recordingsOff: context.recordingsOff))
                                    .accessibilityLabel([course.link.name, segment.lesson?.title].compactMap { $0 }.joined(separator: " · "))
                                    .accessibilityHint(segment.lesson != nil && actions.policy == .signIn ? actions.policy.label : "")
                                }
                            }
                        }.frame(maxWidth: .infinity)
                            .background(column.isCurrent ? BeepbarStyle.Tokens.selection.color : .clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))

                    }
                }.frame(width: plotWidth, height: height).offset(x: 30)
            }
        }
    }

    /// `.hsax`: month names at their week's left edge.
    private var axis: some View {
        GeometryReader { proxy in
            let n = max(plan.columns.count, 1)
            let width = max(0, proxy.size.width - 30)
            ForEach(Array(plan.months.enumerated()), id: \.offset) { _, month in
                Text(month.label).font(.system(size: 10.5)).foregroundStyle(BeepbarStyle.Tokens.secondary.color).fixedSize()
                    .offset(x: 30 + width * Double(month.column) / Double(n))
            }
        }.frame(height: 14)
    }

    private func key<S: View>(_ text: String, @ViewBuilder swatch: () -> S) -> some View {
        HStack(spacing: 5) {
            swatch().frame(width: 12, height: 12)
            Text(text).font(.system(size: 11)).foregroundStyle(BeepbarStyle.Tokens.secondary.color)
        }
    }
}

/// The label as it is: `.plain` dims a disabled or pressed button, and the chart's boxes keep their
/// look in both cases (#918 A11-F06).
private struct HomeSegmentButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label.contentShape(Rectangle()) }
}

/// `.hsg`: one lesson's box. Done 30 % of the colour, to watch solid, started a fill rising with the
/// progress, waiting and coming dashed (coming fainter), no recordings a neutral fill; a new lesson
/// carries the blue dot at the top right.
private struct HomeSemesterSegmentView: View {
    let segment: HomeSemesterSegment
    let color: Color
    @State private var hovering = false
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 4, style: .continuous)
        Group {
            switch segment.state {
            case .done: shape.fill(color.opacity(0.3))
            case .part: shape.fill(LinearGradient(stops: [.init(color: color, location: 0), .init(color: color, location: 1 - segment.progress), .init(color: color.opacity(0.3), location: 1 - segment.progress), .init(color: color.opacity(0.3), location: 1)], startPoint: .top, endPoint: .bottom))
            case .todo: shape.fill(color)
            case .wait: shape.strokeBorder(color.opacity(0.58), style: StrokeStyle(lineWidth: 1.5, dash: [3, 2]))
            case .future: shape.strokeBorder(color.opacity(0.36), style: StrokeStyle(lineWidth: 1.5, dash: [3, 2]))
            case .none: shape.fill(BeepbarStyle.Tokens.fill2.color)
            }
        }
        .modifier(HomeLayoutBrightness(hovering: hovering))
        .onHover { hovering = $0 }
        .overlay(alignment: .topTrailing) {
            if segment.isNew, segment.state != .done {
                Circle().fill(BeepbarStyle.Tokens.new.color).frame(width: 7, height: 7).overlay { Circle().strokeBorder(BeepbarStyle.Tokens.surface2.color, lineWidth: 1.5).padding(-1.5) }.padding(.top, 3).padding(.trailing, 3)
            }
        }
    }
}

/// `.hlcs`: one chip per course (20 pt colour tile, bold abbreviation, status dot with the hours left,
/// or a check when there is nothing left), wrapping onto a second line.
private struct FlowChips: View {
    let courses: [HomeLayoutCourse]
    let actions: HomeLayoutActions
    let recordingsOff: Bool
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        HomeChipFlow(spacing: 6) {
            ForEach(courses) { course in
                let h = hue(course)
                Button { actions.open(.course(course.id)) } label: {
                    HStack(spacing: 6) {
                        RoundedRectangle(cornerRadius: 6, style: .continuous).fill(h.solid(for: scheme).color).frame(width: 20, height: 20)
                            .overlay { RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(.black.opacity(0.16), lineWidth: 0.5) }
                        Text(course.link.abbreviation).font(.system(size: 12, weight: .semibold))
                        if recordingsOff {
                            if course.files > 0 { Text(tr("\(course.files) file", "\(course.files) files")).font(.system(size: 11.5)).foregroundStyle(BeepbarStyle.Tokens.secondary.color) }
                        } else if course.card.isPending {
                            Text(course.hasBacklog ? "~\(course.hours) h · \(course.card.pendingNote ?? "")" : (course.card.pendingNote ?? ""))
                                .font(.system(size: 11.5)).foregroundStyle(BeepbarStyle.Tokens.secondary.color)
                        } else if course.isLive {
                            HStack(spacing: 5) {
                                StatusDot(token: course.card.status.dot)
                                Text("~\(course.hours) h").font(.system(size: 11.5)).monospacedDigit().foregroundStyle(BeepbarStyle.Tokens.secondary.color)
                            }
                        } else {
                            Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(BeepbarStyle.Tokens.ok.color)
                        }
                    }.padding(.leading, 5).padding(.trailing, 11).frame(height: 30)
                        .foregroundStyle(course.isLive || recordingsOff ? BeepbarStyle.Tokens.label.color : BeepbarStyle.Tokens.secondary.color)
                }.buttonStyle(HomeLayoutChipStyle())
            }
        }
    }
}

/// A left-aligned wrapping row (`display:flex; flex-wrap:wrap`).
private struct HomeChipFlow: Layout {
    var spacing: CGFloat
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { arrange(proposal.width ?? .infinity, subviews).size }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = arrange(bounds.width, subviews)
        for (index, origin) in result.origins.enumerated() { subviews[index].place(at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y), proposal: .unspecified) }
    }
    private func arrange(_ width: CGFloat, _ subviews: Subviews) -> (size: CGSize, origins: [CGPoint]) {
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, maxX: CGFloat = 0
        var origins: [CGPoint] = []
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { x = 0; y += rowHeight + spacing; rowHeight = 0 }
            origins.append(CGPoint(x: x, y: y)); x += size.width + spacing; rowHeight = max(rowHeight, size.height); maxX = max(maxX, x - spacing)
        }
        return (CGSize(width: maxX, height: y + rowHeight), origins)
    }
}

// CSS timings are scoped to each property: a hover must not retime a press or tile glide.
private struct HomeLayoutPressTracking: ButtonStyle {
    @Binding var pressed: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.onChange(of: configuration.isPressed) { _, value in pressed = value }
            .onDisappear { pressed = false }
    }
}

private struct HomeLayoutScaleStyle: ButtonStyle {
    let amount: CGFloat
    var hover: CGFloat = 1
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(reduceMotion || !enabled ? 1 : configuration.isPressed ? amount : hovering ? hover : 1)
            .motionAnimation(configuration.isPressed ? BeepbarStyle.Motion.press : BeepbarStyle.Motion.release, value: configuration.isPressed)
            .motionAnimation(BeepbarStyle.Motion.springSoft(0.3), value: hovering)
            .onHover { hovering = $0 }
    }
}

private struct HomeLayoutChipStyle: ButtonStyle {
    var mosaic = false
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background((hovering ? (mosaic ? BeepbarStyle.Tokens.selectionStrong : BeepbarStyle.Tokens.fill2) : (mosaic ? BeepbarStyle.Tokens.fill2 : BeepbarStyle.Tokens.fill)).color, in: Capsule())
            .motionAnimation(BeepbarStyle.Motion.Curve.css.animation(0.15), value: hovering)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1)
            .motionAnimation(configuration.isPressed ? BeepbarStyle.Motion.press : BeepbarStyle.Motion.release, value: configuration.isPressed)
            .onHover { hovering = $0 }
    }
}

private struct HomeLayoutBrightness: ViewModifier {
    let hovering: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func body(content: Content) -> some View {
        // CSS brightness(1.12) multiplies RGB; a white screen blend would wash out course hues.
        content.colorMultiply(hovering ? Color(.sRGB, red: 1.12, green: 1.12, blue: 1.12, opacity: 1) : .white)
            .animation(reduceMotion ? nil : BeepbarStyle.Motion.Curve.css.animation(0.15), value: hovering)
    }
}

private struct HomeLayoutBrightnessStyle: ButtonStyle {
    @State private var hovering = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.modifier(HomeLayoutBrightness(hovering: hovering)).onHover { hovering = $0 }
    }
}
