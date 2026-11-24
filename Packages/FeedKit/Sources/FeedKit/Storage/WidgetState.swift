import Foundation

/// Small shared settings and widget state kept in the App Group's `UserDefaults` suite.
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

    private let storage: any KeyValueStorage

    /// - Parameter suiteName: The App Group identifier; `nil` uses `UserDefaults.standard`.
    public init(suiteName: String?) {
        storage = UserDefaultsStorage(suiteName: suiteName)
    }

    /// Tests inject in-memory storage, so they never leave preference files behind.
    init(storage: any KeyValueStorage) {
        self.storage = storage
    }

    // MARK: Refresh interval

    public var refreshIntervalMinutes: Int {
        let value = storage.value(forKey: Keys.refreshIntervalMinutes) as? Int ?? 0
        return Self.allowedRefreshIntervals.contains(value) ? value : Self.defaultRefreshIntervalMinutes
    }

    public var refreshInterval: TimeInterval {
        TimeInterval(refreshIntervalMinutes * 60)
    }

    public func setRefreshIntervalMinutes(_ minutes: Int) {
        storage.setValue(minutes, forKey: Keys.refreshIntervalMinutes)
    }

    // MARK: Last refresh

    /// Last time a refresh of all feeds fetched at least one feed successfully.
    public var lastSuccessfulRefresh: Date? {
        storage.value(forKey: Keys.lastSuccessfulRefresh) as? Date
    }

    public func setLastSuccessfulRefresh(_ date: Date) {
        storage.setValue(date, forKey: Keys.lastSuccessfulRefresh)
    }

    // MARK: Paging

    /// The page selected for a widget configuration (see `FeedFilter.key`); 0 once it expires.
    public func page(for configKey: String, now: Date = Date()) -> Int {
        guard let entry = storage.value(forKey: Keys.pagePrefix + configKey) as? [String: Any],
              let page = entry["index"] as? Int,
              let updatedAt = entry["updatedAt"] as? Date,
              now.timeIntervalSince(updatedAt) < Self.pageLifetime else {
            return 0
        }
        return max(page, 0)
    }

    public func setPage(_ page: Int, for configKey: String, now: Date = Date()) {
        storage.setValue(page <= 0 ? nil : ["index": page, "updatedAt": now], forKey: Keys.pagePrefix + configKey)
    }
}

/// Property-list values by key.
protocol KeyValueStorage: Sendable {
    func value(forKey key: String) -> Any?
    /// `nil` removes the value.
    func setValue(_ value: Any?, forKey key: String)
}

/// `UserDefaults` isn't `Sendable`, so only the suite name is kept and the defaults object is
/// looked up on each access (cheap: suites are cached by the system).
private struct UserDefaultsStorage: KeyValueStorage {
    let suiteName: String?

    private var defaults: UserDefaults {
        suiteName.flatMap(UserDefaults.init(suiteName:)) ?? .standard
    }

    func value(forKey key: String) -> Any? {
        defaults.object(forKey: key)
    }

    func setValue(_ value: Any?, forKey key: String) {
        if let value {
            defaults.set(value, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }
}
