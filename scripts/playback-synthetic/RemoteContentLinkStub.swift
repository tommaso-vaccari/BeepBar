import Foundation

// Stand-in for the Moodle client's `RemoteContentLink` (WeBeepAPIClient.swift, which pulls in the
// whole network layer): `WeBeepLinkedRecordings`, part of Core's Recordings folder, only reads
// these four fields. Keep the shape in step with the real type.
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
