import Foundation
import Testing
@testable import BeepbarCore

/// The app language and the text helpers built on it (#450). Every test uses the pure API
/// (`preferred(from:)`, `locale`, `text(for:)`, the count helpers): suites run in parallel, so
/// none reads or sets the process-global `AppLanguage.current` (nor `tr` or `BilingualText.text`).
struct AppLanguageTests {
    /// A fixed instant, 2026-12-17 12:00 UTC, so formatted output does not depend on the clock.
    private static let utc = TimeZone(identifier: "UTC")!
    private static let december17: Date = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        return calendar.date(from: DateComponents(year: 2026, month: 12, day: 17, hour: 12))!
    }()

    /// Italian for Italian-speaking systems in any spelling, English for everything else; with no
    /// preference at all the app starts in Italian.
    @Test func preferredLanguageFollowsTheFirstSystemLanguage() {
        #expect(AppLanguage.preferred(from: []) == .italian)
        for italian in ["it", "it-IT", "it_CH", "IT-it"] {
            #expect(AppLanguage.preferred(from: [italian]) == .italian, "\(italian)")
        }
        for other in ["en-US", "fr-FR", "de"] {
            #expect(AppLanguage.preferred(from: [other]) == .english, "\(other)")
        }
    }

    /// Only the first entry counts: a system that lists Italian second is still English.
    @Test func onlyTheFirstPreferredLanguageMatters() {
        #expect(AppLanguage.preferred(from: ["en-US", "it-IT"]) == .english)
        #expect(AppLanguage.preferred(from: ["it-IT", "en-US"]) == .italian)
    }

    /// The raw values are stored in the user's settings: they must not change, or a user who
    /// updates would fall back to the default language. This guards stored-data compatibility.
    @Test func storedValuesStayStable() {
        #expect(AppLanguage.allCases == [.italian, .english])
        #expect(AppLanguage.italian.rawValue == "it")
        #expect(AppLanguage.english.rawValue == "en")
        for language in AppLanguage.allCases {
            #expect(AppLanguage(rawValue: language.rawValue) == language)
            #expect(language.id == language.rawValue)
        }
        #expect(AppLanguage(rawValue: "fr") == nil)
    }

    /// Each language is named in itself, so someone stuck in the wrong one can find theirs.
    @Test func nativeNames() {
        #expect(AppLanguage.italian.nativeName == "Italiano")
        #expect(AppLanguage.english.nativeName == "English")
    }

    @Test func localeIdentifiers() {
        #expect(AppLanguage.italian.locale.identifier == "it_IT")
        #expect(AppLanguage.english.locale.identifier == "en_US")
    }

    /// The locales must resolve to real localized data on every platform: Foundation on Windows
    /// and Linux bundles its own ICU data, and a missing locale would silently fall back to root.
    @Test func localesProduceLocalizedMonthNames() {
        func month(_ language: AppLanguage) -> String {
            let formatter = DateFormatter()
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.timeZone = Self.utc
            formatter.locale = language.locale
            formatter.dateFormat = "MMMM"
            return formatter.string(from: Self.december17)
        }
        #expect(month(.italian) == "dicembre")
        #expect(month(.english) == "December")
    }

    /// The Recordings week headings Core formats with these locales ("14 – 20 dic").
    @Test func weekRangeIsLocalized() {
        let calendar = RecmanPresentation.calendar(timeZone: Self.utc)
        let monday = calendar.date(byAdding: .day, value: -3, to: Self.december17)!
        func range(_ language: AppLanguage) -> String {
            RecmanPresentation.weekRange(from: monday, now: Self.december17, calendar: calendar, locale: language.locale)
        }
        #expect(range(.italian) == "14 – 20 dic")
        #expect(range(.english) == "14 – Dec 20")
    }

    /// Only 1 is singular, in both languages: 0 is plural ("0 files", "0 registrazioni").
    @Test func countsUseTheSingularOnlyForOne() {
        #expect(englishCount(0, "file", "files") == "0 files")
        #expect(englishCount(1, "file", "files") == "1 file")
        #expect(englishCount(2, "file", "files") == "2 files")
        #expect(italianCount(0, "registrazione", "registrazioni") == "0 registrazioni")
        #expect(italianCount(1, "registrazione", "registrazioni") == "1 registrazione")
        #expect(italianCount(2, "registrazione", "registrazioni") == "2 registrazioni")
    }

    /// A stored message resolves to the requested side without touching the global language.
    @Test func bilingualTextResolvesEachLanguage() {
        let text = BilingualText("Download non riuscito", "Download failed")
        #expect(text.text(for: .italian) == "Download non riuscito")
        #expect(text.text(for: .english) == "Download failed")
        #expect(text == BilingualText("Download non riuscito", "Download failed"))
        #expect(text != BilingualText("Download non riuscito", "Download error"))
        #expect(text != BilingualText("Errore", "Download failed"))
    }
}

// Temporary CI measurement probe. Reverted before merge.
// Second temporary probe line.
