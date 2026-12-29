#if os(Windows)
import Foundation
import WinSDK

/// Runs a helper program without a window and ends with it: on cancellation, after the time limit, and when BeepBar
/// itself goes, however it goes (the job object).
public enum WindowsProgram {
    /// A segment takes about a second: after a minute the program is stuck.
    public static let timeLimit: TimeInterval = 60

    /// Closed by Windows with the process, and with it every program in it.
    nonisolated(unsafe) private static let job: HANDLE? = {
        guard let job = CreateJobObjectW(nil, nil) else { return nil }
        var limits = JOBOBJECT_EXTENDED_LIMIT_INFORMATION()
        limits.BasicLimitInformation.LimitFlags = DWORD(JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE)
        guard SetInformationJobObject(job, JobObjectExtendedLimitInformation, &limits, DWORD(MemoryLayout.size(ofValue: limits))) else {
            CloseHandle(job)
            return nil
        }
        return job
    }()

    private final class Running: @unchecked Sendable {
        private let lock = NSLock()
        private var process: HANDLE?
        private var isCancelled = false
        /// False when it was cancelled before it began.
        func began(_ handle: HANDLE) -> Bool { lock.withLock { process = handle; return !isCancelled } }
        func ended() -> Bool { lock.withLock { process = nil; return isCancelled } }
        func cancel() {
            lock.withLock {
                isCancelled = true
                if let process { TerminateProcess(process, 1) }
            }
        }
    }

    public static func run(_ program: URL, _ arguments: [String], in folder: URL, timeLimit: TimeInterval = timeLimit) async throws {
        try Task.checkCancellation()
        let running = Running()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                // Its own thread: it sleeps until the program ends, and must not take one from the pool meanwhile.
                let thread = Thread { continuation.resume(with: Result { try runAndWait(program, arguments, folder, timeLimit, running) }) }
                thread.stackSize = 256 * 1024
                thread.start()
            }
        } onCancel: { running.cancel() }
    }

    private static func runAndWait(_ program: URL, _ arguments: [String], _ folder: URL, _ timeLimit: TimeInterval, _ running: Running) throws {
        guard let job else { throw ProgramFailed() }
        let path = program.withUnsafeFileSystemRepresentation { String(cString: $0!) }.replacingOccurrences(of: "/", with: "\\")
        let directory = folder.withUnsafeFileSystemRepresentation { String(cString: $0!) }.replacingOccurrences(of: "/", with: "\\")
        var command = Array(commandLine([path] + arguments).utf16) + [0]
        var startup = STARTUPINFOW()
        startup.cb = DWORD(MemoryLayout.size(ofValue: startup))
        var process = PROCESS_INFORMATION()
        let created = path.withCString(encodedAs: UTF16.self) { path in
            directory.withCString(encodedAs: UTF16.self) { directory in
                CreateProcessW(path, &command, nil, nil, false, DWORD(CREATE_NO_WINDOW | CREATE_SUSPENDED), nil, directory, &startup, &process)
            }
        }
        guard created, let handle = process.hProcess, let thread = process.hThread else { throw ProgramFailed() }
        defer { CloseHandle(thread); CloseHandle(handle) }
        // Suspended until it is in the job: it cannot outlive BeepBar.
        guard AssignProcessToJobObject(job, handle), running.began(handle) else {
            TerminateProcess(handle, 1)
            if running.ended() { throw CancellationError() }
            throw ProgramFailed()
        }
        ResumeThread(thread)
        let ended = WaitForSingleObject(handle, DWORD(timeLimit * 1000)) == WAIT_OBJECT_0
        if !ended { TerminateProcess(handle, 1) }
        // Its files are free only once it is really gone.
        WaitForSingleObject(handle, 5_000)
        if running.ended() { throw CancellationError() }
        var code: DWORD = 1
        guard ended, GetExitCodeProcess(handle, &code), code == 0 else { throw ProgramFailed() }
    }

    /// As `CommandLineToArgvW` and the C runtime read it back.
    static func commandLine(_ arguments: [String]) -> String {
        arguments.map { argument in
            guard argument.isEmpty || argument.contains(where: { " \t\"\n".contains($0) }) else { return argument }
            var (quoted, backslashes) = ("\"", 0)
            for character in argument {
                if character == "\\" { backslashes += 1; continue }
                quoted += String(repeating: "\\", count: character == "\"" ? backslashes * 2 + 1 : backslashes)
                backslashes = 0
                quoted.append(character)
            }
            return quoted + String(repeating: "\\", count: backslashes * 2) + "\""
        }.joined(separator: " ")
    }
}
#endif
