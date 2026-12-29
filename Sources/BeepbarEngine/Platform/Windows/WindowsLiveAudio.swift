#if os(Windows)
import BeepbarCore
import Foundation

extension LiveAudioPlatform {
    /// ffmpeg.exe is next to BeepBar.exe, and only there is it looked for: never on `PATH`.
    public static func windows(directory: URL, program: URL? = Bundle.main.executableURL?.deletingLastPathComponent()) -> LiveAudioPlatform {
        let ffmpeg = program?.appendingPathComponent("ffmpeg.exe")
        return LiveAudioPlatform(
            ffmpeg: { ffmpeg.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil } },
            directory: directory,
            fetch: { url, range in
                do { return try await WindowsLectureTransport.fetch(url, range: range) } catch let refused as WindowsLectureTransport.Refused {
                    throw switch refused.status {
                    case 401, 403, 404, 410: LiveAudioFetchError.refused(refused.status)
                    case 429, 500...599: LiveAudioFetchError.unavailableNow(refused.status)
                    default: LiveAudioFetchError.unexpected
                    }
                }
            },
            run: { try await WindowsProgram.run($0, $1, in: $2) },
            serve: { try WindowsLoopbackServer($0) })
    }
}
#endif
