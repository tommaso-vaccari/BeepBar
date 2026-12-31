import BeepbarCore
import BeepbarEngine
import SwiftUI

/// The study timer (#951), one view for the menu bar panel and Home's popover. In the panel it sits under
/// the header and, idle, is one row that opens in place. It only reads the model and hands clicks to
/// `dispatch`, which hops to the main actor (the panel's rule, #30).
struct StudyTimerView: View {
    @ObservedObject var model: StudyTimerModel
    let dispatch: @Sendable (StudyTimerAction) -> Void
    /// The panel: idle starts closed, so the courses keep their room.
    var collapsible: Bool
    @State private var expanded: Bool
    /// The chooser shown under a session under way, to start another one.
    @State private var choosesAnother: Bool
    @State private var mode: StudyTimerMode
    @State private var customMinutes: String
    @State private var editsLengths: Bool

    init(model: StudyTimerModel, dispatch: @escaping @Sendable (StudyTimerAction) -> Void, collapsible: Bool,
         initiallyExpanded: Bool = false, initialMode: StudyTimerMode? = nil, initiallyEditsLengths: Bool = false, initiallyChoosesAnother: Bool = false) {
        self.model = model
        self.dispatch = dispatch
        self.collapsible = collapsible
        _expanded = State(initialValue: initiallyExpanded)
        _choosesAnother = State(initialValue: initiallyChoosesAnother)
        _mode = State(initialValue: initialMode ?? model.timer.session?.mode ?? .countdown)
        _customMinutes = State(initialValue: String(model.timer.countdownMinutes))
        _editsLengths = State(initialValue: initiallyEditsLengths)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let session = model.timer.session {
                active(session)
                if choosesAnother { Divider(); chooser }
            } else if collapsible {
                disclosure
                if expanded { chooser }
            } else {
                Text(StudyTimerText.title).font(.system(size: 13, weight: .semibold)).accessibilityAddTraits(.isHeader)
                chooser
            }
            if let pending = model.pendingReplacement { replacement(pending) }
        }
        .font(.system(size: 12))
        .foregroundStyle(BeepbarStyle.Tokens.label.color)
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(BeepbarStyle.Tokens.fill2.color, in: RoundedRectangle(cornerRadius: 14))
        .onChange(of: model.timer.session == nil) { choosesAnother = false }
        // A preset used is the length remembered: the field says so, as on Windows.
        .onChange(of: model.timer.countdownMinutes) { customMinutes = String(model.timer.countdownMinutes) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(StudyTimerText.title)
    }

    private var disclosure: some View {
        Button { expanded.toggle() } label: {
            HStack(spacing: 8) {
                Image(systemName: "timer").accessibilityHidden(true)
                Text(StudyTimerText.title).fontWeight(.semibold)
                Spacer(minLength: 0)
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
                    .rotationEffect(.degrees(expanded ? 180 : 0)).foregroundStyle(BeepbarStyle.Tokens.secondary.color)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("study-timer-disclosure")
    }

    // MARK: Choosing

    private var chooser: some View {
        VStack(alignment: .leading, spacing: 10) {
            ComponentSegment(sizing: .fill, items: StudyTimerMode.allCases.map { .init(id: $0.rawValue, title: StudyTimerFormat.modeName($0)) },
                             selection: Binding(get: { mode.rawValue }, set: { mode = StudyTimerMode(rawValue: $0) ?? .countdown }))
                .accessibilityLabel(StudyTimerText.modePicker)
            switch mode {
            case .countdown: countdownChoices
            case .stopwatch: startButton(.stopwatch)
            case .pomodoro: pomodoroChoices
            }
        }
    }

    private var countdownChoices: some View {
        let typed = Int(customMinutes).flatMap { StudyTimerLimits.countdown.contains($0) ? $0 : nil }
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                ForEach(StudyTimerLimits.countdownPresets, id: \.self) { minutes in
                    ComponentButton(title: StudyTimerText.preset(minutes: minutes)) { start(.countdown(minutes: minutes)) }
                        .accessibilityIdentifier("study-timer-preset-\(minutes)")
                }
            }
            HStack(spacing: 6) {
                Text(StudyTimerText.customMinutes)
                Spacer(minLength: 0)
                TextField(StudyTimerText.minutes, text: $customMinutes)
                    .textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing).frame(width: 52)
                    .onSubmit { if let typed { start(.countdown(minutes: typed)) } }
                    .accessibilityLabel(StudyTimerText.minutes)
                Stepper(StudyTimerText.minutes, value: Binding(
                    get: { typed ?? model.timer.countdownMinutes },
                    set: { customMinutes = String($0) }), in: StudyTimerLimits.countdown, step: 5)
                    .labelsHidden()
                ComponentButton(title: StudyTimerText.start, kind: .primary) { if let typed { start(.countdown(minutes: typed)) } }
                    .disabled(typed == nil)
                    .accessibilityIdentifier("study-timer-start-custom")
            }
        }
    }

    private var pomodoroChoices: some View {
        let settings = model.timer.pomodoro
        return VStack(alignment: .leading, spacing: 8) {
            Text(StudyTimerText.rhythm(study: settings.studyMinutes, short: settings.shortBreakMinutes,
                                       long: settings.longBreakMinutes, every: settings.longBreakEvery))
                .foregroundStyle(BeepbarStyle.Tokens.secondary.color).fixedSize(horizontal: false, vertical: true)
            if editsLengths {
                length(StudyTimerText.studyPhase, \.studyMinutes, StudyTimerLimits.study)
                length(StudyTimerText.shortBreakPhase, \.shortBreakMinutes, StudyTimerLimits.shortBreak)
                length(StudyTimerText.longBreakPhase, \.longBreakMinutes, StudyTimerLimits.longBreak)
                length(StudyTimerText.longBreakEvery, \.longBreakEvery, StudyTimerLimits.longBreakEvery)
            }
            HStack(spacing: 6) {
                ComponentButton(title: StudyTimerText.editLengths, kind: .ghost) { editsLengths.toggle() }
                    .accessibilityAddTraits(editsLengths ? .isSelected : [])
                Spacer(minLength: 0)
                startButton(.pomodoro)
            }
        }
    }

    private func length(_ title: String, _ field: WritableKeyPath<PomodoroSettings, Int>, _ range: ClosedRange<Int>) -> some View {
        let value = model.timer.pomodoro[keyPath: field]
        let text = field == \PomodoroSettings.longBreakEvery ? StudyTimerText.studyPhases(count: value) : StudyTimerText.preset(minutes: value)
        return Stepper(value: Binding(get: { value }, set: { new in
            var settings = model.timer.pomodoro
            settings[keyPath: field] = new
            dispatch(.setPomodoro(settings))
        }), in: range) {
            HStack { Text(title); Spacer(minLength: 0); Text(text).monospacedDigit() }
        }
    }

    private func startButton(_ start: StudyTimerStart) -> some View {
        ComponentButton(title: StudyTimerText.start, systemImage: "play.fill", kind: .primary) { self.start(start) }
            .accessibilityIdentifier("study-timer-start")
    }

    private func start(_ start: StudyTimerStart) {
        choosesAnother = false
        dispatch(.start(start))
    }

    // MARK: A session

    @ViewBuilder private func active(_ session: StudyTimerSession) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(headline(session)).font(.system(size: 13, weight: .semibold)).accessibilityAddTraits(.isHeader)
            if session.status == .paused { Text(StudyTimerText.paused).foregroundStyle(BeepbarStyle.Tokens.secondary.color) }
            Spacer(minLength: 0)
            if session.mode == .pomodoro { dots(session) }
        }
        // Choosing another with the lengths open, the big time and what follows make room, so that the panel
        // fits a short screen (#951 review); the time stays in the menu bar.
        let compact = choosesAnother && editsLengths && mode == .pomodoro
        if !compact, session.status != .finished, session.status != .awaitingStart {
            StudyTimerCountView(ticker: model.ticker, session: session)
        }
        if !compact, let next = StudyTimerFormat.next(session, settings: model.timer.pomodoro) {
            Text(next).foregroundStyle(BeepbarStyle.Tokens.secondary.color).fixedSize(horizontal: false, vertical: true)
        }
        HStack(spacing: 6) { controls(session) }
    }

    private func headline(_ session: StudyTimerSession) -> String {
        switch session.status {
        case .finished: StudyTimerText.timeIsUp
        case .awaitingStart: StudyTimerText.breakIsOver
        case .idle, .running, .paused: StudyTimerFormat.sessionName(session)
        }
    }

    /// Position in the cycle: one dot per study phase before the long break, filled when done.
    private func dots(_ session: StudyTimerSession) -> some View {
        let (done, total) = StudyTimerFormat.cycle(session, settings: model.timer.pomodoro)
        let current = min(done + (session.phase == .study ? 1 : 0), total)
        return HStack(spacing: 4) {
            ForEach(0..<total, id: \.self) { index in
                Circle()
                    .fill(index < done ? BeepbarStyle.Tokens.accent.color : .clear)
                    .overlay(Circle().strokeBorder((index < current ? BeepbarStyle.Tokens.accent : BeepbarStyle.Tokens.tertiary).color, lineWidth: 1))
                    .frame(width: 7, height: 7)
            }
        }
        .accessibilityElement()
        .accessibilityLabel(StudyTimerText.cycle(current: max(1, current), total: total))
    }

    @ViewBuilder private func controls(_ session: StudyTimerSession) -> some View {
        switch session.status {
        case .idle:
            EmptyView()
        case .running, .paused:
            if session.status == .running {
                ComponentButton(title: StudyTimerText.pause, systemImage: "pause.fill", kind: .primary) { dispatch(.pause) }
                    .accessibilityIdentifier("study-timer-pause")
            } else {
                ComponentButton(title: StudyTimerText.resume, systemImage: "play.fill", kind: .primary) { dispatch(.resume) }
                    .accessibilityIdentifier("study-timer-resume")
            }
            if session.mode == .pomodoro {
                ComponentButton(title: StudyTimerText.skip, systemImage: "forward.end.fill") { dispatch(.skip) }
                    .accessibilityIdentifier("study-timer-skip")
            }
            stopButton(session.mode == .stopwatch ? StudyTimerText.reset : StudyTimerText.stop)
        case .awaitingStart:
            ComponentButton(title: StudyTimerText.startStudying, systemImage: "play.fill", kind: .primary, large: true) { dispatch(.resume) }
                .accessibilityIdentifier("study-timer-start-studying")
            stopButton(StudyTimerText.stop)
        case .finished:
            ComponentButton(title: StudyTimerText.startAgain, kind: .primary) {
                start(.countdown(minutes: model.timer.countdownMinutes))
            }
            stopButton(StudyTimerText.close)
        }
        Spacer(minLength: 0)
        if session.status != .finished {
            // In place rather than in a menu: the panel closes on clicks outside its window.
            IconButton(systemImage: choosesAnother ? "chevron.up" : "plus", label: StudyTimerText.newSession) {
                choosesAnother.toggle()
                // The chooser and the replace question never stand together: together they are too tall.
                if choosesAnother { dispatch(.cancelReplacement) }
            }
                .accessibilityIdentifier("study-timer-new")
        }
    }

    private func stopButton(_ title: String) -> some View {
        ComponentButton(title: title) { dispatch(.stop) }.accessibilityIdentifier("study-timer-stop")
    }

    /// In the view rather than an `NSAlert`: an alert takes the key window, which closes the panel, and
    /// its modal loop would hold the main actor's queue while the timer counts.
    private func replacement(_ pending: StudyTimerStart) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider()
            Text(StudyTimerText.replaceTitle).fontWeight(.semibold)
            if let session = model.timer.session {
                Text(StudyTimerText.replaceMessage(current: StudyTimerFormat.sessionName(session)))
                    .foregroundStyle(BeepbarStyle.Tokens.secondary.color)
            }
            HStack(spacing: 6) {
                Spacer(minLength: 0)
                ComponentButton(title: StudyTimerText.cancel) { dispatch(.cancelReplacement) }
                ComponentButton(title: StudyTimerText.replace, kind: .primary) { dispatch(.confirmReplacement) }
                    .accessibilityIdentifier("study-timer-replace")
            }
        }
    }
}

/// The counting number and its bar: the only views a tick draws again.
private struct StudyTimerCountView: View {
    @ObservedObject var ticker: StudyTimerTicker
    let session: StudyTimerSession

    var body: some View {
        let seconds = StudyTimerFormat.seconds(session, at: ticker.now)
        VStack(alignment: .leading, spacing: 6) {
            Text(StudyTimerFormat.clock(seconds))
                .font(.system(size: 34, weight: .semibold).monospacedDigit())
                .accessibilityAddTraits(.updatesFrequently)
            if let duration = session.duration, duration > 0 {
                ProgressView(value: Double(duration - min(duration, seconds)), total: Double(duration))
                    .progressViewStyle(.linear)
                    .tint(BeepbarStyle.Tokens.accent.color)
                    .accessibilityLabel(StudyTimerText.progress)
            }
        }
    }
}

/// Home's one control, in the courses pane's header: the timer symbol, or the running time. It opens the
/// same view in a popover, so the page's layout does not move.
struct StudyTimerHomeButton: View {
    @ObservedObject var model: StudyTimerModel
    @State private var shows = false

    var body: some View {
        Group {
            if model.statusItem != nil {
                Button { shows.toggle() } label: {
                    StudyTimerHomeLabel(model: model, ticker: model.ticker)
                }
                .buttonStyle(BeepbarButtonStyle(kind: .ghost))
                .help(StudyTimerText.title)
            } else {
                IconButton(systemImage: "timer", label: StudyTimerText.title) { shows.toggle() }
            }
        }
        .accessibilityIdentifier("home-study-timer")
        .popover(isPresented: $shows, arrowEdge: .bottom) {
            StudyTimerView(model: model, dispatch: StudyTimerModel.makeDispatcher(model), collapsible: false)
                .frame(width: 340)
                .padding(8)
        }
    }
}

private struct StudyTimerHomeLabel: View {
    let model: StudyTimerModel
    @ObservedObject var ticker: StudyTimerTicker

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "timer")
            if let item = StudyTimerFormat.statusItem(model.timer, at: ticker.now) {
                Text(item.title).monospacedDigit()
            }
        }
        // Here, where the ticks are observed: on the button VoiceOver would keep the time of the last transition.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(StudyTimerFormat.statusItem(model.timer, at: ticker.now)?.spoken ?? StudyTimerText.title)
    }
}
