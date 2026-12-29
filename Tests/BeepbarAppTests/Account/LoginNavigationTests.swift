import BeepbarCore
import Foundation
import Testing
@testable import BeepbarApp

/// Login pages of many universities load in the sign-in window: only its main frame may sign in (#823).
struct LoginNavigationTests {
    private typealias Phase = LoginNavigation.Phase
    private static let token = URL(string: "moodlemobile://token=eA==")!

    private func decide(_ address: String, main: Bool?, _ phase: Phase = .signingIn, site: MoodleSite = .polimi) -> LoginNavigation {
        LoginNavigation.decide(URL(string: address)!, isMainFrame: main, phase: phase, site: site)
    }

    @Test func onlyTheMainFrameLands() throws {
        let other = try #require(MoodleSite.all.first { $0.university != .polimi && $0.university != .unipd })
        for (site, landing) in [(MoodleSite.polimi, "https://webeep.polimi.it/my/"), (other, other.baseURL.absoluteString)] {
            #expect(decide(landing, main: true, site: site) == .launch)
            #expect(decide(landing, main: false, site: site) == .allow)
            #expect(decide(landing, main: nil, site: site) == .allow)
            #expect(decide(landing, main: true, .launchingMobile, site: site) == .allow)
        }
    }

    @Test func subframesMayBeEmptyOrSecureAndNothingElse() {
        for address in ["https://captcha.example/x", "about:blank", "about:blank#f", "about:srcdoc"] {
            #expect(decide(address, main: false) == .allow, "\(address)")
        }
        for address in ["http://webeep.polimi.it/my/", "about:config", "data:text/html,x", "file:///etc/hosts"] {
            #expect(decide(address, main: false) == .cancel, "\(address)")
        }
    }

    @Test func theMainFrameStaysSecure() {
        for address in ["http://webeep.polimi.it/my/", "about:blank", "about:srcdoc"] {
            #expect(decide(address, main: true) == .cancel, "\(address)")
            #expect(decide(address, main: nil) == .cancel, "\(address)")
        }
    }

    @Test func theTokenCountsOnlyFromTheMainFrameAfterTheLaunch() {
        for phase in Phase.allCases {
            for main in [true, false, nil] as [Bool?] {
                let expected: LoginNavigation = main == true && phase == .launchingMobile ? .token : .cancel
                #expect(LoginNavigation.decide(Self.token, isMainFrame: main, phase: phase, site: .polimi) == expected, "\(phase) \(String(describing: main))")
            }
        }
    }

    /// Which universities behave differently at sign-in is data of `MoodleSite`, shared with Windows: the app
    /// must not test for Padova by itself again (#825, #921).
    @Test func theAppDoesNotRepeatThePadovaSignInRule() throws {
        for file in try appSwiftSources() {
            let source = try String(contentsOf: file, encoding: .utf8)
            #expect(source.range(of: #"university\s*[!=]=\s*\.unipd\b"#, options: .regularExpression) == nil, "\(file.lastPathComponent)")
        }
    }
}
