import CryptoKit
import Foundation

/// A single article of a feed.
public struct FeedItem: Identifiable, Codable, Sendable, Hashable {
    /// Stable identity, see `FeedItem.makeID`.
    public let id: String
    public let feedID: UUID
    /// Plain text: tags stripped, entities decoded, whitespace collapsed.
    public var title: String
    /// Absolute http(s) URL of the article.
    public var url: URL?
    /// Plain text, at most `FeedItem.summaryLimit` characters.
    public var summary: String?
    public var author: String?
    public var publishedAt: Date?
    public var firstSeenAt: Date
    public var isRead: Bool

    public static let summaryLimit = 280

    public init(
        id: String,
        feedID: UUID,
        title: String,
        url: URL? = nil,
        summary: String? = nil,
        author: String? = nil,
        publishedAt: Date? = nil,
        firstSeenAt: Date,
        isRead: Bool = false
    ) {
        self.id = id
        self.feedID = feedID
        self.title = title
        self.url = url
        self.summary = summary
        self.author = author
        self.publishedAt = publishedAt
        self.firstSeenAt = firstSeenAt
        self.isRead = isRead
    }

    /// Display sort key (newest first).
    public var sortDate: Date { publishedAt ?? firstSeenAt }

    /// Newest-first ordering used everywhere items are listed.
    public static func displayOrder(_ lhs: FeedItem, _ rhs: FeedItem) -> Bool {
        if lhs.sortDate != rhs.sortDate { return lhs.sortDate > rhs.sortDate }
        if lhs.firstSeenAt != rhs.firstSeenAt { return lhs.firstSeenAt > rhs.firstSeenAt }
        return lhs.id < rhs.id
    }

    /// `feedID:(guid ?? atom:id ?? absolute link ?? sha256(title + publishedAt))`.
    public static func makeID(
        feedID: UUID,
        guid: String?,
        atomID: String?,
        link: URL?,
        title: String,
        publishedAt: Date?
    ) -> String {
        let key: String
        if let guid = nonEmpty(guid) {
            key = guid
        } else if let atomID = nonEmpty(atomID) {
            key = atomID
        } else if let link {
            key = link.absoluteString
        } else {
            let date = publishedAt.map { String($0.timeIntervalSince1970) } ?? ""
            let digest = SHA256.hash(data: Data((title + date).utf8))
            key = digest.map { String(format: "%02x", $0) }.joined()
        }
        return feedID.uuidString + ":" + key
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}
