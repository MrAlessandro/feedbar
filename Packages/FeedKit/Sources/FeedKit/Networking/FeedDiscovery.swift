import Foundation

/// A feed advertised by a web page.
public struct DiscoveredFeed: Sendable, Hashable, Identifiable {
    public var url: URL
    public var title: String?

    public var id: URL { url }

    public init(url: URL, title: String?) {
        self.url = url
        self.title = title
    }
}

/// Finds the feeds a web page links with `<link rel="alternate" type="application/rss+xml">` and
/// its Atom and JSON Feed equivalents.
public enum FeedDiscovery {
    static let feedTypes: Set<String> = [
        "application/rss+xml", "application/atom+xml", "application/feed+json", "application/rdf+xml",
    ]

    /// In page order, without duplicates; comment feeds come last.
    public static func feeds(inHTML data: Data, baseURL: URL) -> [DiscoveredFeed] {
        var seen = Set<URL>()
        let feeds = HTMLLinks.links(in: data, baseURL: baseURL)
            .filter { link in
                !link.rel.isDisjoint(with: ["alternate", "feed"]) && link.type.map(feedTypes.contains) == true
            }
            .filter { seen.insert($0.url).inserted }
            .map { DiscoveredFeed(url: $0.url, title: $0.title) }
        // Blogs often list "Comments Feed" next to the posts feed; the posts feed is the one people want.
        let isCommentFeed = { (feed: DiscoveredFeed) in feed.title?.lowercased().contains("comment") == true }
        return feeds.filter { !isCommentFeed($0) } + feeds.filter(isCommentFeed)
    }

    /// Whether a document that failed to parse as a feed is a web page worth searching for links.
    public static func looksLikeHTML(_ data: Data, contentType: String?) -> Bool {
        if let contentType = contentType?.lowercased(), contentType.contains("html") { return true }
        let head = String(decoding: data.prefix(1024), as: UTF8.self).lowercased()
        return head.contains("<!doctype html") || head.contains("<html")
    }
}
