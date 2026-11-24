import Foundation

/// Merges freshly parsed items into the store and applies retention.
public enum FeedMerger {
    public static let maxItemsPerFeed = 100
    public static let readItemLifetime: TimeInterval = 30 * 24 * 60 * 60

    public struct Outcome: Equatable, Sendable {
        /// Items that weren't stored before and survived retention.
        public var inserted: Int
        /// Whether the feed's stored items differ in any way.
        public var changed: Bool
    }

    /// Upserts `parsedItems` (in document order) for one feed.
    ///
    /// Existing items keep `isRead` and `firstSeenAt`; their title, link, summary, author and date
    /// are refreshed. New items that are already older than `readItemLifetime` arrive read: such
    /// an item is either an old backlog entry or one that retention dropped and the feed lists
    /// again, and neither should show up as unread.
    ///
    /// Retention keeps at most `maxItemsPerFeed` items, newest first, and drops read items older
    /// than `readItemLifetime`. Items present in the document are always kept, otherwise they would
    /// be dropped and then re-added on the next fetch.
    ///
    /// - Parameter documentIsComplete: Pass `false` for a truncated document or one with no items
    ///   at all. Read items then aren't dropped for being missing from it.
    @discardableResult
    public static func merge(
        _ parsedItems: [ParsedItem],
        feedID: Feed.ID,
        into snapshot: inout StoreSnapshot,
        now: Date,
        documentIsComplete: Bool = true
    ) -> Outcome {
        var seen = Set<FeedItem.ID>()
        var incoming: [(position: Int, id: FeedItem.ID, item: ParsedItem)] = []
        for (position, item) in parsedItems.enumerated() {
            let id = item.id(feedID: feedID)
            if seen.insert(id).inserted { incoming.append((position, id, item)) }
        }
        if incoming.count > maxItemsPerFeed {
            // Keep the newest; undated items count as new, ties keep document order.
            incoming.sort { lhs, rhs in
                let left = lhs.item.publishedAt ?? now, right = rhs.item.publishedAt ?? now
                return left != right ? left > right : lhs.position < rhs.position
            }
            incoming = Array(incoming.prefix(maxItemsPerFeed)).sorted { $0.position < $1.position }
        }
        let documentIDs = Set(incoming.map(\.id))
        let readCutoff = now.addingTimeInterval(-readItemLifetime)

        let before = snapshot.items.filter { $0.feedID == feedID }
        var byID = Dictionary(before.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        for (offset, entry) in incoming.enumerated() {
            let parsed = entry.item
            if var existing = byID[entry.id] {
                existing.title = parsed.title
                if let url = parsed.url { existing.url = url }
                if let summary = parsed.summary { existing.summary = summary }
                if let author = parsed.author { existing.author = author }
                if let publishedAt = parsed.publishedAt { existing.publishedAt = publishedAt }
                byID[entry.id] = existing
            } else {
                byID[entry.id] = FeedItem(
                    id: entry.id,
                    feedID: feedID,
                    title: parsed.title,
                    url: parsed.url,
                    summary: parsed.summary,
                    author: parsed.author,
                    publishedAt: parsed.publishedAt,
                    // A millisecond apart per position keeps undated items in document order.
                    firstSeenAt: now.addingTimeInterval(-Double(offset) / 1000),
                    isRead: (parsed.publishedAt ?? now) < readCutoff
                )
            }
        }

        var freeSlots = maxItemsPerFeed - documentIDs.count
        var kept: [FeedItem] = []
        for item in byID.values.sorted(by: FeedItem.displayOrder) {
            if documentIDs.contains(item.id) {
                kept.append(item)
            } else if freeSlots > 0, !(documentIsComplete && item.isRead && item.sortDate < readCutoff) {
                kept.append(item)
                freeSlots -= 1
            }
        }

        let beforeIDs = Set(before.map(\.id))
        let outcome = Outcome(
            inserted: kept.reduce(0) { beforeIDs.contains($1.id) ? $0 : $0 + 1 },
            changed: Set(before) != Set(kept)
        )
        if outcome.changed {
            snapshot.items.removeAll { $0.feedID == feedID }
            snapshot.items.append(contentsOf: kept)
        }
        return outcome
    }
}
