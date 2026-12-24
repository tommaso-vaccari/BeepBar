import BeepbarCore
import Foundation

// What the rest of the app reads of the recordings without a controller, and the pure rules of its screens.
// The stored formats are those of 4.0.x, which the shared engine reads and writes (#488).

extension RecordingsController {
    /// What `startPlayer` plays after an audio switch: the filter of `kind`, or nil, Webex's stream.
    struct AudioSwitch { let kind: AudioEnhancementKind? }
    /// How far past the current position the filter's segments must reach before the switch, so the new item
    /// does not run out of prepared audio the moment it starts.
    nonisolated static let enhancedSwitchMargin: TimeInterval = 3
    /// How many times the switch re-targets a position that moved on before it gives up.
    nonisolated static let enhancedSwitchAttempts = 8
    /// Whether the student last left "Audio migliorato" on: every lecture then starts filtered.
    nonisolated static let prefersEnhancedAudioKey = RecordingsKey.enhancedAudio
    /// The kind the student chose last, kept when they turn enhanced audio off.
    nonisolated static let enhancedAudioKindKey = RecordingsKey.enhancedAudioKind
    nonisolated static let studyDeletionPendingKey = RecordingsKey.historyDeletionPending
    nonisolated static let listingCapacity = 64
    /// A course shown again within this time isn't asked for again unless the user refreshes.
    static let freshness: TimeInterval = 300

    nonisolated static let enabledKey = RecordingsKey.enabled
    /// Set while a listing-cache deletion has not been confirmed; `init` retries it.
    nonisolated static let listingCacheDeletionPendingKey = RecordingsKey.listingsDeletionPending
    nonisolated static let sessionDeletionPendingKey = RecordingsKey.sessionDeletionPending
    /// The session file is obsolete (turn-off, logout, account change, damage): never read it.
    /// Cleared when its deletion is confirmed (`trackSessionDeletion`) or a new session is saved.
    /// While set, every new controller and every session read retries the deletion (#200).
    private static let sessionDiscardedKey = RecordingsKey.sessionDiscarded

    /// The switch as saved: on by default, and off wherever the feature isn't available. Shared by
    /// `init` and by readers that must not create the controller.
    nonisolated static func storedEnabled(in defaults: UserDefaults, isAvailable: Bool) -> Bool {
        (defaults.object(forKey: enabledKey) as? Bool ?? true) && isAvailable
    }
    static let acknowledgedKey = RecordingsKey.acknowledged
    static let baselinedKey = RecordingsKey.baselined
    /// Durable reset tombstone: a failed file removal can never reuse the old namespace.
    static let historyNamespaceKey = RecordingsKey.historyNamespace
    /// Where the student stopped in each lecture (`RecordingResumePoints`), for one account.
    /// Removed on disconnect, university change and account change.
    nonisolated static let resumePointsKey = RecordingsKey.resume
    /// The last known `CourseWatchSummary` of each course, for one account
    /// (`StoredWatchSummaries`), so the menu bar can show it without a network request or a
    /// controller. Written only when a value changes; removed with the session.
    nonisolated static let watchSummaryKey = RecordingsKey.summaries
    /// The WeBeep account (numeric user id) whose student removed the Polimi email in Settings:
    /// the profile's address is then never taken again for that account, also after a relaunch
    /// (an empty session file can't tell "removed" from "never set"). Holds no address. Removed
    /// with the session's identity (turn-off, disconnect, account change) and when the student
    /// enters an address again.
    nonisolated static let emailDeclinedKey = RecordingsKey.emailDeclined
    /// The per-account record of the "Polimi sign-in expired" notification
    /// (`RecordingsSessionExpiryNotice.Record`, #295): armed once a Polimi session worked, spent
    /// once this expiry was notified or the student started the sign-in. Holds only the WeBeep
    /// user id and a phase. Removed with the session's identity (turn-off, disconnect, account
    /// change); an older build ignores the unknown key.
    nonisolated static let expiryNoticeKey = RecordingsKey.expiryNotice
    /// A course shown again within this time isn't asked for again unless the user refreshes.
    static let freshness: TimeInterval = 300

    /// The kind to use for a stored value: an absent or unrecognised one is `.isolated`, what
    /// the switch did before there was a choice, so a student who had it on hears the same.
    nonisolated static func resolveEnhancedAudioKind(_ stored: String?) -> AudioEnhancementKind {
        stored.flatMap(AudioEnhancementKind.init(rawValue:)) ?? .isolated
    }

    nonisolated static let controlCenterKey = "io.github.tvaccari.beepbar.control-center.v1"

    /// The saved switch, on unless turned off; Polimi still decides (`isAvailable`). Shared with
    /// the menu bar, which reads it at launch without creating this controller.
    static func isSwitchedOn(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: enabledKey) as? Bool ?? true
    }

    nonisolated static func studyKey(owner: Int) -> String { RecordingsKey.study(owner) }

    nonisolated static let manualLessonsKeyPrefix = RecordingsKey.addedPrefix
    nonisolated static func manualLessonsKey(owner: Int) -> String { manualLessonsKeyPrefix + String(owner) }

    /// Why a Webex link wasn't added, for the sheet that asked.
    enum ManualLessonFailure: Error, Equatable {
        case invalidLink, duplicate, notEditable, saveFailed

        var message: BilingualText {
            switch self {
            case .invalidLink: BilingualText("Incolla il link di una registrazione Webex del Politecnico (politecnicomilano.webex.com).", "Paste the link of a Politecnico Webex recording (politecnicomilano.webex.com).")
            case .duplicate: BilingualText("Questa lezione è già nella watchlist.", "This lesson is already in your watchlist.")
            case .notEditable: BilingualText("La watchlist non si può modificare ora. Accedi con il tuo account WeBeep e riprova.", "The watchlist can't be changed right now. Sign in with your WeBeep account and try again.")
            case .saveFailed: BilingualText("Non è stato possibile salvare la lezione. Riprova.", "Couldn't save the lesson. Try again.")
            }
        }
    }

    /// Whether a stored next lecture (`CourseWatchSummary.next`, read back from UserDefaults and
    /// so untrusted) may be played for `key`: it belongs to that course and academic year, and
    /// its preview link is an archive preview link for its own id (`RecmanURLPolicy`, the check
    /// `RecmanWebSession.playbackURL(for:)` makes before following it). Anything else, e.g. an
    /// edited settings file pointing at another host, is never opened.
    nonisolated static func validatedNext(_ recording: RecmanRecording, for key: RecmanCourseKey) -> Bool {
        recording.courseCode == key.courseCode && recording.academicYear == key.academicYear
            && RecmanURLPolicy.previewTransferID(recording.previewURL) == recording.id
    }

    /// The WeBeep course `recording` is played from: the course the student chose
    /// (`preferredID`: the menu line's course, or the page's selected course) when it is the
    /// recording's own (same archive key); otherwise the one course with that key, nil when none
    /// or several. Two WeBeep courses can share a key (a course split in sections): re-matching
    /// alone would then drop the name and picture of the one the student opened.
    nonisolated static func playbackCourse(for recording: RecmanRecording, preferredID: Int64?, in courses: [RemoteCourseSummary]) -> RemoteCourseSummary? {
        if let preferredID, let course = courses.first(where: { $0.id == preferredID }),
           let key = RecmanCourseKey(course: course), key == RecmanCourseKey(courseCode: recording.courseCode, academicYear: recording.academicYear) {
            return course
        }
        return RecordingPlaybackMetadata.course(of: recording, in: courses)
    }

    /// Removes stored positions that don't belong to `owner`, without a controller: an account
    /// change in a launch that never created Recordings must not leave the previous account's
    /// places behind. Unreadable data goes too (it can't be shown to be this account's).
    nonisolated static func forgetResumePoints(in defaults: UserDefaults, notOwnedBy owner: Int) {
        guard let data = defaults.data(forKey: resumePointsKey) else { return }
        if let stored = try? PropertyListDecoder().decode(RecordingResumePoints.self, from: data), stored.owner == owner { return }
        defaults.removeObject(forKey: resumePointsKey)
    }

    /// Removes the "email removed" marker (`emailDeclinedKey`) unless it is `owner`'s, without a
    /// controller: an account change in a launch that never created Recordings.
    nonisolated static func forgetEmailOptOut(in defaults: UserDefaults, notOwnedBy owner: Int) {
        guard defaults.object(forKey: emailDeclinedKey) != nil, defaults.integer(forKey: emailDeclinedKey) != owner else { return }
        defaults.removeObject(forKey: emailDeclinedKey)
    }

    /// The stored expiry-notification record, nil when absent or unreadable (unreadable counts as
    /// never armed: silent, and the next sign-in rewrites it).
    nonisolated static func expiryNotice(in defaults: UserDefaults) -> RecordingsSessionExpiryNotice.Record? {
        defaults.data(forKey: expiryNoticeKey).flatMap { try? JSONDecoder().decode(RecordingsSessionExpiryNotice.Record.self, from: $0) }
    }

    nonisolated static func setExpiryNotice(_ record: RecordingsSessionExpiryNotice.Record?, in defaults: UserDefaults) {
        guard let record, let data = try? JSONEncoder().encode(record) else {
            if defaults.object(forKey: expiryNoticeKey) != nil { defaults.removeObject(forKey: expiryNoticeKey) }
            return
        }
        // Compared as records, not bytes: JSON key order isn't stable, and a run that changes
        // nothing must write nothing (principle 4).
        if expiryNotice(in: defaults) != record { defaults.set(data, forKey: expiryNoticeKey) }
    }

    /// Removes the record unless it is `owner`'s, without a controller: an account change in a
    /// launch that never created Recordings.
    nonisolated static func forgetExpiryNotice(in defaults: UserDefaults, notOwnedBy owner: Int) {
        guard defaults.object(forKey: expiryNoticeKey) != nil, expiryNotice(in: defaults)?.owner != owner else { return }
        defaults.removeObject(forKey: expiryNoticeKey)
    }

    /// The saved summaries of `owner`, or nil when there are none, they are unreadable, or they
    /// belong to another account. For the menu bar at launch, without a controller.
    nonisolated static func storedWatchSummaries(in defaults: UserDefaults, owner: Int) -> [RecmanCourseKey: CourseWatchSummary]? {
        guard let data = defaults.data(forKey: watchSummaryKey),
              let stored = try? PropertyListDecoder().decode(StoredWatchSummaries.self, from: data),
              stored.owner == owner else { return nil }
        return stored.summaries
    }

    /// Removes saved summaries that don't belong to `owner`, without a controller (the pattern of
    /// `forgetResumePoints(in:notOwnedBy:)`): an account change in a launch that never created
    /// Recordings must not show the previous account's numbers. Unreadable data goes too.
    nonisolated static func forgetWatchSummary(in defaults: UserDefaults, notOwnedBy owner: Int) {
        guard let data = defaults.data(forKey: watchSummaryKey) else { return }
        if let stored = try? PropertyListDecoder().decode(StoredWatchSummaries.self, from: data), stored.owner == owner { return }
        defaults.removeObject(forKey: watchSummaryKey)
    }

    /// What the Settings field offers for the text in it. Pure, so the rules are tested without a
    /// view.
    enum EmailFieldState: Equatable {
        /// Nothing typed and nothing confirmed.
        case empty
        /// The text is the confirmed address.
        case confirmed
        /// Nothing typed but an address is confirmed: confirming removes it.
        case removable
        /// A valid Polimi address that isn't confirmed yet.
        case ready(PolimiEmail)
        /// Not a Polimi address (`PolimiEmail` is the single gate).
        case invalid
    }

    nonisolated static func emailFieldState(draft: String, confirmed: PolimiEmail?) -> EmailFieldState {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return confirmed == nil ? .empty : .removable }
        guard let email = PolimiEmail(trimmed) else { return .invalid }
        return email == confirmed ? .confirmed : .ready(email)
    }

    enum EmailEntry: Equatable {
        case saved
        case cleared
        case unchanged
        case invalid
    }

    /// What of a sign-in window's cookies may be kept as a session candidate or in the session
    /// file: exactly `RecmanSessionCodec.keeps` (live `polimi.it` and Webex families).
    nonisolated static func sessionCookies(from cookies: [HTTPCookie], now: Date) -> [HTTPCookie] {
        cookies.filter { RecmanSessionCodec.keeps($0, now: now) }
    }
}
