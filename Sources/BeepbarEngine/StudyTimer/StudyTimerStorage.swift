import Foundation

// Two JSON documents in the engine's settings store, so that a damaged session never takes the student's
// lengths with it. Written only on a transition, never while time passes. Neither belongs to an account: a
// sign-out keeps both.

private struct StoredPreferences: Codable {
    var schemaVersion = 1
    var countdownMinutes: Int
    var pomodoro: PomodoroSettings
}

private struct StoredSession: Codable {
    var schemaVersion = 1
    var lastAlertID: Int64
    var session: StudyTimerSession?
}

extension StudyTimerMachine {
    static let preferencesKey = EngineSettings.Key.prefix + "study-timer-preferences.v1"
    static let sessionKey = EngineSettings.Key.prefix + "study-timer-session.v1"

    /// Anything missing, damaged, of another version or inconsistent reads as the default, or idle.
    static func load(from store: any SettingsStore) -> StudyTimerMachine {
        var machine = StudyTimerMachine()
        if case .data(let data)? = store.value(preferencesKey),
           let stored = try? JSONDecoder().decode(StoredPreferences.self, from: data), stored.schemaVersion == 1 {
            if StudyTimerLimits.countdown.contains(stored.countdownMinutes) { machine.timer.countdownMinutes = stored.countdownMinutes }
            if stored.pomodoro.isValid { machine.timer.pomodoro = stored.pomodoro }
        }
        if case .data(let data)? = store.value(sessionKey),
           let stored = try? JSONDecoder().decode(StoredSession.self, from: data), stored.schemaVersion == 1 {
            machine.lastAlertID = max(0, stored.lastAlertID)
            if let session = stored.session, session.isConsistent { machine.timer.session = session }
        }
        return machine
    }

    /// Writes only the documents that differ from `old`. True when the session one was written.
    @discardableResult
    func save(to store: any SettingsStore, since old: StudyTimerMachine) -> Bool {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        if timer.countdownMinutes != old.timer.countdownMinutes || timer.pomodoro != old.timer.pomodoro,
           let data = try? encoder.encode(StoredPreferences(countdownMinutes: timer.countdownMinutes, pomodoro: timer.pomodoro)) {
            store.set(.data(data), for: Self.preferencesKey)
        }
        guard timer.session != old.timer.session || lastAlertID != old.lastAlertID,
              let data = try? encoder.encode(StoredSession(lastAlertID: lastAlertID, session: timer.session)) else { return false }
        store.set(.data(data), for: Self.sessionKey)
        return true
    }
}

extension StudyTimerSession {
    /// The fields its status needs are there and within range, so that a damaged file cannot make a session
    /// that never ends.
    var isConsistent: Bool {
        let longest = max(StudyTimerLimits.countdown.upperBound, StudyTimerLimits.study.upperBound) * 60
        func inRange(_ value: Int?) -> Bool { value.map { (0...longest).contains($0) } ?? false }
        // Dates and counts far out of range would trap in the arithmetic and in `Int(_:)`. The year 2100 is the bound.
        let latest: TimeInterval = 4_102_444_800
        func sane(_ date: Date?) -> Bool { date.map { (0...latest).contains($0.timeIntervalSince1970) } ?? true }
        guard status != .idle, (0...StudyTimerLimits.longBreakEvery.upperBound).contains(completedStudies), (phase != nil) == (mode == .pomodoro),
              sane(endsAt), sane(countsFrom), (0...Int(latest)).contains(elapsed ?? 0) else { return false }
        if mode == .stopwatch {
            return status == .running ? countsFrom != nil : status == .paused && (elapsed ?? -1) >= 0
        }
        guard inRange(duration) else { return false }
        switch status {
        case .running: return endsAt != nil
        case .paused: return inRange(remaining)
        case .finished: return mode == .countdown && inRange(remaining)
        case .awaitingStart: return mode == .pomodoro && inRange(remaining)
        case .idle: return false
        }
    }
}
