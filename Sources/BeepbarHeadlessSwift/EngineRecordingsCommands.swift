// The lecture recordings (#488), over the engine's recordings slice. Same precedence as EngineCommands.swift.
// What they change is in COURSE, HOME, WATCHLIST and SETTINGS.

import BeepbarCore
import BeepbarEngine
import Foundation

@_cdecl("beepbar_recordings_set_enabled")
public func beepbarRecordingsSetEnabled(_ engine: UnsafeMutableRawPointer?, _ enabled: Int32) -> Int32 {
    submit(to: engine) { boolean(enabled).map { .recordings(.setEnabled($0)) } }
}

@_cdecl("beepbar_recordings_sign_in")
public func beepbarRecordingsSignIn(_ engine: UnsafeMutableRawPointer?) -> Int32 {
    submit(.recordings(.signIn), to: engine)
}

@_cdecl("beepbar_recordings_refresh")
public func beepbarRecordingsRefresh(_ engine: UnsafeMutableRawPointer?, _ courseID: Int64, _ force: Int32) -> Int32 {
    submit(to: engine) {
        guard courseID >= 0, let force = boolean(force) else { return nil }
        return .recordings(.refresh(courseIDs: courseID == 0 ? [] : [courseID], force: force))
    }
}

@_cdecl("beepbar_recordings_mark_seen")
public func beepbarRecordingsMarkSeen(_ engine: UnsafeMutableRawPointer?, _ courseID: Int64) -> Int32 {
    submit(to: engine) { courseID > 0 ? .recordings(.markSeen(courseID: courseID)) : nil }
}

@_cdecl("beepbar_recordings_set_done")
public func beepbarRecordingsSetDone(_ engine: UnsafeMutableRawPointer?, _ lessonID: UnsafePointer<CChar>?, _ done: Int32, _ leavesWatchlist: Int32) -> Int32 {
    submit(to: engine) {
        guard let id = EngineFactory.string(fromC: lessonID), let done = boolean(done), let leaves = boolean(leavesWatchlist) else { return nil }
        return .recordings(.setDone(lessonID: id, done, leavesWatchlist: leaves))
    }
}

/// Takes back the last tick of the lesson with the engine's own undo (#933): `set_done(0)` would mean that the student
/// unticked it, and playback would not complete it again.
@_cdecl("beepbar_recordings_undo_done")
public func beepbarRecordingsUndoDone(_ engine: UnsafeMutableRawPointer?, _ lessonID: UnsafePointer<CChar>?) -> Int32 {
    submit(to: engine) { EngineFactory.string(fromC: lessonID).map { .recordings(.undoDone(lessonID: $0)) } }
}

@_cdecl("beepbar_recordings_set_all_done")
public func beepbarRecordingsSetAllDone(_ engine: UnsafeMutableRawPointer?, _ courseID: Int64, _ done: Int32) -> Int32 {
    submit(to: engine) {
        guard courseID > 0, let done = boolean(done) else { return nil }
        return .recordings(.setAllDone(courseID: courseID, done))
    }
}

@_cdecl("beepbar_recordings_set_watchlisted")
public func beepbarRecordingsSetWatchlisted(_ engine: UnsafeMutableRawPointer?, _ lessonID: UnsafePointer<CChar>?, _ courseID: Int64, _ on: Int32) -> Int32 {
    submit(to: engine) {
        guard let id = EngineFactory.string(fromC: lessonID), courseID >= 0, let on = boolean(on) else { return nil }
        return .recordings(.setWatchlisted(lessonID: id, courseID: courseID == 0 ? nil : courseID, on))
    }
}

@_cdecl("beepbar_recordings_add_lesson")
public func beepbarRecordingsAddLesson(
    _ engine: UnsafeMutableRawPointer?, _ link: UnsafePointer<CChar>?, _ title: UnsafePointer<CChar>?, _ courseID: Int64
) -> Int32 {
    submit(to: engine) {
        // NULL is no title; bytes that are not UTF-8 are not.
        guard let link = EngineFactory.string(fromC: link), let title = title == nil ? "" : EngineFactory.string(fromC: title), courseID >= 0 else { return nil }
        return .recordings(.addLesson(link: link, title: title, courseID: courseID == 0 ? nil : courseID))
    }
}

@_cdecl("beepbar_recordings_delete_lesson")
public func beepbarRecordingsDeleteLesson(_ engine: UnsafeMutableRawPointer?, _ lessonID: UnsafePointer<CChar>?) -> Int32 {
    submit(to: engine) { EngineFactory.string(fromC: lessonID).map { .recordings(.deleteLesson(lessonID: $0)) } }
}

@_cdecl("beepbar_recordings_find_link")
public func beepbarRecordingsFindLink(_ engine: UnsafeMutableRawPointer?, _ lessonID: UnsafePointer<CChar>?) -> Int32 {
    submit(to: engine) { EngineFactory.string(fromC: lessonID).map { .recordings(.findLink(lessonID: $0)) } }
}

@_cdecl("beepbar_recordings_show_account")
public func beepbarRecordingsShowAccount(_ engine: UnsafeMutableRawPointer?) -> Int32 {
    submit(.recordings(.showAccount), to: engine)
}

@_cdecl("beepbar_recordings_set_email")
public func beepbarRecordingsSetEmail(_ engine: UnsafeMutableRawPointer?, _ email: UnsafePointer<CChar>?) -> Int32 {
    submit(to: engine) {
        guard let text = email == nil ? "" : EngineFactory.string(fromC: email) else { return nil }
        if text.allSatisfy(\.isWhitespace) { return .recordings(.setEmail(nil)) }
        return PolimiEmail(text).map { .recordings(.setEmail($0)) }
    }
}

@_cdecl("beepbar_recordings_forget_study_data")
public func beepbarRecordingsForgetStudyData(_ engine: UnsafeMutableRawPointer?) -> Int32 {
    submit(.recordings(.forgetStudyData), to: engine)
}

@_cdecl("beepbar_recordings_retry_study_deletion")
public func beepbarRecordingsRetryStudyDeletion(_ engine: UnsafeMutableRawPointer?) -> Int32 {
    submit(.recordings(.retryStudyDeletion), to: engine)
}

@_cdecl("beepbar_recordings_retry_session_deletion")
public func beepbarRecordingsRetrySessionDeletion(_ engine: UnsafeMutableRawPointer?) -> Int32 {
    submit(.recordings(.retrySessionDeletion), to: engine)
}

// MARK: Playback

@_cdecl("beepbar_playback_open")
public func beepbarPlaybackOpen(_ engine: UnsafeMutableRawPointer?, _ lessonID: UnsafePointer<CChar>?, _ courseID: Int64) -> Int32 {
    submit(to: engine) {
        guard let id = EngineFactory.string(fromC: lessonID), courseID >= 0 else { return nil }
        return .recordings(.play(lessonID: id, courseID: courseID == 0 ? nil : courseID))
    }
}

@_cdecl("beepbar_playback_report")
public func beepbarPlaybackReport(_ engine: UnsafeMutableRawPointer?, _ streamID: Int64, _ kind: Int32, _ position: Double, _ duration: Double) -> Int32 {
    submit(to: engine) {
        guard streamID > 0, let kind = PlaybackReport(rawValue: kind) else { return nil }
        // A negative or non-finite one is not known.
        return .recordings(.report(kind, streamID: UInt64(streamID), position: position, duration: duration > 0 ? duration : nil))
    }
}

@_cdecl("beepbar_playback_failed")
public func beepbarPlaybackFailed(_ engine: UnsafeMutableRawPointer?, _ streamID: Int64, _ cause: Int32, _ position: Double) -> Int32 {
    submit(to: engine) {
        guard streamID > 0, let cause = PlaybackFailureCause(rawValue: cause) else { return nil }
        return .recordings(.playbackFailed(cause, streamID: UInt64(streamID), position: position >= 0 ? position : nil))
    }
}

@_cdecl("beepbar_playback_set_audio")
public func beepbarPlaybackSetAudio(_ engine: UnsafeMutableRawPointer?, _ kind: Int32) -> Int32 {
    submit(to: engine) {
        switch kind {
        case 0: .recordings(.setAudio(nil))
        case 1: .recordings(.setAudio(.levelled))
        case 2: .recordings(.setAudio(.isolated))
        default: nil
        }
    }
}
