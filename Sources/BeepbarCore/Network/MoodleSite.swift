import Foundation

/// A value and not an enum: the universities are data (`MoodleSiteCatalog`), and only Polimi and
/// Padova have behaviour of their own.
public struct MoodleUniversity: Sendable, Hashable, Identifiable {
    public let id: String
    public let displayName: String

    public static let polimi = MoodleUniversity(id: "polimi", displayName: "Politecnico di Milano")
    public static let unipd = MoodleUniversity(id: "unipd", displayName: "Università di Padova")

    /// Polimi first, then the others by name, as the pickers list them.
    public static let allCases: [MoodleUniversity] = [polimi]
        + ([unipd] + MoodleSiteCatalog.entries.map(\.university)).sorted { $0.displayName < $1.displayName }

    /// The university's Moodle sites, never empty for one in `allCases`. More than one means the
    /// student has to say which.
    public var sites: [MoodleSite] { MoodleSite.all.filter { $0.university == self } }
}

public struct MoodleSite: Sendable, Equatable, Hashable, Identifiable {
    public let id: String
    public let university: MoodleUniversity
    public let areaName: String?
    public let baseURL: URL

    public var displayName: String { areaName ?? university.displayName }
    public var platformName: String { university == .polimi ? "WeBeep" : "Moodle" }
    /// Polimi and Padova go straight to their single sign-on. Everywhere else Moodle's own login page,
    /// which offers whatever the site has: a form, one or more sign-on buttons, or a redirect.
    public var loginURL: URL {
        switch university {
        case .polimi, .unipd: baseURL.appending(path: "auth/shibboleth/index.php")
        default: baseURL.appending(path: "login/index.php")
        }
    }
    public var mobileLaunchURL: URL {
        var components = URLComponents(url: baseURL.appending(path: "admin/tool/mobile/launch.php"), resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "service", value: "moodle_mobile_app"),
            URLQueryItem(name: "passport", value: UUID().uuidString),
        ]
        return components.url!
    }
    /// Pages Moodle sends a student to after signing in, as paths on the host without a final slash.
    /// The site can live in a folder of its host, next to other Moodles (elearning.unito.it).
    public var landingPaths: [String] {
        if university == .polimi { return ["/my"] }
        let base = serverPolicy.basePath
        return ["", "/index.php", "/my", "/my/index.php", "/my/courses.php"].map { base + $0 }
    }
    /// Whether a sign-in that starts over has to forget the web session first. Many catalogue sites give the
    /// token only right after a sign-in, so with the session still open Moodle would only answer "you are
    /// already logged in".
    public var needsNewSessionToStartAgain: Bool { university != .polimi && university != .unipd }

    /// Whether `url` is where the site lands after a sign-in. The caller must act on it before the
    /// page loads: a site set to sign in "via the app" gives the token only until the first page is shown.
    public func isAuthenticatedLandingURL(_ url: URL) -> Bool {
        guard url.scheme == "https",
              url.host?.lowercased() == baseURL.host?.lowercased()
        else { return false }
        let path = url.path
        return landingPaths.contains(path.hasSuffix("/") ? String(path.dropLast()) : path)
    }
    public var serverPolicy: WeBeepServerPolicy {
        WeBeepServerPolicy(
            endpoint: baseURL.appending(path: "webservice/rest/server.php"),
            siteURL: baseURL,
            scheme: "https",
            host: baseURL.host!,
            port: 443
        )
    }

    public static let polimi = MoodleSite(
        id: "polimi",
        university: .polimi,
        areaName: nil,
        baseURL: URL(string: "https://webeep.polimi.it")!
    )

    public static let unipd: [MoodleSite] = [
        MoodleSite(id: "unipd-stem", university: .unipd, areaName: "Macroarea STEM", baseURL: URL(string: "https://stem.elearning.unipd.it")!),
        MoodleSite(id: "unipd-medicine", university: .unipd, areaName: "Medicina e Chirurgia", baseURL: URL(string: "https://medicina.elearning.unipd.it")!),
        MoodleSite(id: "unipd-psychology", university: .unipd, areaName: "Psicologia", baseURL: URL(string: "https://psico.elearning.unipd.it")!),
        MoodleSite(id: "unipd-law", university: .unipd, areaName: "Giurisprudenza", baseURL: URL(string: "https://giuri.elearning.unipd.it")!),
        MoodleSite(id: "unipd-economics", university: .unipd, areaName: "Economia e Scienze Politiche", baseURL: URL(string: "https://sesp.elearning.unipd.it")!),
        MoodleSite(id: "unipd-humanities", university: .unipd, areaName: "Scienze Umane", baseURL: URL(string: "https://ssu.elearning.unipd.it")!),
        MoodleSite(id: "unipd-agriculture", university: .unipd, areaName: "Agraria e Medicina Veterinaria", baseURL: URL(string: "https://samv.elearning.unipd.it")!),
    ]

    /// Polimi and Padova keep their places at the front.
    public static let all = [polimi] + unipd + MoodleSiteCatalog.entries.flatMap(\.sites)

    public static func site(id: String?) -> MoodleSite {
        all.first(where: { $0.id == id }) ?? .polimi
    }
}
