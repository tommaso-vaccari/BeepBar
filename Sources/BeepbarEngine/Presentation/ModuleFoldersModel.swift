import BeepbarCore
import Foundation

// MODULE_FOLDERS (#658): the open «Cartelle dei moduli» sheet. The texts are the Mac's (`ModuleDestinationsSheet`,
// app-only until #464: change both).
extension ReadModels {
    static func moduleFolders(_ s: EngineSnapshot) -> ReadModelJSON {
        let language = s.language
        return .document(generation: s.generation, [("sheet", s.moduleFolders.map { sheet in
            .object([
                ("courseId", .int(sheet.courseID)), ("isLoading", .bool(sheet.isLoading)), ("isWorking", .bool(sheet.isWorking)),
                ("canChange", .bool(s.moduleChangeRefusal { _ in true } == nil)), ("problem", .string(sheet.problem?.text(for: language))),
                ("modules", .array(sheet.rows.map { row in
                    .object([
                        ("moduleId", .int(row.moduleID)), ("name", .string(row.placeholder?.text(for: language) ?? row.name)), ("type", .string(row.moduleType)),
                        ("detail", .string(moduleDetail(row).text(for: language))), ("folder", .string(row.localFolder)), ("isAvailable", .bool(row.isAvailable)),
                    ])
                })),
                ("plan", sheet.plan.map { modulePlan($0, language) } ?? .null),
            ])
        } ?? .null)])
    }

    private static func moduleDetail(_ row: ModulePathRuleRow) -> BilingualText {
        row.isAvailable
            ? BilingualText("\(row.exposedFileCount) file esposti · \(row.trackedFileCount) tracciati",
                            "\(englishCount(row.exposedFileCount, "file", "files")) exposed · \(row.trackedFileCount) tracked")
            : BilingualText("\(row.trackedFileCount) file tracciati · \(row.localFolder ?? "")",
                            "\(englishCount(row.trackedFileCount, "tracked file", "tracked files")) · \(row.localFolder ?? "")")
    }

    private static func modulePlan(_ plan: ModuleMovePreview, _ language: AppLanguage) -> ReadModelJSON {
        // Stored as Moodle gave it, possibly empty.
        let name = plan.lastKnownName.isEmpty
            ? BilingualText("Modulo senza nome · ID \(plan.moduleID)", "Untitled module · ID \(plan.moduleID)").text(for: language) : plan.lastKnownName
        let moving = plan.changedFileCount, edited = plan.localModifiedCount, excluded = plan.excludedRemoteIDs.count, older = plan.ownerlessBaselineCount
        var notes: [BilingualText] = []
        if excluded > 0 {
            notes.append(BilingualText("\(excluded) file tracciati ma non esposti da Moodle restano nella posizione attuale.",
                                       "Left where they are: \(englishCount(excluded, "tracked file", "tracked files")) not exposed by Moodle."))
        }
        if older > 0 {
            notes.append(BilingualText("\(older) file storici senza modulo attribuibile non vengono spostati.",
                                       "Not moved: \(englishCount(older, "older file", "older files")) with no attributable module."))
        }
        let summary = BilingualText("\(moving) file da spostare; \(edited) con modifiche locali preservate.",
                                    "\(englishCount(moving, "file", "files")) to move; \(edited) with local changes preserved.")
        return .object([
            ("id", .string(plan.id.uuidString)), ("moduleId", .int(plan.moduleID)), ("name", .string(name)), ("folder", .string(plan.newFolder)),
            ("movingFiles", .int(moving)), ("summary", .string(summary.text(for: language))),
            ("notes", .array(notes.map { .string($0.text(for: language)) })),
        ])
    }
}
