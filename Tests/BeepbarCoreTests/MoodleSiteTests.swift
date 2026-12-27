import Foundation
import Testing
@testable import BeepbarCore

@Suite struct MoodleSiteTests {
    @Test func legacySelectionFallsBackToPolimi() {
        #expect(MoodleSite.site(id: nil) == .polimi)
        #expect(MoodleSite.site(id: "unknown") == .polimi)
    }

    @Test func unipdStemBuildsIsolatedEndpoints() {
        let site = MoodleSite.site(id: "unipd-stem")
        #expect(site.university == .unipd)
        #expect(site.loginURL.absoluteString == "https://stem.elearning.unipd.it/auth/shibboleth/index.php")
        #expect(site.serverPolicy.endpoint.absoluteString == "https://stem.elearning.unipd.it/webservice/rest/server.php")
        #expect(site.serverPolicy.siteURL == site.baseURL)
        #expect(site.serverPolicy.acceptsPluginURL(URL(string: "https://stem.elearning.unipd.it/pluginfile.php/1/file.pdf")!))
        #expect(!site.serverPolicy.acceptsPluginURL(URL(string: "https://webeep.polimi.it/pluginfile.php/1/file.pdf")!))
    }

    @Test func officialUnipdAreasHaveUniqueIdentifiersAndHosts() {
        #expect(MoodleSite.unipd.count == 7)
        #expect(Set(MoodleSite.unipd.map(\.id)).count == MoodleSite.unipd.count)
        #expect(Set(MoodleSite.unipd.compactMap(\.baseURL.host)).count == MoodleSite.unipd.count)
    }

    @Test func recognizesUniversitySpecificAuthenticatedLandingPages() {
        #expect(MoodleSite.polimi.isAuthenticatedLandingURL(URL(string: "https://webeep.polimi.it/my/")!))
        #expect(!MoodleSite.polimi.isAuthenticatedLandingURL(URL(string: "https://webeep.polimi.it/")!))
        #expect(MoodleSite.unipd[0].isAuthenticatedLandingURL(URL(string: "https://stem.elearning.unipd.it/")!))
        #expect(MoodleSite.unipd[0].isAuthenticatedLandingURL(URL(string: "https://stem.elearning.unipd.it/my/")!))
        #expect(!MoodleSite.unipd[0].isAuthenticatedLandingURL(URL(string: "https://evil.example/")!))
    }

    /// Stored settings, credentials and folders name these ids: they must survive every change to the catalogue.
    @Test func identifiersFromEarlierReleasesStillExist() {
        #expect(MoodleSite.all.prefix(8).map(\.id) == ["polimi", "unipd-stem", "unipd-medicine", "unipd-psychology", "unipd-law",
                                                        "unipd-economics", "unipd-humanities", "unipd-agriculture"])
    }

    @Test func catalogueIsWellFormed() {
        #expect(Set(MoodleSite.all.map(\.id)).count == MoodleSite.all.count)
        #expect(Set(MoodleSite.all.map(\.baseURL)).count == MoodleSite.all.count)
        #expect(Set(MoodleUniversity.allCases.map(\.id)).count == MoodleUniversity.allCases.count)
        #expect(Set(MoodleUniversity.allCases.map(\.displayName)).count == MoodleUniversity.allCases.count)
        #expect(MoodleUniversity.allCases.flatMap(\.sites).count == MoodleSite.all.count)
        #expect(MoodleUniversity.allCases.first == .polimi)
        for site in MoodleSite.all {
            let text = site.baseURL.absoluteString
            // `validateToken` compares the address with the site's own `wwwroot`, which has no trailing slash.
            #expect(site.baseURL.scheme == "https" && !text.hasSuffix("/") && site.baseURL.host == site.baseURL.host?.lowercased(), "\(text)")
            #expect(site.university.sites.count == 1 || site.areaName != nil, "\(site.id) needs an area name")
        }
    }

    /// Turin keeps many Moodles on one host, each in its folder: addresses, landing pages and the
    /// token's reach stop at the folder.
    @Test func aSiteInAFolderIsIsolatedFromItsNeighbours() throws {
        let site = try #require(MoodleSite.all.first { $0.id == "unito-medicina" })
        let root = "https://elearning.unito.it"
        #expect(site.loginURL.absoluteString == "\(root)/medicina/login/index.php")
        #expect(site.mobileLaunchURL.absoluteString.hasPrefix("\(root)/medicina/admin/tool/mobile/launch.php?service=moodle_mobile_app"))
        #expect(site.serverPolicy.endpoint.absoluteString == "\(root)/medicina/webservice/rest/server.php")
        for path in ["/medicina", "/medicina/", "/medicina/my/", "/medicina/my/courses.php", "/medicina/index.php", "/medicina/?redirect=0"] {
            #expect(site.isAuthenticatedLandingURL(URL(string: root + path)!), "\(path)")
        }
        for path in ["", "/", "/my/", "/lingue/my/", "/medicina2/my/", "/medicina/login/index.php", "/medicina/auth/shibboleth/index.php"] {
            #expect(!site.isAuthenticatedLandingURL(URL(string: root + path)!), "\(path)")
        }
        let policy = site.serverPolicy
        #expect(policy.acceptsPluginURL(URL(string: "\(root)/medicina/pluginfile.php/1/a.pdf")!))
        #expect(policy.acceptsPluginURL(URL(string: "\(root)/medicina/webservice/pluginfile.php/1/a.pdf")!))
        for path in ["/pluginfile.php/1/a.pdf", "/lingue/pluginfile.php/1/a.pdf", "/medicina2/pluginfile.php/1/a.pdf", "/medicina/other.php/1"] {
            let url = URL(string: root + path)!
            #expect(!policy.acceptsPluginURL(url), "\(path)")
            #expect(throws: RemoteDownloadError.unsafeURL) { try RemoteDownloader.request(url: url, token: "t", policy: policy) }
        }
        #expect(WeBeepCourseImage.acceptable("\(root)/medicina/pluginfile.php/1/c.png", policy: policy)?.absoluteString
                == "\(root)/medicina/webservice/pluginfile.php/1/c.png")
        #expect(WeBeepCourseImage.acceptable("\(root)/lingue/pluginfile.php/1/c.png", policy: policy) == nil)
    }

    /// Windows recognises a sign-in from the exported paths: they must say what the function here says.
    @Test func everySiteLandsOnThePathsItExports() throws {
        for site in MoodleSite.all {
            let host = try #require(site.baseURL.host)
            for path in site.landingPaths {
                #expect(site.isAuthenticatedLandingURL(URL(string: "https://\(host)\(path)")!), "\(site.id) \(path)")
                #expect(site.isAuthenticatedLandingURL(URL(string: "https://\(host.uppercased())\(path)/?lang=it")!), "\(site.id) \(path)/")
                #expect(!site.isAuthenticatedLandingURL(URL(string: "http://\(host)\(path)")!), "\(site.id) \(path)")
                #expect(!site.isAuthenticatedLandingURL(URL(string: "https://\(host).example.com\(path)")!), "\(site.id) \(path)")
            }
        }
    }

    @Test func onlyPolimiAndPadovaSkipMoodlesOwnLoginPage() {
        for site in MoodleSite.all {
            let own = site.university == .polimi || site.university == .unipd
            #expect(site.loginURL.path.hasSuffix(own ? "/auth/shibboleth/index.php" : "/login/index.php"))
        }
    }
}
