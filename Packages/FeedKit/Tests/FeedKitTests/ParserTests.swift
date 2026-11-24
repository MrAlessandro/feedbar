import Foundation
import Testing
@testable import FeedKit

@Suite struct ParserTests {
    @Test func rss2() throws {
        let feed = try Fixture.parse("rss2.xml")
        #expect(feed.format == .rss2)
        #expect(feed.title == "Example Blog")
        #expect(feed.siteURL == URL(string: "https://example.com/blog/"))
        #expect(feed.selfURL == URL(string: "https://example.com/blog/feed.xml"))
        #expect(feed.ttlMinutes == 60)
        #expect(feed.items.count == 3)

        let first = feed.items[0]
        #expect(first.title == "First post")
        #expect(first.url == URL(string: "https://example.com/blog/first"))
        #expect(first.guid == "tag:example.com,2024:1")
        #expect(first.author == "Jane Doe")
        #expect(first.summary == "Short description")
        #expect(first.publishedAt == utc(2024, 11, 5, 9, 5))

        let second = feed.items[1]
        #expect(second.url == URL(string: "https://example.com/blog/second"), "relative link resolved against the channel link")
        #expect(second.author == "John Smith", "name extracted from 'email (Name)'")
        #expect(second.summary == "Only content, no description.", "falls back to content:encoded")
        #expect(second.publishedAt == utc(2024, 11, 4, 17, 30))

        let third = feed.items[2]
        #expect(third.url == URL(string: "https://example.com/blog/third"), "permalink guid used as link")
        #expect(third.publishedAt == utc(2024, 11, 3, 13, 0))
        #expect(third.title == "Third post")
    }

    @Test func rss1RDF() throws {
        let feed = try Fixture.parse("rss1.rdf")
        #expect(feed.format == .rss1)
        #expect(feed.title == "RDF Site")
        #expect(feed.siteURL == URL(string: "https://example.org/"))
        #expect(feed.items.count == 2)
        #expect(feed.items[0].title == "Item A")
        #expect(feed.items[0].guid == "https://example.org/a", "rdf:about identifies RSS 1.0 items")
        #expect(feed.items[0].summary == "About A")
        #expect(feed.items[0].author == "Alice")
        #expect(feed.items[0].publishedAt == utc(2024, 11, 5, 9, 0))
        #expect(feed.items[1].publishedAt == utc(2024, 11, 4, 10, 0))
    }

    @Test func atom() throws {
        let feed = try Fixture.parse("atom.xml")
        #expect(feed.format == .atom)
        #expect(feed.title == "Atom & Friends")
        #expect(feed.siteURL == URL(string: "https://atom.example.net/"))
        #expect(feed.selfURL == URL(string: "https://atom.example.net/feed.atom"))
        #expect(feed.items.count == 2)

        let first = feed.items[0]
        #expect(first.title == "Hello & welcome", "type=html title")
        #expect(first.url == URL(string: "https://atom.example.net/posts/hello"), "alternate link resolved with xml:base")
        #expect(first.atomID == "urn:uuid:1225c695-cfb8-4ebb-aaaa-80da344efa6a")
        let published = try #require(first.publishedAt)
        #expect(abs(published.timeIntervalSince(utc(2024, 11, 5, 9, 30, millisecond: 123))) < 0.001, "published wins over updated")
        #expect(first.summary == "Plain & simple <not a tag>", "type=text is not treated as markup")
        #expect(first.author == "Entry Author")

        let second = feed.items[1]
        #expect(second.title == "XHTML content", "atom:source must not override the entry")
        #expect(second.url == URL(string: "https://other.example.net/section/relative"), "entry-level xml:base")
        #expect(second.publishedAt == utc(2024, 11, 4, 13, 0), "falls back to updated")
        #expect(second.summary == "First paragraph. Second bold paragraph.")
        #expect(second.author == "Feed Author", "inherits the feed author")
    }

    @Test func jsonFeed() throws {
        let feed = try FeedParser().parse(
            Fixture.data("feed.json"),
            contentType: "application/feed+json",
            baseURL: URL(string: "https://json.example.com/feed.json")!
        )
        #expect(feed.format == .jsonFeed)
        #expect(feed.title == "JSON Example")
        #expect(feed.siteURL == URL(string: "https://json.example.com/"))
        #expect(feed.items.count == 3, "non-object entries are skipped")

        #expect(feed.items[0].title == "JSON item & one")
        #expect(feed.items[0].summary == "Hello JSON")
        #expect(feed.items[0].author == "Item Writer")
        #expect(feed.items[0].publishedAt == utc(2024, 11, 5, 9))

        #expect(feed.items[1].guid == "2", "numeric ids are accepted")
        #expect(feed.items[1].url == URL(string: "https://json.example.com/2"))
        #expect(feed.items[1].title == "An untitled micro post", "untitled posts lead with their text")
        #expect(feed.items[1].summary == nil)
        #expect(feed.items[1].author == "Feed Writer")

        #expect(feed.items[2].url == URL(string: "https://elsewhere.example.com/3"))
        #expect(feed.items[2].publishedAt == utc(2024, 11, 3, 9))
        #expect(feed.items[2].summary == "Sum")
    }

    @Test func jsonDetectedFromBodyWithBOMAndWhitespace() throws {
        var data = Data([0xEF, 0xBB, 0xBF])
        data.append(Data("\n  {\"version\":\"https://jsonfeed.org/version/1\",\"title\":\"T\",\"items\":[]}".utf8))
        let feed = try FeedParser().parse(data, contentType: "text/plain", baseURL: URL(string: "https://x.example.com")!)
        #expect(feed.format == .jsonFeed)
        #expect(feed.title == "T")
    }

    @Test func cdataAndEntities() throws {
        let feed = try Fixture.parse("entities.xml")
        #expect(feed.title == "Café & Crème")
        #expect(feed.items[0].title == "It\u{2019}s \u{201C}quoted\u{201D} \u{2014} café")
        #expect(feed.items[0].summary == "Non breaking\u{2026}", "script, style and comments removed")
        #expect(feed.items[1].title == "AT&T \u{2014} \u{2014} numeric", "C1 control from &#151; mapped as Windows-1252")
        #expect(feed.items[1].summary == "Escaped <markup>")
        #expect(feed.items[2].title == "Double <p>escaped</p>", "escaped tags in titles are meant literally")
        #expect(feed.items[2].summary == "Double-escaped body", "double-escaped markup in summaries is stripped")
    }

    @Test func repairsHTMLEntitiesAndBareAmpersands() throws {
        let feed = try Fixture.parse("repairable.xml")
        #expect(feed.title == "Tom & Jerry News")
        #expect(feed.items.count == 1)
        #expect(feed.items[0].title == "Café © 2024 &unknownentity;")
        #expect(feed.items[0].url == URL(string: "https://repair.example.com/?a=1&b=2"))
        #expect(feed.items[0].summary == "CDATA keeps and & as they are")
    }

    @Test func malformedXMLKeepsCompleteItems() throws {
        let feed = try Fixture.parse("malformed-partial.xml")
        #expect(feed.items.map(\.title) == ["Complete item"])
    }

    @Test func malformedXMLWithoutItemsThrows() {
        #expect(throws: FeedParserError.self) { try Fixture.parse("malformed.xml") }
    }

    @Test func htmlPageIsNotAFeed() {
        #expect(throws: FeedParserError.notAFeed) { try Fixture.parse("not-a-feed.html") }
    }

    @Test func emptyAndInvalidDocuments() {
        let base = URL(string: "https://x.example.com")!
        #expect(throws: FeedParserError.empty) { try FeedParser().parse(Data("  \n".utf8), baseURL: base) }
        #expect(throws: FeedParserError.malformed("invalid JSON")) { try FeedParser().parse(Data("{nope".utf8), baseURL: base) }
        #expect(throws: FeedParserError.notAFeed) { try FeedParser().parse(Data("{\"hello\":1}".utf8), baseURL: base) }
    }

    @Test func missingAndInvalidDatesAreNil() throws {
        let feed = try Fixture.parse("missing-dates.xml")
        #expect(feed.items.count == 3)
        #expect(feed.items.allSatisfy { $0.publishedAt == nil })
    }

    @Test func duplicateGUIDsAreParsedAsIs() throws {
        let feed = try Fixture.parse("duplicate-guids.xml")
        #expect(feed.items.map(\.guid) == ["same-guid", "same-guid", "other-guid"])
    }

    @Test func longSummaryIsTruncatedAtAWordBoundary() throws {
        let summary = try #require(try Fixture.parse("long-summary.xml").items.first?.summary)
        #expect(summary.count <= FeedItem.summaryLimit)
        #expect(summary.hasSuffix("…"))
        #expect(!summary.dropLast().hasSuffix(" "))
        #expect(summary.hasPrefix("Lorem ipsum dolor sit amet"))
    }

    @Test func namespacesAreMatchedByURINotPrefix() throws {
        let rss = try Fixture.parse("prefixes.xml")
        #expect(rss.siteURL == URL(string: "https://prefix.example.com/"), "atom:link must not override the RSS link")
        #expect(rss.selfURL == URL(string: "https://prefix.example.com/rss"))
        #expect(rss.items[0].author == "Prefixed Creator")
        #expect(rss.items[0].summary == "Encoded body")
        #expect(rss.items[0].publishedAt == utc(2024, 11, 5, 9))

        let atom = try Fixture.parse("atom-prefixed.xml")
        #expect(atom.format == .atom)
        #expect(atom.title == "Prefixed Atom")
        #expect(atom.items.map(\.title) == ["E1"])
        #expect(atom.items[0].url == URL(string: "https://pa.example.com/e1"))
    }

    @Test func onlyWebLinksAreAccepted() throws {
        let feed = try Fixture.parse("unsafe-links.xml")
        #expect(feed.siteURL == nil)
        #expect(feed.items.allSatisfy { $0.url == nil })
    }

    @Test func entitiesSurviveADoctype() throws {
        // With a DOCTYPE, libxml2 silently drops entities it doesn't know instead of failing.
        let xml = """
        <?xml version="1.0"?>
        <!DOCTYPE rss PUBLIC "-//Netscape Communications//DTD RSS 0.91//EN" "http://my.netscape.com/publish/formats/rss-0.91.dtd">
        <rss version="0.91"><channel><title>Caf&eacute; &copy; 2024</title><link>https://dtd.example.com/</link>
        <item><title>Item&nbsp;one</title><link>https://dtd.example.com/1</link></item></channel></rss>
        """
        let feed = try FeedParser().parse(Data(xml.utf8), baseURL: URL(string: "https://dtd.example.com/rss")!)
        #expect(feed.title == "Café © 2024")
        #expect(feed.items.first?.title == "Item one")
        #expect(!feed.isPartial)
    }

    @Test func documentsDeclaringEntitiesAreRejected() {
        let payload = String(repeating: "A", count: 10_000)
        let references = String(repeating: "&big;", count: 10_000)
        let xml = """
        <?xml version="1.0"?>
        <!DOCTYPE rss [<!ENTITY big "\(payload)">]>
        <rss version="2.0"><channel><title>T</title><item><title>\(references)</title></item></channel></rss>
        """
        let started = ContinuousClock.now
        #expect(throws: FeedParserError.self) {
            try FeedParser().parse(Data(xml.utf8), baseURL: URL(string: "https://x.example.com")!)
        }
        #expect(ContinuousClock.now - started < .seconds(1))
    }

    @Test func escapedTagsInTitlesAreKept() throws {
        let xml = """
        <rss version="2.0"><channel><title>T</title>
        <item><title>Use &amp;lt;div&amp;gt; sparingly</title><link>https://x.example.com/1</link>
        <description>&amp;lt;p&amp;gt;Double-escaped&amp;lt;/p&amp;gt;</description></item>
        </channel></rss>
        """
        let item = try #require(try FeedParser().parse(Data(xml.utf8), baseURL: URL(string: "https://x.example.com")!).items.first)
        #expect(item.title == "Use <div> sparingly")
        #expect(item.summary == "Double-escaped")
    }

    @Test func jsonFeedToleratesFieldsOfTheWrongType() throws {
        let json = """
        {"version": "https://jsonfeed.org/version/1", "title": "T", "author": "Jane", "home_page_url": 42,
         "items": [{"id": "1", "title": "A", "author": "Joe", "url": ["not", "a", "string"]}, {"id": "2", "title": "B"}]}
        """
        let feed = try FeedParser().parse(Data(json.utf8), baseURL: URL(string: "https://json.example.com/feed.json")!)
        #expect(feed.items.map(\.title) == ["A", "B"])
        #expect(feed.items[0].author == "Joe")
        #expect(feed.items[0].url == nil)
        #expect(feed.items[1].author == "Jane")
        #expect(feed.siteURL == nil)
    }

    @Test func partialParsesAreFlagged() throws {
        #expect(try Fixture.parse("malformed-partial.xml").isPartial)
        #expect(try !Fixture.parse("rss2.xml").isPartial)
    }

    @Test func relativeLinksFallBackToTheFeedURL() throws {
        let xml = """
        <rss version="2.0"><channel><title>T</title>
        <item><title>A</title><link>posts/a</link></item>
        </channel></rss>
        """
        let feed = try FeedParser().parse(Data(xml.utf8), baseURL: URL(string: "https://host.example.com/blog/feed.xml")!)
        #expect(feed.items[0].url == URL(string: "https://host.example.com/blog/posts/a"))
    }
}
