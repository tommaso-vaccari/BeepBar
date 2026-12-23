import Foundation
import Testing
@testable import BeepbarCore

private func candidate(_ filename: String, module: Int64 = 10, moduleName: String = "Materiale", section: String = "Generale",
                       sectionID: Int64 = 1, path: String = "/", size: Int64 = 1, modified: TimeInterval = 1_700_000_000,
                       supported: Bool = true) -> RemoteFileCandidate {
    RemoteFileCandidate(
        id: "7:\(module):\(path):\(filename)", courseID: 7, sectionID: sectionID, moduleID: module, sectionName: section,
        moduleName: moduleName, filename: filename, remoteFilePath: path,
        canonicalPluginPath: "/webservice/pluginfile.php/1/\(filename)",
        downloadURL: supported ? URL(string: "https://webeep.polimi.it/webservice/pluginfile.php/1/a.pdf") : nil,
        size: size, modifiedAt: Date(timeIntervalSince1970: modified), observedRevision: "1", isSupported: supported
    )
}

private func contents(_ files: [RemoteFileCandidate], links: [RemoteContentLink] = [], sectionOrder: [Int64]? = nil) -> RemoteCourseContents {
    let ids = sectionOrder ?? Array(Set(files.map(\.sectionID))).sorted()
    let sections = ids.map { id in
        let inSection = files.filter { $0.sectionID == id }
        let modules = Set(inSection.map(\.moduleID)).sorted().map { module in
            RemoteContentModule(id: module, name: "Materiale", files: inSection.filter { $0.moduleID == module })
        }
        return RemoteContentSection(id: id, name: inSection.first?.sectionName ?? "Generale", modules: modules)
    }
    return RemoteCourseContents(sections: sections, issueCount: 0, links: links)
}

private func link(_ address: String, module: Int64 = 20, name: String = "Cartella esterna", section: String = "Generale") -> RemoteContentLink {
    RemoteContentLink(moduleID: module, moduleName: name, sectionName: section, url: URL(string: address)!)
}

private func rows(_ files: [RemoteFileCandidate], links: [RemoteContentLink] = []) -> [MaterialRow] {
    MaterialCatalog.rows(courseID: 7, contents: contents(files, links: links))
}

private func found(_ names: [String], _ terms: [String]) -> Set<String> {
    let catalog = rows(names.enumerated().map { candidate($0.element, module: Int64($0.offset + 1), moduleName: "M", section: "S") })
    let page = MaterialSearch.search(catalog, query: MaterialQuery(terms: terms))
    return Set(page.items.compactMap(\.row.fileName))
}

@Suite struct MaterialCatalogTests {
    @Test func projectsFilesAndLinks() throws {
        let catalog = rows([candidate("TdE_2023-07-12.PDF", size: 42)], links: [link("https://example.org/esami/tema.pdf?e=1")])
        #expect(catalog.map(\.kind) == [.file, .link])
        let file = try #require(catalog.first)
        #expect(file.courseID == 7)
        #expect(file.remoteID == "7:10:/:TdE_2023-07-12.PDF")
        #expect(file.type == "pdf")
        #expect(file.size == 42)
        #expect(file.downloadable)
        #expect(file.linkURL == nil)
        let external = try #require(catalog.last)
        #expect(external.fileName == nil)
        #expect(external.type == "pdf")
        #expect(external.downloadable == false)
        #expect(external.modifiedAt == nil)
        #expect(external.linkURL?.absoluteString == "https://example.org/esami/tema.pdf?e=1")
    }

    @Test func pageFilesAreOrdinaryFileRowsInTheirSection() throws {
        let inModule = candidate("a.pdf", module: 40, section: "Prima", sectionID: 5)
        let onPage = candidate("tema.pdf", module: 30, moduleName: "Pagina", section: "Prima", sectionID: 5)
        let later = candidate("z.pdf", module: 10, section: "Seconda", sectionID: 6)
        let base = contents([inModule, later], sectionOrder: [5, 6])
        let catalog = MaterialCatalog.rows(courseID: 7, contents: RemoteCourseContents(sections: base.sections, issueCount: 0, pageFiles: [onPage]))
        #expect(catalog.map(\.fileName) == ["tema.pdf", "a.pdf", "z.pdf"])
        let row = try #require(catalog.first)
        #expect(row.kind == .file)
        #expect(row.moduleName == "Pagina")
        #expect(row.downloadable)
        #expect(row.remoteID == onPage.id)
        #expect(row.linkURL == nil)
        #expect(MaterialSearch.search(catalog, query: MaterialQuery(terms: ["pagina"])).items.map(\.row.id) == [row.id])
    }

    @Test func noRowExposesAFileAddress() {
        let catalog = rows([candidate("a.pdf")], links: [link("https://webeep.polimi.it/pluginfile.php/1/a.pdf"), link("https://example.org/a?wstoken=x")])
        #expect(catalog.count == 1)
        #expect(catalog.allSatisfy { $0.linkURL == nil })
    }

    @Test func unsupportedFileIsListedButNotDownloadableAndZeroDateIsNoDate() throws {
        let row = try #require(rows([candidate("a.pdf", modified: 0, supported: false)]).first)
        #expect(row.downloadable == false)
        #expect(row.modifiedAt == nil)
    }

    @Test(arguments: [
        "https://example.org/a?token=x", "https://example.org/a?WSTOKEN=x", "https://example.org/a?X-Amz-Signature=x",
        "https://user:pw@example.org/a", "https://webeep.polimi.it/webservice/pluginfile.php/1/a.pdf",
        "https://webeep.polimi.it/tokenpluginfile.php/abc/1/a.pdf", "https://example.org/a#access_token=x",
        "mailto:prof@example.org",
    ])
    func dropsLinksThatCouldCarryACredential(_ address: String) {
        #expect(rows([], links: [link(address)]).isEmpty)
    }

    @Test func idIsPinnedAndIgnoresListingOrderAndRevision() throws {
        // A literal value: the id must not change between runs, platforms or releases.
        let id = MaterialCatalog.shortID(courseID: 7, moduleID: 10, identity: "7:10:/:a.pdf")
        #expect(id == "m:7:10:95ee9fceb337d86b")
        let first = candidate("a.pdf"), second = candidate("b.pdf", module: 11, size: 9)
        let forward = rows([first, second]).map(\.id)
        let changed = rows([second, candidate("a.pdf", size: 500, modified: 1_800_000_000)]).map(\.id)
        #expect(forward == changed)
        #expect(forward.first == id)
        #expect(Set(forward).count == 2)
    }

    @Test func duplicateIdentitiesAreNumberedAndNotDownloadable() {
        let small = candidate("a.pdf", size: 1), large = candidate("a.pdf", size: 2)
        let forward = rows([small, large]), reversed = rows([large, small])
        #expect(forward.map(\.id).sorted() == reversed.map(\.id).sorted())
        #expect(Set(forward.map(\.id)).count == 2)
        #expect(forward.allSatisfy { $0.isAmbiguous && !$0.downloadable })
        #expect(forward.first { $0.id.hasSuffix("~1") }?.size == 1)
        #expect(reversed.first { $0.id.hasSuffix("~1") }?.size == 1)
    }

    @Test func repeatedLinkInOneModuleIsOneRow() {
        let catalog = rows([], links: [link("https://example.org/a"), link("https://example.org/a")])
        #expect(catalog.count == 1)
        #expect(catalog.first?.isAmbiguous == false)
    }

    @Test func ordersBySectionAsOnTheCoursePageThenModuleAndName() {
        let files = [
            candidate("z.pdf", module: 30, section: "Seconda", sectionID: 2),
            candidate("b.pdf", module: 40, section: "Prima", sectionID: 5),
            candidate("a.pdf", module: 40, section: "Prima", sectionID: 5),
        ]
        let catalog = MaterialCatalog.rows(courseID: 7, contents: contents(files, links: [link("https://example.org/x", module: 25, section: "Prima")], sectionOrder: [5, 2]))
        #expect(catalog.map { $0.fileName ?? "link" } == ["link", "a.pdf", "b.pdf", "z.pdf"])
    }

    @Test func severalCoursesAreOrderedByCourseID() {
        let one = contents([candidate("a.pdf")])
        let catalog = MaterialCatalog.rows(courses: [(courseID: 9, contents: one), (courseID: 7, contents: one)])
        #expect(catalog.map(\.courseID) == [7, 9])
        #expect(Set(catalog.map(\.id)).count == 2)
    }

    @Test func shortTermsMatchWholeWordsOnly() {
        let names = ["TdE_2023-07-12.pdf", "tde2022.pdf", "Raccolta TdE.pdf", "2021.tde.pdf", "outdeck.pdf", "Tdesign.pdf", "atde.pdf"]
        #expect(found(names, ["TdE"]) == ["TdE_2023-07-12.pdf", "tde2022.pdf", "Raccolta TdE.pdf", "2021.tde.pdf"])
        #expect(found(["12023.pdf", "esame2023.pdf"], ["2023"]) == ["esame2023.pdf"])
    }

    @Test func longTermsMatchInsideWordsInAnyTerm() {
        let names = ["Appello_luglio.pdf", "preappello.pdf", "Temi d'esame.zip", "lezione01.pdf"]
        #expect(found(names, ["appello", "d'esame"]) == ["Appello_luglio.pdf", "preappello.pdf", "Temi d'esame.zip"])
        #expect(found(names, ["appello luglio"]) == ["Appello_luglio.pdf"])
    }

    @Test(arguments: ["Temi d'esame", "temi d\u{2019}esame", "TEMI D\u{02BC}ESAME", "temi_d-esame", "temi d\u{00B4}esame"])
    func apostrophesAndSeparatorsDoNotMatter(_ term: String) {
        let names = ["Temi d'esame.pdf", "Temi d\u{2019}esame 2.pdf", "Temi_d_esame.pdf", "Temi.pdf"]
        #expect(found(names, [term]) == ["Temi d'esame.pdf", "Temi d\u{2019}esame 2.pdf", "Temi_d_esame.pdf"])
    }

    @Test func accentsCaseAndNormalizationFormsDoNotMatter() {
        let names = ["Attivit\u{00E0}.pdf", "ATTIVITA\u{0300} 2.pdf", "attivita 3.pdf"]
        #expect(found(names, ["attivit\u{00E0}"]).count == 3)
        #expect(found(names, ["Attivita\u{0300}"]).count == 3)
        #expect(found(["per\u{00F2}.pdf", "perone.pdf"], ["pero"]) == ["per\u{00F2}.pdf"])
    }

    @Test func unlabelledExamNamesAreFoundOnlyByWhatTheySay() {
        let names = ["2023_07_12.pdf", "Prova.pdf", "Temi d'esame.pdf"]
        #expect(found(names, ["prova"]) == ["Prova.pdf"])
        #expect(found(names, ["TdE", "esame"]) == ["Temi d'esame.pdf"])
        #expect(found(names, ["2023"]) == ["2023_07_12.pdf"])
    }

    @Test func emptyTermsNeverWidenTheResult() {
        let catalog = rows([candidate("a.pdf"), candidate("b.pdf", module: 11)])
        #expect(MaterialSearch.search(catalog, query: MaterialQuery(terms: ["", " _' "])).total == 0)
        #expect(MaterialSearch.search(catalog, query: MaterialQuery(terms: ["", "a.pdf"])).total == 1)
        let all = MaterialSearch.search(catalog, query: MaterialQuery())
        #expect(all.total == 2)
        #expect(all.items.allSatisfy { $0.matchedIn.isEmpty })
    }

    @Test func reportsEveryFieldThatMatched() throws {
        let catalog = rows([candidate("esame.pdf", moduleName: "Esami passati", section: "Esami", path: "/esami 2023/")])
        let match = try #require(MaterialSearch.search(catalog, query: MaterialQuery(terms: ["esame", "esami"])).items.first)
        #expect(match.matchedIn == [.fileName, .module, .section, .folderPath])
    }

    @Test func filtersByExtensionDateAndKind() {
        let catalog = rows([candidate("a.pdf", modified: 100), candidate("b.zip", module: 11, modified: 200)],
                           links: [link("https://example.org/c.pdf")])
        func names(_ query: MaterialQuery) -> [String] {
            MaterialSearch.search(catalog, query: query).items.map { $0.row.fileName ?? "link" }
        }
        #expect(names(MaterialQuery(extensions: [".PDF"])) == ["a.pdf", "link"])
        #expect(names(MaterialQuery(since: Date(timeIntervalSince1970: 200))) == ["b.zip"])
        #expect(names(MaterialQuery(kind: .link)) == ["link"])
        #expect(names(MaterialQuery(extensions: ["pdf"], kind: .file)) == ["a.pdf"])
    }

    @Test func pagingEdges() {
        let catalog = rows((0..<250).map { candidate(String(format: "f%03d.pdf", $0)) })
        func page(_ offset: Int, _ limit: Int) -> MaterialPage {
            MaterialSearch.search(catalog, query: MaterialQuery(offset: offset, limit: limit))
        }
        let first = MaterialSearch.search(catalog, query: MaterialQuery())
        #expect(first.items.count == 50)
        #expect(first.total == 250)
        #expect(page(0, 1_000).items.count == 200)
        #expect(page(0, 0).items.count == 1)
        #expect(page(-5, 2).items.first?.row.fileName == "f000.pdf")
        #expect(page(248, 50).items.map(\.row.fileName) == ["f248.pdf", "f249.pdf"])
        #expect(page(250, 50).items.isEmpty)
        #expect(page(Int.max, 50).total == 250)
    }
}
