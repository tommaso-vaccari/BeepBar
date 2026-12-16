import Testing
@testable import BeepbarCore

@Suite struct RecmanCourseKeyValidationTests {
    @Test func acceptsExactlySixAsciiDigitsAndAPlausibleYear() {
        #expect(RecmanCourseKey(courseCode: "058167", academicYear: 2026) != nil)
        #expect(RecmanCourseKey(courseCode: "000000", academicYear: 2000) != nil)
        for bad in ["", "05816", "0581677", "05816a", "٠٥٨١٦٧", "05 167", "05816\u{0}", "058167\n", "+58167"] {
            #expect(RecmanCourseKey(courseCode: bad, academicYear: 2026) == nil, "\(bad.debugDescription)")
        }
        #expect(RecmanCourseKey(courseCode: "058167", academicYear: 1999) == nil)
        #expect(RecmanCourseKey(courseCode: "058167", academicYear: 2100) == nil)
    }
}
