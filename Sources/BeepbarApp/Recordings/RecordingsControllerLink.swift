import BeepbarEngine

/// What the Recordings view model asks of the engine (#488): the snapshot in, commands out. A protocol so its
/// tests can feed snapshots and record commands without an engine.
@MainActor protocol RecordingsEngineLink: AnyObject {
    var recordingsSnapshot: RecordingsSnapshot { get }
    /// The course colours as the engine published them, for the lecture page (#918 B05-F02).
    var courseHues: [Int64: Int] { get }
    /// Called with the current snapshot when set, then each time it changes.
    var onRecordings: (@MainActor (RecordingsSnapshot) -> Void)? { get set }
    /// `.ok` means accepted: the outcome shows in a later snapshot.
    @discardableResult func submit(_ command: EngineCommand) -> EngineStatus
    /// Returns when the commands already submitted have run, the history writes they started have landed and
    /// `recordingsSnapshot` shows both. A tick's box stays disabled until then. Lists being read are not waited for.
    func settleRecordings() async
}

/// A link without a course list of its own, as the scripted ones of the tests.
extension RecordingsEngineLink {
    var courseHues: [Int64: Int] { [:] }
}

extension EngineHost: RecordingsEngineLink {
    var courseHues: [Int64: Int] { viewState.courseHues }
    func settleRecordings() async {
        await settle()
        await engine.settleRecordingWrites()
        await settle()
    }
}
