import Foundation

/// Small shared settings and widget state kept in the App Group's `UserDefaults` suite.
///
/// `UserDefaults` isn't `Sendable`, so only the suite name is stored and the defaults object is
/// looked up on each access (cheap: suites are cached by the system).
public struct WidgetState: Sendable {
    public enum Keys {
        public static let refreshIntervalMinutes = "refreshIntervalMinutes"
        public static let lastSuccessfulRefresh = "lastSuccessfulRefresh"
        static let pagePrefix = "page."
    }

    public static let defaultRefreshIntervalMinutes = 30
    public static let allowedRefreshIntervals = [15, 30, 60]
    /// A page selection older than this is ignored, so a widget left on page 3 returns to the newest items.
    public static let pageLifetime: TimeInterval = 15 * 60
    /// Data older than this is shown as stale ("Updated 3 hr ago").
    public static let staleAge: TimeInterval = 2 * 60 * 60

    /// `nil` uses `UserDefaults.standard`.
    public let suiteName: String?

    public init(suiteName: String?) {
        self.suiteName = suiteName
    }

    private var defaults: UserDefaults {
        suiteName.flatMap(UserDefaults.init(suiteName:)) ?? .standard
    }

    // MARK: Refresh interval

    public var refreshIntervalMinutes: Int {
        let value = defaults.integer(forKey: Keys.refreshIntervalMinutes)
        return Self.allowedRefreshIntervals.contains(value) ? value : Self.defaultRefreshIntervalMinutes
    }

    public var refreshInterval: TimeInterval {
        TimeInterval(refreshIntervalMinutes * 60)
    }

    public func setRefreshIntervalMinutes(_ minutes: Int) {
        defaults.set(minutes, forKey: Keys.refreshIntervalMinutes)
    }

    // MARK: Last refresh

    /// Last time a refresh of all feeds fetched at least one feed successfully.
    public var lastSuccessfulRefresh: Date? {
        defaults.object(forKey: Keys.lastSuccessfulRefresh) as? Date
    }

    public func setLastSuccessfulRefresh(_ date: Date) {
        defaults.set(date, forKey: Keys.lastSuccessfulRefresh)
    }

    // MARK: Paging

    /// The page selected for a widget configuration (see `FeedFilter.key`); 0 once it expires.
    public func page(for configKey: String, now: Date = Date()) -> Int {
        guard let entry = defaults.dictionary(forKey: Keys.pagePrefix + configKey),
              let page = entry["index"] as? Int,
              let updatedAt = entry["updatedAt"] as? Date,
              now.timeIntervalSince(updatedAt) < Self.pageLifetime else {
            return 0
        }
        return max(page, 0)
    }

    public func setPage(_ page: Int, for configKey: String, now: Date = Date()) {
        if page <= 0 {
            defaults.removeObject(forKey: Keys.pagePrefix + configKey)
        } else {
            defaults.set(["index": page, "updatedAt": now], forKey: Keys.pagePrefix + configKey)
        }
    }
}
