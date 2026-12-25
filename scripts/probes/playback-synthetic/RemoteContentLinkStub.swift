import Foundation

// `PrivateFile` writes through this alias, declared in FileStore.swift (the whole file-store layer).
let posixWrite = Darwin.write

// Stand-ins for the Moodle client's `RemoteContentLink` and `RemoteCourseLinks` (WeBeepAPIClient.swift, which pulls in the
// whole network layer): `WeBeepLinkedRecordings`, part of Core's Recordings folder, only reads
// these fields. Keep the shapes in step with the real types.
public struct RemoteContentLink: Sendable, Equatable {
    public let moduleID: Int64
    public let moduleName: String
    public let sectionName: String
    public let url: URL

    public init(moduleID: Int64, moduleName: String, sectionName: String, url: URL) {
        self.moduleID = moduleID
        self.moduleName = moduleName
        self.sectionName = sectionName
        self.url = url
    }
}

public struct RemoteCourseLinks: Sendable, Equatable {
    public let links: [RemoteContentLink]
    public let isComplete: Bool

    public init(links: [RemoteContentLink], isComplete: Bool) {
        self.links = links
        self.isComplete = isComplete
    }
}
