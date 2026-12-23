import Foundation
#if os(Windows)
import CWinFilesystem
#elseif os(macOS)
import CoreServices
#endif

/// Marks a file as downloaded from the internet, so that the system warns before running it: the
/// quarantine attribute on macOS, the mark of the web on Windows. Neither records where the file
/// came from, since a download URL can carry the token.
enum DownloadOriginMark {
    /// Throws where the volume cannot hold the mark.
    static func apply(to file: URL) throws {
#if os(Windows)
        guard var path = file.withUnsafeFileSystemRepresentation({ $0.flatMap { String(validatingCString: $0) } }) else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        path = path.replacingOccurrences(of: "/", with: "\\")
        if path.utf16.count >= 230, !path.hasPrefix("\\\\") { path = "\\\\?\\" + path }
        let wide = Array(path.utf16) + [0]
        guard wide.withUnsafeBufferPointer({ beepbar_mark_downloaded($0.baseAddress) }) == Int32(BEEPBAR_NTFS_OK) else {
            throw CocoaError(.fileWriteUnknown)
        }
#elseif os(macOS)
        let properties: [String: String] = [
            kLSQuarantineTypeKey as String: kLSQuarantineTypeOtherDownload as String,
            kLSQuarantineAgentNameKey as String: "BeepBar",
        ]
        try (file as NSURL).setResourceValue(properties, forKey: .quarantinePropertiesKey)
#endif
    }
}
