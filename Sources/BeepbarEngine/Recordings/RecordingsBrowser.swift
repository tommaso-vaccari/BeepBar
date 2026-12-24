#if canImport(BeepbarCore)
// The Mac's probe scripts compile this file into one module with Core's sources.
import BeepbarCore
#endif
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The browser session behind the archive. `RecmanSession` in production.
@PageActor public protocol RecordingsBrowser: AnyObject, Sendable {
    func open(cookies: [HTTPCookie]) async
    func cookies() async -> [HTTPCookie]
    /// Returns once the archive is reached; the user may have had to sign in. `CancellationError`: they gave up.
    func signIn() async throws
    func recordings(for key: RecmanCourseKey) async throws -> [RecmanRecording]
    /// These two may show the Webex sign-in.
    func stream(for recording: RecmanRecording, email: PolimiEmail?) async throws -> RecordingStream
    func recoverStream(for recording: RecmanRecording, player: URL, email: PolimiEmail?) async throws -> RecordingStream
    func playbackURL(for recording: RecmanRecording) async throws -> URL
    // The quiet ones: none of them shows a window.
    func warmArchive() async throws
    func renewWebexTicket(email: PolimiEmail) async throws
    func prepareStream(for recording: RecmanRecording, player: URL?) async throws -> RecordingStream
    func quietStream(for recording: RecmanRecording) async throws -> RecordingStream
    func close()
}
