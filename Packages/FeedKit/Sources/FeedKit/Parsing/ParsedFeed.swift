import Foundation

/// Format-independent result of parsing a feed document.
public struct ParsedFeed: Sendable, Hashable {
    public enum Format: String, Sendable {
        case rss2, rss1, atom, jsonFeed
    }

    public var format: Format
    public var title: String?
    /// The site the feed belongs to (RSS channel `link`, Atom alternate link, JSON Feed `home_page_url`).
    public var siteURL: URL?
    /// The feed's own URL as declared by the document (`atom:link rel="self"`, `feed_url`). Informational.
    public var selfURL: URL?
    /// RSS `<ttl>`, in minutes.
    public var ttlMinutes: Int?
    /// In document order.
    public var items: [ParsedItem]
    /// The XML was malformed and only the items before the error were read.
    public var isPartial = false
}

public struct ParsedItem: Sendable, Hashable {
    /// RSS `guid`, RSS 1.0 `rdf:about` or JSON Feed `id`.
    public var guid: String?
    /// Atom `id`.
    public var atomID: String?
    /// Plain text; never empty.
    public var title: String
    /// Absolute http(s) URL.
    public var url: URL?
    /// Plain text, at most `FeedItem.summaryLimit` characters.
    public var summary: String?
    public var author: String?
    public var publishedAt: Date?

    public func id(feedID: UUID) -> FeedItem.ID {
        FeedItem.makeID(feedID: feedID, guid: guid, atomID: atomID, link: url, title: title, publishedAt: publishedAt)
    }
}

public enum FeedParserError: Error, Equatable, Sendable, LocalizedError {
    case empty
    case notAFeed
    case malformed(String)

    public var errorDescription: String? {
        switch self {
        case .empty: "The server returned an empty document."
        case .notAFeed: "This address doesn't point to an RSS, Atom or JSON feed."
        case .malformed(let reason): "The feed couldn't be read: \(reason)"
        }
    }
}
