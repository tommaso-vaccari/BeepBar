import BeepbarCore
import Foundation

// The lectures the engine holds, and `recordings play` (#603) for a host whose player draws the
// engine's playback snapshot. A host with a player of its own passes `AgentCLIPlayer` itself.

extension AgentCLI {
    /// The lists as they are in memory: asking never reads the archive. The fields are those of the
    /// Mac's own `recordings`, and `lessonId`, which names one lecture among all of them. No address:
    /// the links open without a sign-in or carry an id of the archive.
    func recordingList(courseID: Int64?, _ paging: AgentCLIPaging) throws -> AgentCLIResponse {
        guard let (courses, known) = dependencies.recordings() else { throw AgentCLIError.notReady }
        guard known.isEnabled else { throw AgentCLIError.recordingsOff }
        // Until Moodle has said whose account this is, nobody's lists are here.
        guard known.ownerUserID != nil else { throw AgentCLIError.notReady }
        let asked = courses.courses.map(\.id).filter { courseID == nil || $0 == courseID }.sorted()
        guard courseID == nil || !asked.isEmpty || courses.freshness == .unknown else { throw AgentCLIError.notEnrolled }

        var lectures: [(recording: RecmanRecording, courseID: Int64, freshness: String, updatedAt: Date?)] = []
        // Asked for before Moodle has given the list of the courses: a gap, not a course without lectures.
        var unavailable = asked.isEmpty ? courseID.map { [String($0)] } ?? [] : []
        var coverage: [[String: Any]] = []
        let now = dependencies.now()
        for id in asked {
            guard let listing = known.keys[id].flatMap({ known.listings[$0] }), let recordings = listing.recordings else {
                unavailable.append(String(id))
                continue
            }
            let isFresh = listing.problem == nil && !listing.isCached
                && listing.updatedAt.map { now.timeIntervalSince($0) < BeepbarEngine.recordingsFreshness } == true
            let freshness = isFresh ? "current" : "cached"
            var row: [String: Any] = ["courseId": String(id), "freshness": freshness]
            row["updatedAt"] = listing.updatedAt.map(Self.text)
            coverage.append(row)
            lectures += recordings.map { ($0, id, freshness, listing.updatedAt) }
        }
        // The pages' rule, before counting and paging: `added` itself hides nothing (#918 A06-F01).
        let visible = known.visibleLessons
        let linked = visible.lessons.filter { !visible.hiddenIDs.contains($0.id) && (courseID == nil || $0.courseID == courseID) }

        var items: [[String: Any]] = lectures.dropFirst(paging.offset).prefix(paging.limit).map { lecture in
            var row = Self.fields(lecture.recording, watched: known.progress[RecordingsStudyState.identity(lecture.recording)])
            row["source"] = "archive"
            row["courseId"] = String(lecture.courseID)
            row["recordedAt"] = Self.text(lecture.recording.recordedAt)
            row["freshness"] = lecture.freshness
            row["updatedAt"] = lecture.updatedAt.map(Self.text)
            return row
        }
        items += linked.dropFirst(max(0, paging.offset - lectures.count)).prefix(paging.limit - items.count).map { lesson in
            var row = Self.fields(lesson.recording, watched: lesson.progress)
            row["source"] = "linked"
            row["courseId"] = lesson.courseID.map { String($0) }
            row["recordedAt"] = lesson.recordedAt.map(Self.text)
            row["addedAt"] = Self.text(lesson.addedAt)
            row["freshness"] = "local"
            row["watchlisted"] = lesson.isWatchlisted
            return row
        }
        let total = lectures.count + linked.count
        let next = paging.offset + items.count
        return .success([
            "items": items, "total": total, "nextOffset": next < total && !items.isEmpty ? next as Any : NSNull(),
            "courseListAvailable": courses.freshness != .unknown, "unavailableCourseIds": unavailable, "listingCoverage": coverage,
        ])
    }

    private static func fields(_ recording: RecmanRecording, watched: RecordingWatchEntry?) -> [String: Any] {
        var row: [String: Any] = [
            "id": recording.id, "lessonId": RecordingsStudyState.identity(recording), "title": displayName(recording.title),
            "kind": displayName(recording.kind), "duration": recording.duration,
        ]
        row["size"] = recording.size
        if let watched {
            row["progress"] = watched.furthest
            row["completed"] = watched.isCompleted
        }
        return row
    }
}

extension BeepbarEngine {
    /// The engine as the agent's player: `show` brings the player to the front once the engine has
    /// started opening the lecture.
    public nonisolated func agentPlayer(show: @escaping @Sendable () -> Void) -> AgentCLIPlayer {
        { [weak self] id, at, accountEpoch in
            guard let self else { throw AgentCLIError.notReady }
            let played = try await self.agentPlayRecording(id, at: at, accountEpoch: accountEpoch)
            show()
            return played
        }
    }

    /// The rules of the button on the page (`play`). `id` is `year:course:lecture`, or the lecture's
    /// or added lesson's own id while only one has it.
    func agentPlayRecording(_ id: String, at: TimeInterval?, accountEpoch: UInt64) throws -> AgentCLIPlayedRecording {
        guard !state.isShutDown, !intake.isClosing, state.account.accountEpoch == accountEpoch else { throw AgentCLIError.stateChanged }
        guard platform.recordings != nil else { throw AgentCLIError.playerUnavailable }
        guard recordingsRuntime.identity != nil else {
            throw state.recordings.isEnabled ? AgentCLIError.notReady : AgentCLIError.recordingsOff
        }
        let identity = try lessonIdentity(named: id)
        if let refused = state.recordings.refusal(ofLesson: identity) {
            throw switch refused {
            case .notFound: AgentCLIError.notFound
            case .busy: AgentCLIError.busy
            default: state.recordings.access == .off ? AgentCLIError.recordingsOff : .recordingsSignInRequired
            }
        }
        let listedIn = recordingsKeys.first { state.recordings.listings[$0.value]?.recordings?.contains { RecordingsStudyState.identity($0) == identity } == true }?.key
        let outcome = play(identity, courseID: listedIn, startAt: at)
        if outcome.rejection != nil { throw AgentCLIError.notFound }
        publish([.recordings] + outcome.extra, rejection: nil)
        guard let shown = state.recordings.playback else { throw AgentCLIError.notReady }
        return AgentCLIPlayedRecording(lessonID: identity, courseID: shown.courseID, title: shown.title)
    }

    /// Of the lectures the engine holds in memory: added lessons, lists and the Watchlist.
    private func lessonIdentity(named id: String) throws -> String {
        var found: Set<String> = []
        func consider(_ recording: RecmanRecording, ownID: String) {
            let identity = RecordingsStudyState.identity(recording)
            if identity == id || ownID == id { found.insert(identity) }
        }
        for lesson in state.recordings.added.lessons { consider(lesson.recording, ownID: lesson.id) }
        for listing in state.recordings.listings.values {
            for recording in listing.recordings ?? [] { consider(recording, ownID: recording.id) }
        }
        for bookmark in state.recordings.study.bookmarks { consider(bookmark.recording, ownID: bookmark.recording.id) }
        guard let identity = found.first else { throw AgentCLIError.notFound }
        guard found.count == 1 else { throw AgentCLIError.ambiguousID }
        return identity
    }
}
