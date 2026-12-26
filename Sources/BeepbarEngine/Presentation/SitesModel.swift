import BeepbarCore

extension ReadModels {
    /// SITES: every Moodle the app can connect to, in the order the pickers show it, and what a sign-in
    /// window has to know of each. The same for the whole life of the process.
    static func sites(_ s: EngineSnapshot) -> ReadModelJSON {
        .document(generation: s.generation, [
            ("universities", .array(MoodleUniversity.allCases.map { university in
                .object([
                    ("id", .string(university.id)), ("name", .string(university.displayName)),
                    ("sites", .array(university.sites.map(site))),
                ])
            })),
        ])
    }

    private static func site(_ site: MoodleSite) -> ReadModelJSON {
        .object([
            ("id", .string(site.id)), ("area", site.areaName.map(ReadModelJSON.string) ?? .null),
            ("platform", .string(site.platformName)), ("baseUrl", .string(site.baseURL.absoluteString)),
            ("loginUrl", .string(site.loginURL.absoluteString)), ("landingPaths", .array(site.landingPaths.map(ReadModelJSON.string))),
            ("needsNewSessionToStartAgain", .bool(site.needsNewSessionToStartAgain)),
        ])
    }
}
