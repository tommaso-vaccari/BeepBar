#if os(Windows)
import Foundation
import FoundationNetworking
import Testing
@testable import BeepbarCore

struct WindowsHTTPResultTests {
    /// The time limit is for the whole answer, however often a byte of it comes.
    @Test func aRequestThatNeverEndsIsCancelled() async {
        await #expect(throws: URLError(.timedOut)) {
            try await WindowsWebexTransport.withinLimit(sleep: { #expect($0 == .seconds(30)) }) {
                let (never, _) = AsyncStream<Void>.makeStream()
                for await _ in never {}
                try Task.checkCancellation()
            }
        }
        #expect(await (try? WindowsWebexTransport.withinLimit { 1 }) == 1)
    }

    /// The page of an error or of a redirect is larger than a small piece of a lecture: its status still counts.
    @Test func aPieceOfALectureSaysWhyItWasRefused() async throws {
        let transport = FixtureHTTPTransport { request in
            let path = request.url!.path
            let status = path == "/moved" ? 302 : path == "/there" ? 206 : Int(path.dropFirst()) ?? 0
            let headers = status == 302 ? ["Location": "/there"] : path == "/there" ? ["Content-Range": "bytes 0-99/5000"] : [:]
            return (HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!, Data(repeating: 1, count: status == 206 && path == "/there" ? 100 : 5_000))
        }
        let piece = AudioEnhancement.ByteRangeLecture.Span(offset: 0, length: 100)
        let (data, url) = try await WindowsLectureTransport.fetch(URL(string: "https://example.invalid/moved")!, range: piece, using: transport)
        #expect(data.count == 100 && url.path == "/there")
        for status in [403, 503, 206] {
            var refused: Int?
            do { _ = try await WindowsLectureTransport.fetch(URL(string: "https://example.invalid/\(status)")!, range: piece, using: transport) }
            catch let error as WindowsLectureTransport.Refused { refused = error.status }
            #expect(refused == status)
        }
    }

    /// Bytes of another place in the recording are not the piece asked for.
    @Test(arguments: [nil, "bytes 100-199/5000", "bytes 0-999/5000", "bytes */5000"])
    func aPieceThatStartsElsewhereIsRefused(contentRange: String?) async {
        let transport = FixtureHTTPTransport { request in
            (HTTPURLResponse(url: request.url!, statusCode: 206, httpVersion: nil, headerFields: contentRange.map { ["Content-Range": $0] } ?? [:])!, Data(repeating: 1, count: 100))
        }
        await #expect(throws: WindowsLectureTransport.Refused.self) {
            _ = try await WindowsLectureTransport.fetch(URL(string: "https://example.invalid/piece")!, range: .init(offset: 0, length: 100), using: transport)
        }
    }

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
