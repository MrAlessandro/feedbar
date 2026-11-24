import Foundation

/// A subscribed feed plus its polling state.
public struct Feed: Identifiable, Codable, Sendable, Hashable {
    public let id: UUID
    /// Feed URL; updated when the server answers with a permanent redirect (301/308).
    public var url: URL
    /// Title from the feed document.
    public var title: String
    /// Title set by the user; takes precedence over `title` when non-empty.
    public var customTitle: String?
    public var siteURL: URL?
    public var etag: String?
    public var lastModified: String?
    /// Last successful fetch (200 or 304).
    public var lastFetchedAt: Date?
    /// The feed is not polled before this date unless a refresh is forced.
    public var nextFetchAt: Date?
    public var lastError: String?
    public var consecutiveFailures: Int
    /// RSS `<ttl>` from the last full response, kept so it still applies after 304 responses.
    public var ttlMinutes: Int?

    public init(
        id: UUID = UUID(),
        url: URL,
        title: String,
        customTitle: String? = nil,
        siteURL: URL? = nil,
        etag: String? = nil,
        lastModified: String? = nil,
        lastFetchedAt: Date? = nil,
        nextFetchAt: Date? = nil,
        lastError: String? = nil,
        consecutiveFailures: Int = 0,
        ttlMinutes: Int? = nil
    ) {
        self.id = id
        self.url = url
        self.title = title
        self.customTitle = customTitle
        self.siteURL = siteURL
        self.etag = etag
        self.lastModified = lastModified
        self.lastFetchedAt = lastFetchedAt
        self.nextFetchAt = nextFetchAt
        self.lastError = lastError
        self.consecutiveFailures = consecutiveFailures
        self.ttlMinutes = ttlMinutes
    }

    /// The name to show in the UI.
    public var displayTitle: String {
        if let customTitle, !customTitle.isEmpty { return customTitle }
        if !title.isEmpty { return title }
        return url.host() ?? url.absoluteString
    }

    /// The parts of a feed a user can see; used to decide whether a refresh changed anything visible.
    var visibleState: VisibleState {
        VisibleState(displayTitle: displayTitle, siteURL: siteURL, hasError: lastError != nil)
    }

    struct VisibleState: Equatable {
        let displayTitle: String
        let siteURL: URL?
        let hasError: Bool
    }
}
