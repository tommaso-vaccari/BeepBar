import Foundation

/// The single ownership model of the lecture player (#13).
///
/// One `PlayerSession` owns one lecture's `AVPlayer`. The surfaces that show it (the lecture page's
/// inline box, the native `RecordingPlayerWindow`, fullscreen, PiP through the native controls)
/// are only *hosts*: they attach and detach the video view and never decide whether the player
/// lives. Playback is stopped and released by exactly two things: the explicit close of the
/// lesson (`closeLesson`: leaving the page, a replacement, sign-out), or, when no inline host
/// exists to take the video back (the standalone player window), the closing of its window.
///
/// This is a pure value so the rule can be proven without AppKit; `RecordingPlayerController`
/// asks it what to do on every host transition and executes the returned effects.
struct PlayerSession: Equatable, Sendable {
    enum Host: Equatable, Sendable {
        /// No video yet, or the lesson was closed.
        case none
        /// The lecture page's video box.
        case inline
        /// The native window with AVKit's own controls (also where its PiP button lives).
        case nativeWindow
        /// The native window in a fullscreen Space.
        case fullscreen
    }

    enum Event: Equatable, Sendable {
        /// A lesson was played. `newLesson`: a different lecture than the one on screen, which
        /// comes home to its page even if the previous one was on the native controls.
        case opened(newLesson: Bool)
        /// Bring the video back to the page, unless it is in a fullscreen Space (that exits on its own).
        case showInline
        case showNativeControls
        case enterFullscreen
        case fullscreenExited
        /// The student asked to close the native window (red button, ⌘W, PiP restore).
        case windowCloseRequested
        /// The native window is going away whatever was asked of it (AppKit sent
        /// `windowWillClose` and no veto was possible).
        case windowClosed
        /// The explicit end of the lesson.
        case closeLesson
    }

    enum Effect: Equatable, Sendable {
        /// Move the video view into the lecture page's box and hide the native window.
        case attachInline
        /// Leave the fullscreen Space first; the video returns inline when it has left.
        case exitFullscreen
        /// Refuse the close the student asked for: the video stays alive on its page.
        case vetoClose
        /// Stop and release the player. Only ever produced for a close of the lesson itself.
        case stopPlayback
    }

    private(set) var host: Host = .none
    /// Whether the controller drives the shell's lecture page (it owns a video box to return to).
    var prefersInline = false
    /// Whether that box exists right now (the page is on screen in a window).
    var inlineAvailable = false

    private var canReturnInline: Bool { prefersInline && inlineAvailable }

    mutating func apply(_ event: Event) -> [Effect] {
        switch event {
        case .opened(let newLesson):
            switch host {
            case .none: host = prefersInline ? .inline : .nativeWindow
            case .nativeWindow where newLesson && prefersInline: host = .inline
            default: break
            }
            return []
        case .showInline:
            guard host == .nativeWindow, canReturnInline else { return [] }
            host = .inline
            return [.attachInline]
        case .showNativeControls:
            guard host != .none else { return [] }
            host = .nativeWindow
            return []
        case .enterFullscreen:
            guard host != .none else { return [] }
            host = .fullscreen
            return []
        case .fullscreenExited:
            guard host != .none else { return [] }
            if canReturnInline { host = .inline; return [.attachInline] }
            host = .nativeWindow
            return []
        case .windowCloseRequested:
            guard host != .none else { return [] }
            guard canReturnInline else { return [] }
            // Fullscreen must be left before the video can move: the window cannot be reparented
            // from inside its own Space transition.
            if host == .fullscreen { return [.vetoClose, .exitFullscreen] }
            host = .inline
            return [.vetoClose, .attachInline]
        case .windowClosed:
            guard host != .none else { return [] }
            if canReturnInline { host = .inline; return [.attachInline] }
            host = .none
            return [.stopPlayback]
        case .closeLesson:
            guard host != .none else { return [] }
            host = .none
            return [.stopPlayback]
        }
    }
}
