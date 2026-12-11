import Testing
@testable import BeepbarApp

/// The host/player ownership rule of #13: only the end of the lesson stops playback.
struct PlayerSessionTests {
    private func inlineSession() -> PlayerSession {
        var session = PlayerSession()
        session.prefersInline = true
        _ = session.apply(.opened(newLesson: true))
        return session
    }

    @Test func inlineFullscreenInline() {
        var session = inlineSession()
        #expect(session.host == .inline)
        #expect(session.apply(.enterFullscreen).isEmpty)
        #expect(session.host == .fullscreen)
        #expect(session.apply(.fullscreenExited) == [.attachInline])
        #expect(session.host == .inline)
    }

    @Test func inlinePictureInPictureInline() {
        var session = inlineSession()
        #expect(session.apply(.showNativeControls).isEmpty)
        #expect(session.host == .nativeWindow)
        // PiP restore and the red button both ask to close: the video goes home, the player lives.
        let effects = session.apply(.windowCloseRequested)
        #expect(effects == [.vetoClose, .attachInline])
        #expect(!effects.contains(.stopPlayback))
        #expect(session.host == .inline)
    }

    @Test func nativeWindowThenCloseNeverStopsWhilePageIsLive() {
        var session = inlineSession()
        _ = session.apply(.showNativeControls)
        // Even a close AppKit does not let us veto hands the video back instead of stopping it.
        #expect(session.apply(.windowClosed) == [.attachInline])
        #expect(session.host == .inline)
    }

    @Test func closingFullscreenWindowLeavesFullscreenFirst() {
        var session = inlineSession()
        _ = session.apply(.enterFullscreen)
        #expect(session.apply(.windowCloseRequested) == [.vetoClose, .exitFullscreen])
        #expect(session.host == .fullscreen)
        #expect(session.apply(.fullscreenExited) == [.attachInline])
        #expect(session.host == .inline)
    }

    @Test func fullscreenWindowClosedAnywayStillKeepsPlaying() {
        var session = inlineSession()
        _ = session.apply(.enterFullscreen)
        #expect(!session.apply(.windowClosed).contains(.stopPlayback))
        #expect(session.host == .inline)
    }

    @Test func onlyClosingTheLessonStops() {
        var session = inlineSession()
        _ = session.apply(.enterFullscreen)
        #expect(session.apply(.closeLesson) == [.stopPlayback])
        #expect(session.host == .none)
        #expect(session.apply(.closeLesson).isEmpty)
    }

    @Test func standaloneWindowStopsWhenItCloses() {
        var session = PlayerSession()
        session.prefersInline = false
        _ = session.apply(.opened(newLesson: true))
        #expect(session.host == .nativeWindow)
        #expect(session.apply(.windowCloseRequested).isEmpty)
        #expect(session.apply(.windowClosed) == [.stopPlayback])
    }

    @Test func temporaryHostAbsenceDoesNotEndTheLesson() {
        var session = inlineSession()
        _ = session.apply(.showNativeControls)
        #expect(session.apply(.windowCloseRequested) == [.vetoClose, .attachInline])
        #expect(session.host == .inline)
        #expect(session.apply(.closeLesson) == [.stopPlayback])
    }

    @Test func newLessonInFullscreenKeepsFullscreen() {
        var session = inlineSession()
        _ = session.apply(.enterFullscreen)
        _ = session.apply(.opened(newLesson: true))
        #expect(session.host == .fullscreen)
        #expect(session.apply(.showInline).isEmpty)
    }

    @Test func newLessonFromNativeControlsComesHome() {
        var session = inlineSession()
        _ = session.apply(.showNativeControls)
        _ = session.apply(.opened(newLesson: true))
        #expect(session.host == .inline)
    }
}
