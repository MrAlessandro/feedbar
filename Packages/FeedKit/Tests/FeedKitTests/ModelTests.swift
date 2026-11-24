import Foundation
import Testing
@testable import FeedKit

@Suite struct ItemIdentityTests {
    let feedID = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
    let link = URL(string: "https://example.com/post")!

    @Test func prefersGUIDThenAtomIDThenLinkThenHash() {
        let prefix = feedID.uuidString + ":"
        #expect(FeedItem.makeID(feedID: feedID, guid: "g", atomID: "a", link: link, title: "t", publishedAt: nil) == prefix + "g")
        #expect(FeedItem.makeID(feedID: feedID, guid: nil, atomID: "a", link: link, title: "t", publishedAt: nil) == prefix + "a")
        #expect(FeedItem.makeID(feedID: feedID, guid: "  ", atomID: nil, link: link, title: "t", publishedAt: nil) == prefix + link.absoluteString)
        let hashed = FeedItem.makeID(feedID: feedID, guid: nil, atomID: nil, link: nil, title: "t", publishedAt: nil)
        #expect(hashed.hasPrefix(prefix))
        #expect(hashed.count == prefix.count + 64, "sha256 hex digest")
    }

    @Test func hashFallbackIsStableAndDistinguishesTitleAndDate() {
        let date = utc(2024, 11, 5)
        let a = FeedItem.makeID(feedID: feedID, guid: nil, atomID: nil, link: nil, title: "Title", publishedAt: date)
        #expect(a == FeedItem.makeID(feedID: feedID, guid: nil, atomID: nil, link: nil, title: "Title", publishedAt: date))
        #expect(a != FeedItem.makeID(feedID: feedID, guid: nil, atomID: nil, link: nil, title: "Other", publishedAt: date))
        #expect(a != FeedItem.makeID(feedID: feedID, guid: nil, atomID: nil, link: nil, title: "Title", publishedAt: nil))
    }

    @Test func identityIsScopedToTheFeed() {
        let other = UUID()
        #expect(FeedItem.makeID(feedID: feedID, guid: "g", atomID: nil, link: nil, title: "", publishedAt: nil)
            != FeedItem.makeID(feedID: other, guid: "g", atomID: nil, link: nil, title: "", publishedAt: nil))
    }
}

@Suite struct FeedFilterTests {
    @Test func keyRoundTrips() throws {
        let id = UUID()
        for filter in [FeedFilter(), FeedFilter(unreadOnly: true), FeedFilter(feedID: id), FeedFilter(feedID: id, unreadOnly: true)] {
            #expect(FeedFilter(key: filter.key) == filter)
        }
        #expect(FeedFilter().key == "all")
        #expect(FeedFilter(key: "nonsense") == nil)
    }

    @Test func filtersAndSortsNewestFirst() {
        let a = UUID(), b = UUID()
        let snapshot = StoreSnapshot(feeds: [], items: [
            makeItem("old", feedID: a, published: utc(2024, 1, 1)),
            makeItem("new", feedID: a, published: utc(2024, 3, 1), isRead: true),
            makeItem("mid", feedID: b, published: utc(2024, 2, 1)),
            makeItem("undated", feedID: b, firstSeen: utc(2024, 4, 1)),
        ])
        #expect(FeedFilter().items(in: snapshot).map(\.title) == ["undated", "new", "mid", "old"])
        #expect(FeedFilter(feedID: a).items(in: snapshot).map(\.title) == ["new", "old"])
        #expect(FeedFilter(feedID: a, unreadOnly: true).items(in: snapshot).map(\.title) == ["old"])
        #expect(snapshot.unreadCount == 3)
    }

    @Test func pagesAreClamped() {
        let id = UUID()
        let items = (0..<10).map { makeItem("\($0)", feedID: id) }
        let first = ItemPage(items: items, pageSize: 4, requestedIndex: 0)
        #expect(first.items.count == 4 && first.pageCount == 3 && !first.hasPrevious && first.hasNext)
        let last = ItemPage(items: items, pageSize: 4, requestedIndex: 7)
        #expect(last.index == 2 && last.items.count == 2 && last.hasPrevious && !last.hasNext)
        let empty = ItemPage(items: [], pageSize: 4, requestedIndex: 3)
        #expect(empty.index == 0 && empty.items.isEmpty && empty.pageCount == 1 && !empty.hasNext)
    }
}

@Suite struct DeepLinkTests {
    @Test(arguments: [
        "11111111-2222-3333-4444-555555555555:https://example.com/a?b=c&d=e+f#g",
        "id:with spaces/and/slashes",
        "id:ünïcödé ✓",
        "id:%41%",
    ])
    func openItemRoundTrips(_ id: String) {
        let url = DeepLink.openItem(id).url
        #expect(url.scheme == "feedbar")
        #expect(DeepLink(url: url) == .openItem(id))
    }

    @Test func otherLinks() {
        #expect(DeepLink(url: DeepLink.app.url) == .app)
        #expect(DeepLink(url: URL(string: "feedbar://unknown")!) == nil)
        #expect(DeepLink(url: URL(string: "https://open?item=x")!) == nil)
        #expect(DeepLink(url: URL(string: "feedbar://open")!) == nil)
    }
}

@Suite struct FeedAddressTests {
    @Test(arguments: [
        ("example.com/feed.xml", "https://example.com/feed.xml"),
        ("  https://example.com/rss  ", "https://example.com/rss"),
        ("http://example.com/rss", "http://example.com/rss"),
        ("feed://example.com/rss", "https://example.com/rss"),
        ("feed:https://example.com/rss", "https://example.com/rss"),
    ])
    func normalizes(_ input: String, _ expected: String) {
        #expect(FeedAddress.url(from: input)?.absoluteString == expected)
    }

    @Test(arguments: ["", "   ", "ftp://example.com/feed", "file:///etc/passwd", "https://"])
    func rejects(_ input: String) {
        #expect(FeedAddress.url(from: input) == nil)
    }
}

@Suite struct SnapshotTests {
    @Test func removingAFeedRemovesItsItems() {
        let keep = Feed(url: URL(string: "https://a.example.com")!, title: "A")
        let drop = Feed(url: URL(string: "https://b.example.com")!, title: "B")
        var snapshot = StoreSnapshot(feeds: [keep, drop], items: [makeItem("1", feedID: keep.id), makeItem("2", feedID: drop.id)])
        snapshot.removeFeed(id: drop.id)
        #expect(snapshot.feeds == [keep])
        #expect(snapshot.items.map(\.feedID) == [keep.id])
    }

    @Test func setReadReportsChanges() {
        let id = UUID()
        var snapshot = StoreSnapshot(items: [makeItem("1", feedID: id), makeItem("2", feedID: id, isRead: true)])
        #expect(snapshot.setRead(true, itemIDs: snapshot.items.map(\.id)) == 1)
        #expect(snapshot.unreadCount == 0)
    }

    @Test func visibleDifferencesIgnorePollingMetadata() {
        let feed = Feed(url: URL(string: "https://a.example.com")!, title: "A")
        let base = StoreSnapshot(feeds: [feed], items: [makeItem("1", feedID: feed.id), makeItem("2", feedID: feed.id)])

        var polled = base
        polled.feeds[0].etag = "\"x\""
        polled.feeds[0].nextFetchAt = Date()
        polled.feeds[0].lastFetchedAt = Date()
        polled.items.reverse()
        #expect(!polled.differsVisibly(from: base))

        var read = base
        read.setRead(true, itemIDs: [read.items[0].id])
        #expect(read.differsVisibly(from: base))

        var failing = base
        failing.feeds[0].lastError = "HTTP 500"
        #expect(failing.differsVisibly(from: base))

        var renamed = base
        renamed.feeds[0].customTitle = "Mine"
        #expect(renamed.differsVisibly(from: base))
    }

    @Test func displayTitleFallsBack() {
        var feed = Feed(url: URL(string: "https://host.example.com/feed")!, title: "")
        #expect(feed.displayTitle == "host.example.com")
        feed.title = "Feed"
        #expect(feed.displayTitle == "Feed")
        feed.customTitle = "Mine"
        #expect(feed.displayTitle == "Mine")
    }
}
