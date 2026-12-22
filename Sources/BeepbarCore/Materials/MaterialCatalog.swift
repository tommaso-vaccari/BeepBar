#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation

public enum MaterialKind: String, Sendable, CaseIterable {
    case file
    case link
}

/// One thing a course page offers, as the agent interface lists it.
///
/// A row never carries a download address: files are fetched by `id` through the app, and only a
/// link's own target is exposed, after `MaterialCatalog.publicLink` has refused every address that
/// could hold a credential.
public struct MaterialRow: Sendable, Equatable, Identifiable {
    /// `m:<course>:<module>:<hash of the remote identity>`; see `MaterialCatalog`.
    public internal(set) var id: String
    /// A file's identity as sync and conflicts know it (`RemoteFileCandidate.id`); nil for a link.
    public let remoteID: String?
    public let courseID: Int64
    public let moduleID: Int64
    public let sectionName: String
    public let moduleName: String
    public let kind: MaterialKind
    /// Nil for a link: Moodle gives a link no file name, its title is `moduleName`.
    public let fileName: String?
    public let folderPath: String
    /// Lowercased extension of the file name, or of the link's path.
    public let type: String?
    public let size: Int64?
    public let modifiedAt: Date?
    public internal(set) var downloadable: Bool
    /// The target of a `link` row; always nil for a file.
    public let linkURL: URL?
    /// True when another row of the course had the same `id`. Such rows are numbered (`~1`, `~2`)
    /// and are not downloadable, so an id never silently picks one of several materials.
    public internal(set) var isAmbiguous: Bool
}

/// A read-only projection of `RemoteCourseContents` into flat rows. Sync does not use it.
///
/// A file's identity is the one sync already uses, `RemoteFileCandidate.id`
/// (course, module, folder path, file name); a link's is course, module and target. The id keeps
/// 64 bits of its SHA-256, so it is stateless and the same on every platform and run.
public enum MaterialCatalog {
    /// Query parameters that make an address a credential or a signed, personal URL.
    private static let credentialParameters: Set<String> = [
        "token", "wstoken", "access_token", "sig", "signature", "x-amz-signature", "x-goog-signature",
    ]

    /// The rows of several courses, ordered by course id and then as `rows(courseID:contents:)`.
    public static func rows(courses: [(courseID: Int64, contents: RemoteCourseContents)]) -> [MaterialRow] {
        courses.sorted { $0.courseID < $1.courseID }.flatMap { rows(courseID: $0.courseID, contents: $0.contents) }
    }

    /// The rows of one course: sections in course-page order, then module, files before links,
    /// folder, name and id.
    public static func rows(courseID: Int64, contents: RemoteCourseContents) -> [MaterialRow] {
        var positionByID: [Int64: Int] = [:]
        var positionByName: [String: Int] = [:]
        var entries: [Entry] = []
        for (position, section) in contents.sections.enumerated() {
            positionByID[section.id] = positionByID[section.id] ?? position
            positionByName[section.name] = positionByName[section.name] ?? position
        }
        // Extension point: page files join as further `RemoteFileCandidate`s once the client keeps them.
        for section in contents.sections {
            for module in section.modules {
                for file in module.files {
                    entries.append(entry(file: file, courseID: courseID, position: positionByID[file.sectionID] ?? .max))
                }
            }
        }
        var seenLinks: Set<String> = []
        for link in contents.links {
            guard let url = publicLink(link.url) else { continue }
            let identity = "\(courseID):\(link.moduleID):\(url.absoluteString)"
            // The same target listed twice in one module is one material, not an ambiguity.
            guard seenLinks.insert(identity).inserted else { continue }
            let row = MaterialRow(
                id: shortID(courseID: courseID, moduleID: link.moduleID, identity: identity),
                remoteID: nil, courseID: courseID, moduleID: link.moduleID, sectionName: link.sectionName,
                moduleName: link.moduleName, kind: .link, fileName: nil, folderPath: "/",
                type: fileType(url.lastPathComponent), size: nil, modifiedAt: nil,
                downloadable: false, linkURL: url, isAmbiguous: false
            )
            entries.append(Entry(row: row, identity: identity, position: positionByName[link.sectionName] ?? .max))
        }
        disambiguate(&entries)
        entries.sort { $0.precedes($1) }
        return entries.map(\.row)
    }

    /// `url` if it is a web address that is safe to show: no user or password, no credential or
    /// signature parameter, and not a Moodle file script (those take the token to be read).
    static func publicLink(_ url: URL) -> URL? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(), scheme == "https" || scheme == "http",
              components.user == nil, components.password == nil,
              !components.path.lowercased().contains("pluginfile.php"),
              !(components.queryItems ?? []).contains(where: { credentialParameters.contains($0.name.lowercased()) }),
              components.fragment?.lowercased().contains("token=") != true else { return nil }
        return url
    }

    static func shortID(courseID: Int64, moduleID: Int64, identity: String) -> String {
        let hash = hexSHA256(SHA256.hash(data: Data(identity.utf8))).prefix(16)
        return "m:\(courseID):\(moduleID):\(hash)"
    }

    private static func entry(file: RemoteFileCandidate, courseID: Int64, position: Int) -> Entry {
        let modified = file.modifiedAt.flatMap { $0.timeIntervalSince1970 > 0 ? $0 : nil }
        let row = MaterialRow(
            id: shortID(courseID: courseID, moduleID: file.moduleID, identity: file.id),
            remoteID: file.id, courseID: courseID, moduleID: file.moduleID, sectionName: file.sectionName,
            moduleName: file.moduleName, kind: .file, fileName: file.filename,
            folderPath: file.remoteFilePath, type: fileType(file.filename), size: file.size,
            modifiedAt: modified, downloadable: file.isSupported && file.downloadURL != nil,
            linkURL: nil, isAmbiguous: false
        )
        return Entry(row: row, identity: file.id, position: position)
    }

    private static func fileType(_ name: String) -> String? {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return nil }
        let suffix = name[name.index(after: dot)...]
        guard !suffix.isEmpty, suffix.count <= 10, suffix.allSatisfy({ $0.isLetter || $0.isNumber }) else { return nil }
        return suffix.lowercased()
    }

    /// Moodle can list two files with one identity (sync refuses both), and a 64-bit hash could in
    /// principle collide. Either way every row of the group is numbered, in an order that depends
    /// on the rows themselves and not on how Moodle listed them.
    private static func disambiguate(_ entries: inout [Entry]) {
        var groups: [String: [Int]] = [:]
        for index in entries.indices { groups[entries[index].row.id, default: []].append(index) }
        for (id, indices) in groups where indices.count > 1 {
            let ordered = indices.sorted { entries[$0].tieBreak < entries[$1].tieBreak }
            for (number, index) in ordered.enumerated() {
                entries[index].row.id = "\(id)~\(number + 1)"
                entries[index].row.isAmbiguous = true
                entries[index].row.downloadable = false
            }
        }
    }

    private struct Entry {
        var row: MaterialRow
        let identity: String
        let position: Int

        var tieBreak: (String, Int64, TimeInterval) {
            (identity, row.size ?? -1, row.modifiedAt?.timeIntervalSince1970 ?? 0)
        }

        func precedes(_ other: Entry) -> Bool {
            if position != other.position { return position < other.position }
            if row.moduleID != other.row.moduleID { return row.moduleID < other.row.moduleID }
            if row.kind != other.row.kind { return row.kind == .file }
            if row.folderPath != other.row.folderPath { return row.folderPath < other.row.folderPath }
            let name = row.fileName ?? row.linkURL?.absoluteString ?? ""
            let otherName = other.row.fileName ?? other.row.linkURL?.absoluteString ?? ""
            if name != otherName { return name < otherName }
            return row.id < other.row.id
        }
    }
}
