import Foundation

/// Everything FeedBar persists in the App Group container.
public struct StoreSnapshot: Codable, Sendable, Hashable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var feeds: [Feed]
    public var items: [FeedItem]
    public var updatedAt: Date

    public init(feeds: [Feed] = [], items: [FeedItem] = [], updatedAt: Date = .distantPast) {
        self.schemaVersion = Self.currentSchemaVersion
        self.feeds = feeds
        self.items = items
        self.updatedAt = updatedAt
    }

    public static var empty: StoreSnapshot { StoreSnapshot() }

    public func feed(id: Feed.ID) -> Feed? {
        feeds.first { $0.id == id }
    }

    public var unreadCount: Int {
        items.reduce(0) { $1.isRead ? $0 : $0 + 1 }
    }

    /// Removes a feed and all of its items.
    public mutating func removeFeed(id: Feed.ID) {
        feeds.removeAll { $0.id == id }
        items.removeAll { $0.feedID == id }
    }

    /// Whether anything shown in the UI differs: items (content or read state) or a feed's name,
    /// site or error state. Polling metadata such as validators and schedules is ignored.
    public func differsVisibly(from other: StoreSnapshot) -> Bool {
        feeds.map(\.visibleState) != other.feeds.map(\.visibleState)
            || items.count != other.items.count
            || Set(items) != Set(other.items)
    }

    /// Sets the read flag of the given items; returns how many actually changed.
    @discardableResult
    public mutating func setRead(_ isRead: Bool, itemIDs: some Collection<FeedItem.ID>) -> Int {
        let ids = Set(itemIDs)
        var changed = 0
        for index in items.indices where ids.contains(items[index].id) && items[index].isRead != isRead {
            items[index].isRead = isRead
            changed += 1
        }
        return changed
    }

    // MARK: Codable with migration

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, feeds, items, updatedAt
    }

    public struct UnsupportedSchemaVersion: Error, Equatable {
        public let version: Int
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let version = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        switch version {
        case 1:
            feeds = try container.decode([Feed].self, forKey: .feeds)
            items = try container.decode([FeedItem].self, forKey: .items)
            updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        // Future versions: decode the old layout here and convert it to the current one.
        default:
            throw UnsupportedSchemaVersion(version: version)
        }
        schemaVersion = Self.currentSchemaVersion
    }
}
