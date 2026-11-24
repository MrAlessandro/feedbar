import Foundation

/// Which items a widget (or the popover) shows: one feed or all feeds, optionally unread only.
public struct FeedFilter: Hashable, Sendable {
    public var feedID: Feed.ID?
    public var unreadOnly: Bool

    public init(feedID: Feed.ID? = nil, unreadOnly: Bool = false) {
        self.feedID = feedID
        self.unreadOnly = unreadOnly
    }

    /// Stable string form, used as the widget configuration key: `all`, `all+unread`, `<uuid>`, `<uuid>+unread`.
    public var key: String {
        (feedID?.uuidString ?? Self.allKey) + (unreadOnly ? Self.unreadSuffix : "")
    }

    public init?(key: String) {
        var base = Substring(key)
        let unreadOnly = base.hasSuffix(Self.unreadSuffix)
        if unreadOnly { base = base.dropLast(Self.unreadSuffix.count) }
        if base == Self.allKey {
            self.init(feedID: nil, unreadOnly: unreadOnly)
        } else if let id = UUID(uuidString: String(base)) {
            self.init(feedID: id, unreadOnly: unreadOnly)
        } else {
            return nil
        }
    }

    /// The feeds this filter covers; `nil` means all feeds.
    public var feedIDs: [Feed.ID]? { feedID.map { [$0] } }

    public func matches(_ item: FeedItem) -> Bool {
        (feedID == nil || item.feedID == feedID) && (!unreadOnly || !item.isRead)
    }

    /// Matching items, newest first.
    public func items(in snapshot: StoreSnapshot) -> [FeedItem] {
        snapshot.items.filter(matches).sorted(by: FeedItem.displayOrder)
    }

    private static let allKey = "all"
    private static let unreadSuffix = "+unread"
}

/// One page of items for a paged list.
public struct ItemPage: Sendable, Equatable {
    public let items: [FeedItem]
    /// Zero-based page index, clamped to the available pages.
    public let index: Int
    public let pageCount: Int

    public var hasPrevious: Bool { index > 0 }
    public var hasNext: Bool { index + 1 < pageCount }

    public init(items allItems: [FeedItem], pageSize: Int, requestedIndex: Int) {
        let size = max(pageSize, 1)
        let count = max((allItems.count + size - 1) / size, 1)
        let index = min(max(requestedIndex, 0), count - 1)
        let start = min(index * size, allItems.count)
        let end = min(start + size, allItems.count)
        self.items = Array(allItems[start..<end])
        self.index = index
        self.pageCount = count
    }
}
