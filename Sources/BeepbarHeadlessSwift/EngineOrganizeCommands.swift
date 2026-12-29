// «Organizza le cartelle» (#658), over the engine's organize slice (#460). Same precedence as EngineCommands.swift.
// The sheet, its plan and how the move goes are in ORGANIZE.

import BeepbarCore
import BeepbarEngine
import Foundation

@_cdecl("beepbar_organize_open")
public func beepbarOrganizeOpen(_ engine: UnsafeMutableRawPointer?, _ courseID: Int64, _ restore: Int32) -> Int32 {
    submit(to: engine) { boolean(restore).map { .openOrganize(courseID: courseID, restore: $0) } }
}

@_cdecl("beepbar_organize_preview")
public func beepbarOrganizePreview(_ engine: UnsafeMutableRawPointer?, _ layout: Int32, _ moveEditedFiles: Int32) -> Int32 {
    submit(to: engine) {
        // BEEPBAR_LAYOUT_WEBEEP, _MODULE and _WEEK.
        let layouts: [CourseLayout] = [.webeep, .module, .week]
        guard layouts.indices.contains(Int(layout)), let moveEdited = boolean(moveEditedFiles) else { return nil }
        return .previewOrganize(layouts[Int(layout)], moveEditedFiles: moveEdited)
    }
}

@_cdecl("beepbar_organize_back")
public func beepbarOrganizeBack(_ engine: UnsafeMutableRawPointer?) -> Int32 {
    submit(.backOrganize, to: engine)
}

@_cdecl("beepbar_organize_apply")
public func beepbarOrganizeApply(_ engine: UnsafeMutableRawPointer?, _ planID: Int64) -> Int32 {
    submit(to: engine) { planID > 0 ? .applyOrganize(planID: UInt64(planID)) : nil }
}

@_cdecl("beepbar_organize_close")
public func beepbarOrganizeClose(_ engine: UnsafeMutableRawPointer?) -> Int32 {
    submit(.closeOrganize, to: engine)
}
