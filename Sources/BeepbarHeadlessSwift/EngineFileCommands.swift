// The files of a course (#658), over the engine's materials slice (#460). Same precedence as EngineCommands.swift.
// The outcome of an action, and what undoes it, are in COURSE.materials.

import BeepbarEngine
import Foundation

/// 0: no course page is on screen any more.
@_cdecl("beepbar_course_show_files")
public func beepbarCourseShowFiles(_ engine: UnsafeMutableRawPointer?, _ courseID: Int64) -> Int32 {
    submit(.showMaterials(courseID: courseID == 0 ? nil : courseID), to: engine)
}

@_cdecl("beepbar_home_show")
public func beepbarHomeShow(_ engine: UnsafeMutableRawPointer?, _ visible: Int32) -> Int32 {
    submit(to: engine) { boolean(visible).map { .showHome($0) } }
}

@_cdecl("beepbar_course_set_list_visible")
public func beepbarCourseSetListVisible(_ engine: UnsafeMutableRawPointer?, _ visible: Int32) -> Int32 {
    submit(to: engine) { boolean(visible).map { .setCourseListVisible($0) } }
}

/// `course_id` 0: What's New (#933).
@_cdecl("beepbar_news_mark_seen")
public func beepbarNewsMarkSeen(_ engine: UnsafeMutableRawPointer?, _ courseID: Int64) -> Int32 {
    submit(to: engine) { courseID >= 0 ? .markFileNewsSeen(courseID: courseID == 0 ? nil : courseID) : nil }
}

@_cdecl("beepbar_course_set_color")
public func beepbarCourseSetColor(_ engine: UnsafeMutableRawPointer?, _ courseID: Int64, _ hueIndex: Int32) -> Int32 {
    submit(.setCourseColor(id: courseID, hue: Int(hueIndex)), to: engine)
}

@_cdecl("beepbar_course_reset_colors")
public func beepbarCourseResetColors(_ engine: UnsafeMutableRawPointer?) -> Int32 {
    submit(.resetCourseColors, to: engine)
}

@_cdecl("beepbar_course_load_image")
public func beepbarCourseLoadImage(_ engine: UnsafeMutableRawPointer?, _ courseID: Int64) -> Int32 {
    submit(.loadCourseImage(id: courseID), to: engine)
}

/// Not a command: it answers at once, from what the engine has.
@_cdecl("beepbar_course_take_image")
public func beepbarCourseTakeImage(
    _ engine: UnsafeMutableRawPointer?, _ courseID: Int64, _ outBytes: UnsafeMutablePointer<UnsafeMutableRawPointer?>?, _ outCount: UnsafeMutablePointer<Int64>?
) -> Int32 {
    outBytes?.pointee = nil
    outCount?.pointee = 0
    guard let outBytes, let outCount, let handle = engineHandle(engine) else { return EngineStatus.invalidArgument.rawValue }
    if handle.gate.isInsideCallback() { return EngineStatus.state.rawValue }
    guard courseID > 0 else { return EngineStatus.invalidArgument.rawValue }
    guard let image = handle.engine.takeCourseImage(courseID) else { return EngineStatus.notFound.rawValue }
    guard let buffer = copyOutBuffer(image) else { return EngineStatus.internalError.rawValue }
    outBytes.pointee = buffer
    outCount.pointee = Int64(image.count)
    return EngineStatus.ok.rawValue
}

private func change(
    _ engine: UnsafeMutableRawPointer?, _ courseID: Int64, _ fileID: UnsafePointer<CChar>?, _ change: () -> MaterialChange?
) -> Int32 {
    submit(to: engine) {
        guard let id = EngineFactory.string(fromC: fileID), let change = change() else { return nil }
        return .changeMaterial(courseID: courseID, id: id, change)
    }
}

@_cdecl("beepbar_file_rename")
public func beepbarFileRename(
    _ engine: UnsafeMutableRawPointer?, _ courseID: Int64, _ fileID: UnsafePointer<CChar>?, _ name: UnsafePointer<CChar>?, _ extensionConfirmed: Int32
) -> Int32 {
    change(engine, courseID, fileID) {
        guard let name = EngineFactory.string(fromC: name), let confirmed = boolean(extensionConfirmed) else { return nil }
        return .rename(name, extensionConfirmed: confirmed)
    }
}

@_cdecl("beepbar_file_move")
public func beepbarFileMove(
    _ engine: UnsafeMutableRawPointer?, _ courseID: Int64, _ fileID: UnsafePointer<CChar>?, _ folder: UnsafePointer<CChar>?
) -> Int32 {
    change(engine, courseID, fileID) { EngineFactory.string(fromC: folder).map { .move(toFolder: $0) } }
}

@_cdecl("beepbar_file_trash")
public func beepbarFileTrash(_ engine: UnsafeMutableRawPointer?, _ courseID: Int64, _ fileID: UnsafePointer<CChar>?) -> Int32 {
    change(engine, courseID, fileID) { .trash }
}

@_cdecl("beepbar_file_download_again")
public func beepbarFileDownloadAgain(_ engine: UnsafeMutableRawPointer?, _ courseID: Int64, _ fileID: UnsafePointer<CChar>?) -> Int32 {
    change(engine, courseID, fileID) { .downloadAgain }
}

@_cdecl("beepbar_file_undo")
public func beepbarFileUndo(_ engine: UnsafeMutableRawPointer?) -> Int32 {
    submit(.undoMaterialChange, to: engine)
}

/// The entry is looked up by file and revision: a newer one that arrived after the host drew its page stays pending.
@_cdecl("beepbar_file_excluded_update_shown")
public func beepbarFileExcludedUpdateShown(
    _ engine: UnsafeMutableRawPointer?, _ fileID: UnsafePointer<CChar>?, _ revision: UnsafePointer<CChar>?
) -> Int32 {
    submit(to: engine) {
        guard let id = EngineFactory.string(fromC: fileID), let revision = EngineFactory.string(fromC: revision) else { return nil }
        let pending = engineHandle(engine)?.engine.snapshot().sync.excludedUpdates ?? []
        return .acknowledgeExcludedUpdates(pending.filter { $0.remoteID == id && $0.revision == revision })
    }
}
