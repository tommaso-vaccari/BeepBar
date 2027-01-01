import BeepbarCore
import Foundation

// The files of the enabled courses while Home is on screen (the Mac's `refreshHomeCourseMaterials`): Home's new
// and recent files need the paths and the exclusions that only a listing has. The courses without a listing are
// read one after the other and published together. A run drops the listings of the pages that are not open, so
// they are read again at its end if Home is still there. Nothing runs while Home is hidden. A host that reads
// Home by itself keeps its listings (`EnginePlatform.dropsListingsAfterRun`).

struct HomeMaterialsRuntime {
    /// What a read is for. Another account, root or set of courses makes it a different read.
    struct Request: Equatable {
        var epoch: UInt64
        var courses: [Int64]
    }

    var visible = false
    /// The read going on; `nil` once it ended or was cancelled.
    var reading: Request?
    var serial: UInt64 = 0
    /// The last task, kept until it returns: the next read starts after it.
    var task: Task<Void, Never>?
    /// The read that failed is not tried again until Home appears again or a run ends.
    var failed: Request?
    /// The choice being resolved: its course is read again once it ends.
    var resolving: PendingChoice?
    /// The refresh of the course list is renaming a folder.
    var renaming = false
}

extension BeepbarEngine {
    /// `.showHome`. `publish` starts or cancels the read.
    func showHome(_ visible: Bool) {
        homeMaterials.visible = visible
        if visible { homeMaterials.failed = nil }
    }

    /// Called by `publish`, where everything the read depends on ends up.
    func reconcileHomeMaterials() {
        if let id = state.choices.resolvingID {
            homeMaterials.resolving = homeMaterials.resolving ?? state.choices.items.first { $0.id == id }
        } else if let choice = homeMaterials.resolving {
            // It may have added, moved or replaced a file.
            homeMaterials.resolving = nil
            if let id = choice.courseID { filesMoved(id) } else { dropListingsAfterRun(); refreshOpenMaterials() }
        }
        let wanted = homeMaterialsRequest
        if let reading = homeMaterials.reading, reading != wanted { cancelHomeRead() }
        guard homeMaterials.reading == nil, let wanted, wanted != homeMaterials.failed,
              let store = platform.materials, let (rootID, rootPath) = authorizedRoot else { return }
        homeMaterials.reading = wanted
        homeMaterials.serial += 1
        let serial = homeMaterials.serial
        let previous = homeMaterials.task
        intake.beginWork()
        homeMaterials.task = Task { [weak self, intake] in
            defer { intake.endWork() }
            await previous?.value
            var files: [Int64: MaterialsListing]? = [:]
            do {
                for id in wanted.courses {
                    try Task.checkCancellation()
                    guard self != nil else { return }
                    files?[id] = try await store.listing(courseID: id, rootID: rootID, rootPath: rootPath)
                }
            } catch { files = nil }
            await self?.finishHomeRead(files, serial: serial)
        }
    }

    /// The courses to read now; `nil` when there are none or when the folder is needed by something else. The
    /// page of a course, a file action, a sync and every move of folders come first: they take the same
    /// `RootOperationGate`, and what was read before a change must not be shown after it.
    private var homeMaterialsRequest: HomeMaterialsRuntime.Request? {
        guard homeMaterials.visible, !state.isShutDown, !intake.isShuttingDown, !state.sync.isActive, state.courseFilesRefusal == nil,
              !state.materials.isBusy, state.materials.loadingCourseID == nil, !state.choices.isBusy, !isChangingCourseFolders,
              state.moduleFolders?.isWorking != true, !courseRuntime.adoptingRoot, !homeMaterials.renaming else { return nil }
        let courses = state.courses.courses.map(\.id).filter {
            state.settings.enabledCourses.contains($0) && state.materials.files[$0] == nil && $0 != materialsRuntime.openCourseID
        }
        return courses.isEmpty ? nil : .init(epoch: materialsRuntime.epoch, courses: courses.sorted())
    }

    /// Before a rename of `restoreScopes`, which would otherwise wait for one course after the other. The
    /// `publish` at the end of the refresh starts the read again.
    func pauseHomeRead() {
        homeMaterials.renaming = true
        cancelHomeRead()
    }

    private func cancelHomeRead() {
        homeMaterials.task?.cancel()
        homeMaterials.reading = nil
        homeMaterials.serial += 1
    }

    /// `files` is `nil` when a listing failed. A cancelled read has an older serial. Listings are only added,
    /// never replaced: a page or an action that ran meanwhile cancelled this read through `publish`.
    private func finishHomeRead(_ files: [Int64: MaterialsListing]?, serial: UInt64) {
        guard serial == homeMaterials.serial, !state.isShutDown else { return }
        let request = homeMaterials.reading
        homeMaterials.reading = nil
        homeMaterials.task = nil
        guard let files else {
            homeMaterials.failed = request
            platform.log.log(.info, "the files for Home could not be read")
            return
        }
        for (id, listing) in files where state.materials.files[id] == nil { state.materials.store(listing, for: id) }
        publish([.status], rejection: nil)
    }

    /// The end of a run, or of a choice of an unknown course: a listing of before it would hide what changed.
    func dropListingsAfterRun() {
        homeMaterials.failed = nil
        // Not inferred from a first `.showHome`: a course page left before Home ever appeared would keep, past a
        // run, a listing that hides the new files from News and the tray (#744).
        guard platform.dropsListingsAfterRun else { return }
        let open = materialsRuntime.openCourseID
        for id in state.materials.files.keys where id != open { state.materials.drop(id) }
    }

    /// Shutdown: `publish` starts no other read once the intake is closed.
    func stopHomeMaterials() async {
        cancelHomeRead()
        await homeMaterials.task?.value
    }
}
