#if os(Windows)
import Foundation
import FoundationNetworking
import Testing
@testable import BeepbarCore

struct WindowsHTTPResultTests {
    /// `RemoteDownloader` turns `.badServerResponse` into "unexpected redirect". No WinHTTP or
    /// Win32 result may map to it, or an unrelated failure would be reported as a redirect.
    @Test func noResultIsReportedAsARedirect() {
        for code in UInt32(0)...UInt32(13_000) {
            #expect(WindowsHTTPResult.error(for: code)?.code != .badServerResponse, "code \(code)")
        }
    }

    /// Malformed responses stay distinct from connectivity, and known failures keep their meaning.
    @Test func mapsKnownResults() {
        #expect(WindowsHTTPResult.error(for: 0) == nil)
        #expect(WindowsHTTPResult.error(for: 12152)?.code == .cannotParseResponse)
        #expect(WindowsHTTPResult.error(for: 50)?.code == .cannotParseResponse)
        #expect(WindowsHTTPResult.error(for: 12002)?.code == .timedOut)
        #expect(WindowsHTTPResult.error(for: 12031)?.code == .networkConnectionLost)
        #expect(WindowsHTTPResult.error(for: 12175)?.code == .secureConnectionFailed)
        #expect(WindowsHTTPResult.error(for: 995)?.code == .cancelled)
    }
}
#endif
