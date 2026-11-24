import Foundation
import Testing
@testable import FeedKit

@Suite struct MergeTests {
    let feedID = UUID()
    let now = utc(2024, 11, 5, 12)

    private func parsed(_ guid: String, title: String? = nil, published: Date? = nil, summary: String? = nil) -> ParsedItem {
        ParsedItem(guid: guid, atomID: nil, title: title ?? guid, url: URL(string: "https://example.com/\(guid)"), summary: summary, author: nil, publishedAt: published)
    }

    @Test func insertsNewItemsAsUnreadInDocumentOrder() {
        var snapshot = StoreSnapshot()
        let outcome = FeedMerger.merge([parsed("a"), parsed("b"), parsed("c")], feedID: feedID, into: &snapshot, now: now)
        #expect(outcome == .init(inserted: 3, changed: true))
        #expect(snapshot.items.allSatisfy { !$0.isRead })
        // Undated items: first in the document sorts first.
        #expect(snapshot.items.sorted(by: FeedItem.displayOrder).map(\.title) == ["a", "b", "c"])
    }

    @Test func remergingTheSameDocumentChangesNothing() {
        var snapshot = StoreSnapshot()
        let document = [parsed("a", published: utc(2024, 11, 1)), parsed("b")]
        FeedMerger.merge(document, feedID: feedID, into: &snapshot, now: now)
        let before = snapshot
        let outcome = FeedMerger.merge(document, feedID: feedID, into: &snapshot, now: now.addingTimeInterval(3600))
        #expect(outcome == .init(inserted: 0, changed: false))
        #expect(snapshot == before)
    }

    @Test func preservesReadStateAndFirstSeenWhileUpdatingContent() throws {
        var snapshot = StoreSnapshot()
        FeedMerger.merge([parsed("a", title: "Old title")], feedID: feedID, into: &snapshot, now: now)
        snapshot.setRead(true, itemIDs: snapshot.items.map(\.id))
        let firstSeen = try #require(snapshot.items.first).firstSeenAt

        let outcome = FeedMerger.merge(
            [parsed("a", title: "New title", summary: "Now with summary")],
            feedID: feedID, into: &snapshot, now: now.addingTimeInterval(600)
        )
        let item = try #require(snapshot.items.first)
        #expect(outcome == .init(inserted: 0, changed: true))
        #expect(item.title == "New title")
        #expect(item.summary == "Now with summary")
        #expect(item.isRead)
        #expect(item.firstSeenAt == firstSeen)
    }

    @Test func duplicateIDsInADocumentAreCollapsed() throws {
        var snapshot = StoreSnapshot()
        let feed = try Fixture.parse("duplicate-guids.xml")
        let outcome = FeedMerger.merge(feed.items, feedID: feedID, into: &snapshot, now: now)
        #expect(outcome.inserted == 2)
        #expect(Set(snapshot.items.map(\.title)) == ["Original", "Other"])
    }

    @Test func keepsAtMostOneHundredNewestItems() {
        var snapshot = StoreSnapshot()
        let document = (0..<150).map { parsed("item\($0)", published: now.addingTimeInterval(-Double($0) * 60)) }
        let outcome = FeedMerger.merge(document, feedID: feedID, into: &snapshot, now: now)
        #expect(outcome.inserted == 100)
        #expect(snapshot.items.count == 100)
        #expect(snapshot.items.contains { $0.title == "item0" })
        #expect(!snapshot.items.contains { $0.title == "item100" })

        // The older half of the document is never re-added.
        let again = FeedMerger.merge(document, feedID: feedID, into: &snapshot, now: now.addingTimeInterval(60))
        #expect(again == .init(inserted: 0, changed: false))
    }

    @Test func dropsOldReadItemsThatLeftTheFeed() {
        let other = UUID()
        var snapshot = StoreSnapshot(items: [
            makeItem("old-read", feedID: feedID, published: utc(2024, 9, 1), isRead: true),
            makeItem("old-unread", feedID: feedID, published: utc(2024, 9, 1)),
            makeItem("recent-read", feedID: feedID, published: utc(2024, 11, 1), isRead: true),
            makeItem("old-read-still-listed", feedID: feedID, published: utc(2024, 9, 1), isRead: true),
            makeItem("other-feed", feedID: other, published: utc(2024, 1, 1), isRead: true),
        ])
        let document = [ParsedItem(guid: "old-read-still-listed", atomID: nil, title: "old-read-still-listed", url: nil, summary: nil, author: nil, publishedAt: utc(2024, 9, 1))]
        let outcome = FeedMerger.merge(document, feedID: feedID, into: &snapshot, now: now)
        #expect(outcome == .init(inserted: 0, changed: true))
        #expect(Set(snapshot.items.map(\.title)) == ["old-unread", "recent-read", "old-read-still-listed", "other-feed"])
    }

    @Test func itemsThatLeftTheFeedKeepTheirReadState() {
        var snapshot = StoreSnapshot()
        FeedMerger.merge([parsed("a"), parsed("b")], feedID: feedID, into: &snapshot, now: now)
        snapshot.setRead(true, itemIDs: snapshot.items.map(\.id))
        // "a" leaves the feed; "b" stays and must keep its read state.
        FeedMerger.merge([parsed("b")], feedID: feedID, into: &snapshot, now: now.addingTimeInterval(60))
        #expect(snapshot.items.allSatisfy { $0.isRead })
        #expect(snapshot.items.count == 2, "recent items that left the feed are kept")
    }

    @Test func itemsOlderThanTheReadLifetimeArriveRead() {
        var snapshot = StoreSnapshot()
        FeedMerger.merge(
            [parsed("old", published: utc(2024, 9, 1)), parsed("recent", published: utc(2024, 11, 1)), parsed("undated")],
            feedID: feedID, into: &snapshot, now: now
        )
        let readState = Dictionary(uniqueKeysWithValues: snapshot.items.map { ($0.title, $0.isRead) })
        #expect(readState == ["old": true, "recent": false, "undated": false])
    }

    @Test func incompleteDocumentsDontDropReadItems() {
        var snapshot = StoreSnapshot(items: [makeItem("old-read", feedID: feedID, published: utc(2024, 9, 1), isRead: true)])
        let empty = FeedMerger.merge([], feedID: feedID, into: &snapshot, now: now, documentIsComplete: false)
        #expect(empty == .init(inserted: 0, changed: false))
        let complete = FeedMerger.merge([parsed("new")], feedID: feedID, into: &snapshot, now: now)
        #expect(complete.changed)
        #expect(snapshot.items.map(\.title) == ["new"], "a complete document lets old read items go")
    }
}
