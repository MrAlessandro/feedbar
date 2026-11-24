import Foundation
import Testing
@testable import FeedKit

@Suite struct DateParsingTests {
    private static let reference = utc(2024, 11, 5, 9, 5)

    @Test(arguments: [
        ("Tue, 05 Nov 2024 09:05:00 GMT", reference),
        ("Tue, 5 Nov 2024 09:05:00 +0000", reference),
        ("05 Nov 2024 09:05:00 GMT", reference),
        ("Tue, 05 Nov 2024 09:05 GMT", reference),
        ("5 Nov 2024 09:05 Z", reference),
        ("Tue,05 Nov 2024 09:05:00 UT", reference),
        ("Tue, 05 Nov 2024 9:05:00 UTC", reference),
        ("Tue, 05 Nov 2024 09:05:00", reference),
        ("Tuesday, 05 November 2024 09:05:00 GMT", reference),
        ("Tue, 05 Nov 24 09:05:00 GMT", reference),
        ("Mon, 05 Nov 2024 09:05:00 GMT", reference),
        ("  Tue, 05 Nov 2024 09:05:00 GMT\n", reference),
        ("Tue, 05 Nov 2024 10:05:00 +0100", reference),
        ("Tue, 05 Nov 2024 10:05:00 +01:00", reference),
        ("Tue, 05 Nov 2024 10:05:00 GMT+0100", reference),
        ("Tue, 05 Nov 2024 04:05:00 EST", reference),
        ("Tue, 05 Nov 2024 05:05:00 EDT", reference),
        ("Tue, 05 Nov 2024 03:05:00 CST", reference),
        ("Tue, 05 Nov 2024 04:05:00 CDT", reference),
        ("Tue, 05 Nov 2024 02:05:00 MST", reference),
        ("Tue, 05 Nov 2024 03:05:00 MDT", reference),
        ("Tue, 05 Nov 2024 01:05:00 PST", reference),
        ("Tue, 05 Nov 2024 02:05:00 PDT", reference),
        ("Tue, 05 Nov 2024 01:05:00 -0800", reference),
        ("Thu, 05 Sept 2024 09:05:00 GMT", utc(2024, 9, 5, 9, 5)),
        ("Tue, 05 Nov 2024 09:05:00.000 GMT", reference),
        ("Fri, 05 Jul 2024 10:00:00 CEST", utc(2024, 7, 5, 8)),
        ("Fri, 05 Jul 2024 10:00:00 CET", utc(2024, 7, 5, 9)),
        ("Fri, 05 Jul 2024 10:00:00 BST", utc(2024, 7, 5, 9)),
        ("Fri, 05 Jul 2024 10:00:00 EEST", utc(2024, 7, 5, 7)),
        ("Fri, 05 Jul 2024 19:00:00 AEST", utc(2024, 7, 5, 9)),
        ("Tue, 05 Nov 2024 09:05:00 XYZ", reference),
    ])
    func rfc822(_ input: String, _ expected: Date) {
        #expect(DateParsing.date(from: input) == expected)
    }

    @Test(arguments: [
        ("2024-11-05T09:05:00Z", reference),
        ("2024-11-05T09:05:00.000Z", reference),
        ("2024-11-05T09:05:00.123Z", utc(2024, 11, 5, 9, 5, millisecond: 123)),
        ("2024-11-05T11:05:00.123456+02:00", utc(2024, 11, 5, 9, 5, millisecond: 123)),
        ("2024-11-05T11:05:00+0200", reference),
        ("2024-11-05T11:05:00+02", reference),
        ("2024-11-05T04:05:00-05:00", reference),
        ("2024-11-05T09:05:00", reference),
        ("2024-11-05 09:05:00", reference),
        ("2024-11-05T09:05Z", reference),
        ("2024-11-05t09:05:00z", reference),
        ("2024-11-05 11:05:00 +0200", reference),
        ("2024-11-05", utc(2024, 11, 5)),
    ])
    func iso8601(_ input: String, _ expected: Date) throws {
        let parsed = try #require(DateParsing.date(from: input))
        #expect(abs(parsed.timeIntervalSince(expected)) < 0.001)
    }

    @Test(arguments: [
        "",
        "not a date",
        "2024-13-45",
        "2024-11-05T25:00:00Z",
        "32 Nov 2024 09:05:00 GMT",
        "Tue, 05 Foo 2024 09:05:00 GMT",
        "Tue, 05 Nov 2024",
        "1730797500",
    ])
    func unparseable(_ input: String) {
        #expect(DateParsing.date(from: input) == nil)
    }
}
