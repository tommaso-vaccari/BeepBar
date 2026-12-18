import BeepbarEngine
import Foundation
import Testing

/// `LoginCallback.parse` against the original `WeBeepAuthenticationController.token(from:)`,
/// copied verbatim below as the oracle.
struct LoginCallbackTests {
    private func oracleToken(from callback: URL) -> String? {
        let prefix = "moodlemobile://token="
        let encoded = callback.absoluteString.hasPrefix(prefix)
            ? String(callback.absoluteString.dropFirst(prefix.count))
            : URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "token" })?.value
        guard let encoded, encoded.utf8.count <= 32_768,
              let payload = encoded.removingPercentEncoding,
              let data = Data(base64Encoded: payload, options: .ignoreUnknownCharacters),
              let decoded = String(data: data, encoding: .utf8) else { return nil }
        let fields = decoded.components(separatedBy: ":::")
        guard (fields.count == 2 || fields.count == 3), fields.allSatisfy({ !$0.isEmpty }) else { return nil }
        return fields[1]
    }

    private func b64(_ s: String) -> String { Data(s.utf8).base64EncodedString() }

    private var corpus: [String] {
        var urls: [String] = []
        let payloads = [
            "site:::tok", "site:::tok:::private", "a:::b:::c:::d", "only", ":::tok", "site:::", "site:::tok:::", ":::", "",
            "site::::tok", "sité:::tökén", "a:::b\n", "a:::\u{1F600}",
        ]
        for p in payloads {
            let e = b64(p)
            urls.append("moodlemobile://token=\(e)")
            urls.append("https://example.org/cb?token=\(e)")
            urls.append("https://example.org/cb?x=1&token=\(e)&y=2")
            urls.append("moodlemobile://token=\(e.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? e)")
            urls.append("https://example.org/cb?token=\(e.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? e)")
        }
        let good = b64("site:::tok")
        urls += [
            "moodlemobile://token=", "moodlemobile://token", "moodlemobile://", "https://example.org/cb", "https://example.org/cb?token=",
            "https://example.org/cb?TOKEN=\(good)", "MOODLEMOBILE://token=\(good)", "moodlemobile://token=\(good)#frag",
            "moodlemobile://token=@@\(good)!!", "moodlemobile://token=\(good.dropLast(2))", "moodlemobile://token=!!!!",
            "moodlemobile://token=%ZZ", "moodlemobile://token=\(good)%0A", "moodlemobile://token=%20\(good)",
            "moodlemobile://token=\(good)&token=other", "https://example.org/cb?token=\(good)&token=\(b64("s:::two"))",
            "https://example.org/cb?token=a+b", "moodlemobile://token=\(b64("a:::b"))==", "moodlemobile://token=\(b64("a:::b"))====",
        ]
        // The 32 KiB limit, counted on the encoded text.
        for count in [32_767, 32_768, 32_769, 40_000] {
            urls.append("moodlemobile://token=" + String(repeating: "A", count: count))
            let body = "s:::" + String(repeating: "x", count: max(0, (count / 4) * 3 - 8))
            urls.append("moodlemobile://token=\(b64(body))")
            urls.append("https://example.org/cb?token=\(b64(body))")
        }
        return urls
    }

    @Test func matchesTheOriginalOverTheCorpus() throws {
        var accepted = 0
        for string in corpus {
            guard let url = URL(string: string) else { continue }
            #expect(LoginCallback.parse(url) == oracleToken(from: url), "\(string.prefix(80))")
            if oracleToken(from: url) != nil { accepted += 1 }
        }
        #expect(accepted > 10, "the corpus must exercise accepted callbacks too")
    }

    /// The limit counts the raw suffix after `moodlemobile://token=`, and for `?token=` the decoded
    /// query value; the payload is padded with characters base64 decoding ignores.
    @Test func theLimitIsExactlyThirtyTwoKiB() throws {
        let good = b64("site:::tok")
        func padded(to count: Int) -> String { String(repeating: ".", count: count - good.utf8.count) + good }
        for (count, accepted) in [(32_768, true), (32_769, false)] {
            let value = padded(to: count)
            #expect(value.utf8.count == count)
            let scheme = try #require(URL(string: "moodlemobile://token=\(value)"))
            let query = try #require(URL(string: "https://example.org/cb?token=\(value)"))
            #expect(LoginCallback.parse(scheme) == (accepted ? "tok" : nil), "scheme form, \(count)")
            #expect(LoginCallback.parse(query) == (accepted ? "tok" : nil), "query form, \(count)")
            #expect(LoginCallback.parse(scheme) == oracleToken(from: scheme))
            #expect(LoginCallback.parse(query) == oracleToken(from: query))
        }
    }

    @Test func knownAnswers() throws {
        let good = b64("site:::tok:::private")
        #expect(LoginCallback.parse(try #require(URL(string: "moodlemobile://token=\(good)"))) == "tok")
        #expect(LoginCallback.parse(try #require(URL(string: "https://example.org/cb?token=\(good)"))) == "tok")
        #expect(LoginCallback.parse(try #require(URL(string: "moodlemobile://token=\(b64("a:::b:::c:::d"))"))) == nil)
        #expect(LoginCallback.parse(try #require(URL(string: "moodlemobile://token=\(b64("a:::"))"))) == nil)
    }
}
