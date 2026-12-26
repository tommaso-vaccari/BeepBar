import BeepbarCore
import Foundation

// ORGANIZE (#658): the open «Organizza le cartelle» sheet. The trees, the summary and the notes are the Mac's
// (`CourseOrganizeDecisions`, app-only until #464: change both). One difference: inside a folder of «Dopo» the
// files follow Core's order, by destination. The Mac sorts all of them by their old path first, which costs a
// localized comparison per file and shows at most three of them.
extension ReadModels {
    /// Files listed per folder of «Dopo»; `more` counts the rest.
    static let organizeFilesPerFolder = 3

    static func organize(_ s: EngineSnapshot) -> ReadModelJSON {
        .document(generation: s.generation, [("sheet", s.organize.map { organizeSheet($0, s) } ?? .null)])
    }

    private static func organizeSheet(_ sheet: OrganizeSnapshot, _ s: EngineSnapshot) -> ReadModelJSON {
        let hasModules = !sheet.moduleNames.isEmpty
        return .object([
            ("courseId", .int(sheet.courseID)), ("step", .string(organizeStep(sheet.step))),
            ("current", .string(sheet.current.rawValue)), ("target", .string(sheet.target.rawValue)),
            ("choices", .array([CourseLayout.module, .week, .webeep].map { layout in
                .object([
                    ("layout", .string(layout.rawValue)), ("isCurrent", .bool(layout == sheet.current)),
                    ("isRecommended", .bool(layout == .module && sheet.current != .module)),
                    ("isEnabled", .bool(!sheet.isLoading && sheet.canPlan && (layout != .module || hasModules))),
                ])
            })),
            ("moduleNames", .array(sheet.moduleNames.map { .string($0) })), ("moveEditedFiles", .bool(sheet.moveEditedFiles)),
            ("isLoading", .bool(sheet.isLoading)), ("problem", .string(sheet.problem?.text(for: s.language))),
            ("plan", sheet.plan.map { organizePlan($0, id: sheet.planID, courseFolder: sheet.folder, platform: MoodleSite.site(id: s.settings.moodleSite).platformName, language: s.language) } ?? .null),
            ("canApply", .bool(sheet.step == .preview && !sheet.isLoading && sheet.plan != nil)),
            ("movedFiles", .int(sheet.movedFiles)), ("previous", .string(sheet.previous?.rawValue)), ("isCommitted", .bool(sheet.isCommitted)),
        ])
    }

    private static func organizeStep(_ step: OrganizeStep) -> String {
        switch step {
        case .choose: "choose"
        case .preview: "preview"
        case .moving: "moving"
        case .done: "done"
        }
    }

    private static func organizePlan(_ plan: CourseLayoutPreview, id: UInt64, courseFolder: String, platform: String, language: AppLanguage) -> ReadModelJSON {
        // The files directly in the course folder are grouped under its own name.
        let root = splitPath(courseFolder).name
        let prefix = courseFolder + "/"
        func place(_ path: RelativePath) -> (folder: String, name: String) {
            let inside = path.value.hasPrefix(prefix) ? path.value.dropFirst(prefix.count) : path.value[...]
            guard let first = inside.firstIndex(of: "/") else { return (root, String(inside)) }
            return (String(inside[..<first]), String(inside[inside.index(after: inside.lastIndex(of: "/")!)...]))
        }
        var before: [String: Int] = [:]
        var after: [String: (count: Int, shown: [(name: String, moved: Bool)])] = [:]
        func add(_ path: RelativePath, moved: Bool) {
            let (folder, name) = place(path)
            after[folder, default: (0, [])].count += 1
            if after[folder]!.shown.count < organizeFilesPerFolder { after[folder]!.shown.append((name, moved)) }
        }
        // The moved files first: they are what the student looks for.
        for file in plan.files {
            before[place(file.oldPath).folder, default: 0] += 1
            add(file.newPath, moved: true)
        }
        for path in plan.unmoved {
            before[place(path).folder, default: 0] += 1
            add(path, moved: false)
        }
        func ordered(_ names: some Sequence<String>) -> [String] { names.sorted { $0.localizedStandardCompare($1) == .orderedAscending } }
        return .object([
            ("id", .int(Int64(id))), ("layout", .string(plan.layout.rawValue)),
            ("movingFiles", .int(plan.files.count)), ("trackedFiles", .int(plan.trackedCount)),
            ("summary", .string(organizeSummary(plan).text(for: language))),
            ("notes", .array(organizeNotes(plan, platform: platform).map { .string($0.text(for: language)) })),
            ("before", .array(ordered(before.keys).map { .object([("name", .string($0)), ("count", .int(before[$0]!))]) })),
            ("after", .array(ordered(after.keys).map { name in
                let group = after[name]!
                return .object([
                    ("name", .string(name)), ("count", .int(group.count)),
                    ("files", .array(group.shown.map { .object([("name", .string($0.name)), ("isMoved", .bool($0.moved))]) })),
                    ("more", .int(group.count - group.shown.count)),
                ])
            })),
        ])
    }

    private static func organizeSummary(_ plan: CourseLayoutPreview) -> BilingualText {
        let moving = plan.files.count, all = englishCount(plan.trackedCount, "file", "files")
        return moving == 0
            ? BilingualText("Nessuno dei \(plan.trackedCount) file cambia cartella. I file restano tutti sincronizzati.",
                            "None of the \(all) change folder. They all stay synced.")
            : BilingualText("\(moving) di \(plan.trackedCount) file cambiano cartella. Nessun file viene riscaricato e restano tutti sincronizzati.",
                            "\(moving) of \(all) change folder. Nothing is downloaded again and they all stay synced.")
    }

    private static func organizeNotes(_ plan: CourseLayoutPreview, platform: String) -> [BilingualText] {
        var notes: [BilingualText] = []
        let waiting = plan.waitingForAChoice.count, kept = plan.keptEdited.count
        if waiting > 0 {
            notes.append(BilingualText("\(waiting) file aspettano una tua scelta in «Da risolvere» e restano dove sono.",
                                       "\(englishCount(waiting, "file is", "files are")) waiting for your choice in “To resolve” and stay where \(waiting == 1 ? "it is" : "they are")."))
        }
        if kept > 0 {
            notes.append(BilingualText("\(kept) file con le tue note restano dove sono.",
                                       "\(englishCount(kept, "file", "files")) with your notes stay where \(kept == 1 ? "it is" : "they are")."))
        }
        if plan.datesDoNotSeparateWeeks {
            notes.append(BilingualText("Le date su \(platform) non distinguono le settimane di questo corso: molti file finiscono nella stessa cartella.",
                                       "The dates on \(platform) don't tell this course's weeks apart: many files end up in the same folder."))
        }
        return notes
    }
}
