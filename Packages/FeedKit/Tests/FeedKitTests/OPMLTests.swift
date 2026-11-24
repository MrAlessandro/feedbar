import Foundation
import Testing
@testable import FeedKit

@Suite struct OPMLTests {
    @Test func readsFeedsFromNestedOutlines() throws {
        let outlines = try OPML.outlines(from: Fixture.data("subscriptions.opml"))
        #expect(outlines.map(\.feedURL.absoluteString) == [
            "https://hnrss.org/frontpage",
            "https://xkcd.com/atom.xml",
            "https://example.com/rss.xml",
            "https://www.jsonfeed.org/feed.json",
        ])
        #expect(outlines.map(\.title) == ["Hacker News", "Comics & More", "Feed scheme", "JSON Feed"])
        #expect(outlines[0].siteURL == URL(string: "https://news.ycombinator.com/"))
    }

    @Test func rejectsOtherDocuments() throws {
        #expect(throws: OPML.ParseError.notOPML) { try OPML.outlines(from: Fixture.data("rss2.xml")) }
        #expect(throws: OPML.ParseError.self) { try OPML.outlines(from: Data("<opml><body><outline".utf8)) }
        #expect(throws: OPML.ParseError.self) { try OPML.outlines(from: Data("not xml at all".utf8)) }
        let entities = Data("<?xml version=\"1.0\"?><!DOCTYPE opml [<!ENTITY a \"aaaa\">]><opml><body><outline xmlUrl=\"https://x.example.com/&a;\"/></body></opml>".utf8)
        #expect(throws: OPML.ParseError.self) { try OPML.outlines(from: entities) }
    }

    @Test func exportRoundTrips() throws {
        let feeds = [
            Feed(url: URL(string: "https://a.example.com/feed?x=1&y=2")!, title: "Ampersands & \"Quotes\" <Tags>", siteURL: URL(string: "https://a.example.com/")!),
            Feed(url: URL(string: "https://b.example.com/rss")!, title: "Original", customTitle: "Renamed\nby me"),
        ]
        let data = OPML.document(for: feeds, date: utc(2024, 11, 5, 12))
        let text = try #require(String(data: data, encoding: .utf8))
        #expect(text.contains("<dateCreated>Tue, 05 Nov 2024 12:00:00 GMT</dateCreated>"))

        let outlines = try OPML.outlines(from: data)
        #expect(outlines == [
            OPML.Outline(title: "Ampersands & \"Quotes\" <Tags>", feedURL: feeds[0].url, siteURL: feeds[0].siteURL),
            OPML.Outline(title: "Renamed by me", feedURL: feeds[1].url, siteURL: nil),
        ])
    }

    @Test func importAddsOnlyNewFeeds() throws {
        let existing = Feed(url: URL(string: "https://hnrss.org/frontpage")!, title: "HN")
        var snapshot = StoreSnapshot(feeds: [existing])
        var outlines = try OPML.outlines(from: Fixture.data("subscriptions.opml"))
        outlines.append(outlines[1]) // duplicate within the file

        let added = snapshot.importFeeds(outlines)
        #expect(added.map(\.url.absoluteString) == ["https://xkcd.com/atom.xml", "https://example.com/rss.xml", "https://www.jsonfeed.org/feed.json"])
        #expect(snapshot.feeds.count == 4)
        #expect(added.allSatisfy { $0.nextFetchAt == nil && $0.title.isEmpty })
        #expect(added[0].customTitle == "Comics & More")
        #expect(added[0].displayTitle == "Comics & More")
    }
}
