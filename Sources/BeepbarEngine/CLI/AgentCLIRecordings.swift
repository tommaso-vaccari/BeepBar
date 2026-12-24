import BeepbarCore
import Foundation

// `recordings play` (#603) for a host whose player draws the engine's playback snapshot. A host
// with a player of its own passes `AgentCLIPlayer` itself.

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
