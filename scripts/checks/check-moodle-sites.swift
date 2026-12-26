// Asks every Moodle in MoodleSiteCatalog.swift (and Polimi and Padova) for its public configuration
// and reports the ones BeepBar can no longer connect to. Needs the network, so it is not in CI:
//
//     swift scripts/checks/check-moodle-sites.swift
//
// It uses URLSession, as the app does, so a certificate the app would refuse fails here too.
import Foundation

struct Reply: Decodable {
    struct Config: Decodable {
        let wwwroot: String
        let sitename: String
        let enablewebservices: Int
        let enablemobilewebservice: Int
        let typeoflogin: Int
    }
    let error: Bool
    let data: Config?
}

@Sendable func check(_ site: String) async -> (ok: Bool, line: String) {
    var request = URLRequest(url: URL(string: site + "/lib/ajax/service-nologin.php?info=tool_mobile_get_public_config")!, timeoutInterval: 25)
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = Data(#"[{"index":0,"methodname":"tool_mobile_get_public_config","args":{}}]"#.utf8)
    do {
        let (data, _) = try await URLSession.shared.data(for: request)
        guard let config = try JSONDecoder().decode([Reply].self, from: data).first?.data else { return (false, "no configuration") }
        var problems: [String] = []
        if config.wwwroot != site { problems.append("calls itself \(config.wwwroot)") }
        if config.enablewebservices != 1 { problems.append("web services off") }
        if config.enablemobilewebservice != 1 { problems.append("mobile service off") }
        return (problems.isEmpty, problems.isEmpty ? "\(config.sitename) (login type \(config.typeoflogin))" : problems.joined(separator: ", "))
    } catch {
        return (false, error.localizedDescription)
    }
}

let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../Sources/BeepbarCore/Network")
var sites: [String] = []
for file in ["MoodleSite.swift", "MoodleSiteCatalog.swift"] {
    let source = try String(contentsOf: folder.appending(path: file), encoding: .utf8)
    sites += source.matches(of: #/"(https://[^"\\]+)"/#).map { String($0.1) }
}
let results = await withTaskGroup(of: (String, Bool, String).self) { group in
    for site in sites { group.addTask { let result = await check(site); return (site, result.ok, result.line) } }
    return await group.reduce(into: []) { $0.append($1) }
}
for (site, ok, line) in results.sorted(by: { ($0.1 ? 1 : 0, $0.0) < ($1.1 ? 1 : 0, $1.0) }) { print(ok ? "ok  " : "FAIL", site, "-", line) }
let failed = results.filter { !$0.1 }.count
print("\(sites.count) sites, \(failed) failed")
exit(failed == 0 ? 0 : 1)
