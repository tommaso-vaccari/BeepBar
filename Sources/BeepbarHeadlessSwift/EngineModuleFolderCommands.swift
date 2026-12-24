// «Cartelle dei moduli» (#658), over the engine's module folders slice (#460). Same precedence as EngineCommands.swift.
// The sheet, its rules and its plan are in MODULE_FOLDERS.

import BeepbarEngine
import Foundation

@_cdecl("beepbar_module_folders_open")
public func beepbarModuleFoldersOpen(_ engine: UnsafeMutableRawPointer?, _ courseID: Int64) -> Int32 {
    submit(.openModuleFolders(courseID: courseID), to: engine)
}

@_cdecl("beepbar_module_folders_preview")
public func beepbarModuleFoldersPreview(_ engine: UnsafeMutableRawPointer?, _ moduleID: Int64, _ folder: UnsafePointer<CChar>?) -> Int32 {
    submit(to: engine) {
        // NULL is Moodle's layout; bytes that are not UTF-8 are not.
        guard let folder else { return .previewModuleFolder(moduleID: moduleID, folder: nil) }
        return EngineFactory.string(fromC: folder).map { .previewModuleFolder(moduleID: moduleID, folder: $0) }
    }
}

@_cdecl("beepbar_module_folders_apply")
public func beepbarModuleFoldersApply(_ engine: UnsafeMutableRawPointer?, _ planID: UnsafePointer<CChar>?) -> Int32 {
    submit(to: engine) { EngineFactory.string(fromC: planID).flatMap { UUID(uuidString: $0) }.map { .applyModuleFolder(planID: $0) } }
}

@_cdecl("beepbar_module_folders_delete_rule")
public func beepbarModuleFoldersDeleteRule(_ engine: UnsafeMutableRawPointer?, _ moduleID: Int64) -> Int32 {
    submit(.deleteModuleRule(moduleID: moduleID), to: engine)
}

@_cdecl("beepbar_module_folders_close")
public func beepbarModuleFoldersClose(_ engine: UnsafeMutableRawPointer?) -> Int32 {
    submit(.closeModuleFolders, to: engine)
}
