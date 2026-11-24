import AppIntents
import FeedKit
import WidgetKit

/// Everything a widget view needs, precomputed as plain values.
struct FeedEntry: TimelineEntry {
    enum Content: Equatable {
        case items
        case noFeeds
        case feedMissing
        case unavailable
    }

    var date: Date
    var content: Content
    /// `FeedFilter.key` of the configuration; identifies the page state and the intents' target.
    var configKey: String
    var title: String
    var isAllFeeds: Bool
    var unreadOnly: Bool
    var items: [WidgetItem] = []
    var unreadCount = 0
    var page = 0
    var pageCount = 1
    var lastUpdated: Date?
    var isStale = false
    var errorHint: String?
    /// Site icon of the configured feed (single-feed widgets).
    var feedIcon: Data?

    var hasPrevious: Bool { page > 0 }
    var hasNext: Bool { page + 1 < pageCount }
}

struct WidgetItem: Identifiable, Hashable {
    let id: FeedItem.ID
    let title: String
    let source: String
    let date: Date
    let summary: String?
    let isRead: Bool
    /// `feedbar://open?item=…`
    let url: URL
    /// Site icon of the item's feed: a small PNG from the App Group's favicon cache.
    var icon: Data?
}

struct Provider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> FeedEntry {
        .sample(family: context.family)
    }

    /// From the cache only, never the network.
    func snapshot(for configuration: SelectFeedIntent, in context: Context) async -> FeedEntry {
        let entry = FeedEntry.make(configuration: configuration, family: context.family, now: Date())
        if context.isPreview, entry.items.isEmpty {
            return .sample(family: context.family) // the widget gallery shows sample headlines until there's data
        }
        return entry
    }

    func timeline(for configuration: SelectFeedIntent, in context: Context) async -> Timeline<FeedEntry> {
        let state = AppGroup.widgetState
        await refreshIfAppLooksIdle(configuration.filter, state: state)
        let now = Date()
        let entry = FeedEntry.make(configuration: configuration, family: context.family, now: now)
        Log.widget.debug("Timeline for \(configuration.filter.key, privacy: .public): \(entry.items.count) items, page \(entry.page + 1)/\(entry.pageCount)")
        return Timeline(entries: [entry], policy: .after(now.addingTimeInterval(state.refreshInterval)))
    }

    /// The app refreshes feeds while it runs. If its last refresh is older than two intervals it
    /// probably isn't running, so refresh the configured feeds here: best effort, bounded by a
    /// short deadline, and still respecting each feed's `nextFetchAt`.
    private func refreshIfAppLooksIdle(_ filter: FeedFilter, state: WidgetState) async {
        let threshold = Date().addingTimeInterval(-2 * state.refreshInterval)
        guard (state.lastSuccessfulRefresh ?? .distantPast) < threshold,
              let store = try? AppGroup.store() else {
            return
        }
        Log.widget.info("App looks idle; refreshing \(filter.key, privacy: .public) from the widget")
        let refresher = FeedRefresher(store: store, fetcher: FeedFetcher(), state: state)
        _ = await refresher.refresh(feeds: filter.feedIDs, deadline: .seconds(8))
    }
}

extension FeedEntry {
    /// Items per page for each family.
    static func pageSize(for family: WidgetFamily) -> Int {
        switch family {
        case .systemSmall: 1
        case .systemLarge: 8
        case .systemExtraLarge: 12
        default: 4
        }
    }

    /// Only families with paging controls use the stored page; the others always show the newest items.
    static func isPaged(_ family: WidgetFamily) -> Bool {
        family == .systemLarge || family == .systemExtraLarge
    }

    static func make(configuration: SelectFeedIntent, family: WidgetFamily, now: Date) -> FeedEntry {
        let loaded: (snapshot: StoreSnapshot, favicons: FaviconStore)?
        do {
            let store = try AppGroup.store()
            loaded = (try store.load(), FaviconStore(nextTo: store))
        } catch {
            Log.widget.error("Store unavailable: \(error.localizedDescription, privacy: .public)")
            loaded = nil
        }
        return make(
            filter: configuration.filter,
            configuredTitle: configuration.feed?.title,
            family: family,
            now: now,
            snapshot: loaded?.snapshot,
            state: AppGroup.widgetState,
            icon: { loaded?.favicons.iconData(for: $0) }
        )
    }

    /// - Parameters:
    ///   - snapshot: `nil` when the shared store can't be read.
    ///   - icon: Reads a feed's icon; synchronous, since the PNGs are tiny local files.
    static func make(
        filter: FeedFilter,
        configuredTitle: String?,
        family: WidgetFamily,
        now: Date,
        snapshot: StoreSnapshot?,
        state: WidgetState,
        icon: (Feed.ID) -> Data? = { _ in nil }
    ) -> FeedEntry {
        var entry = FeedEntry(
            date: now,
            content: .items,
            configKey: filter.key,
            title: configuredTitle ?? "All Feeds",
            isAllFeeds: filter.feedID == nil,
            unreadOnly: filter.unreadOnly
        )
        guard let snapshot else {
            entry.content = .unavailable
            return entry
        }
        guard !snapshot.feeds.isEmpty else {
            entry.content = .noFeeds
            return entry
        }

        let feeds: [Feed]
        if let feedID = filter.feedID {
            guard let feed = snapshot.feed(id: feedID) else {
                entry.content = .feedMissing
                return entry
            }
            feeds = [feed]
            entry.title = feed.displayTitle
            entry.lastUpdated = feed.lastFetchedAt
            entry.feedIcon = icon(feed.id)
        } else {
            feeds = snapshot.feeds
            entry.lastUpdated = ([state.lastSuccessfulRefresh] + feeds.map(\.lastFetchedAt)).compactMap { $0 }.max()
        }
        entry.isStale = entry.lastUpdated.map { now.timeIntervalSince($0) > WidgetState.staleAge } ?? true

        let failing = feeds.filter { $0.lastError != nil }
        if filter.feedID != nil, !failing.isEmpty {
            entry.errorHint = "Couldn't update"
        } else if !failing.isEmpty {
            entry.errorHint = failing.count == 1 ? "1 feed couldn't update" : "\(failing.count) feeds couldn't update"
        }

        let unreadFilter = FeedFilter(feedID: filter.feedID)
        entry.unreadCount = snapshot.items.reduce(0) { $0 + (unreadFilter.matches($1) && !$1.isRead ? 1 : 0) }

        let requestedPage = isPaged(family) ? state.page(for: filter.key, now: now) : 0
        let page = ItemPage(items: filter.items(in: snapshot), pageSize: pageSize(for: family), requestedIndex: requestedPage)
        entry.page = page.index
        entry.pageCount = page.pageCount

        let titles = Dictionary(snapshot.feeds.map { ($0.id, $0.displayTitle) }, uniquingKeysWith: { first, _ in first })
        let icons = Dictionary(Set(page.items.map(\.feedID)).map { ($0, icon($0)) }, uniquingKeysWith: { first, _ in first })
        entry.items = page.items.map { item in
            WidgetItem(
                id: item.id,
                title: item.title,
                source: titles[item.feedID] ?? "",
                date: item.sortDate,
                summary: item.summary,
                isRead: item.isRead,
                url: DeepLink.openItem(item.id).url,
                icon: icons[item.feedID] ?? nil
            )
        }
        return entry
    }

    /// Placeholder and widget-gallery content.
    static func sample(family: WidgetFamily) -> FeedEntry {
        let now = Date()
        let headlines = [
            "Swift 6 strict concurrency in practice",
            "A practical guide to WidgetKit timelines",
            "Designing for vibrant and accented widgets",
            "Conditional GET: being polite to feed servers",
            "Why your RSS reader should respect Retry-After",
            "Parsing dates found in the wild",
            "Atom, RSS and JSON Feed side by side",
            "Menu bar apps on modern macOS",
            "File coordination across app extensions",
            "Background activity scheduling on the Mac",
            "Plain text from HTML without WebKit",
            "Keeping read state consistent everywhere",
        ]
        let items = headlines.prefix(pageSize(for: family)).enumerated().map { index, title in
            WidgetItem(
                id: "sample-\(index)",
                title: title,
                source: index.isMultiple(of: 2) ? "Example Blog" : "News",
                date: now.addingTimeInterval(-Double(index + 1) * 1500),
                summary: "A short summary of the article appears here when there's room for it.",
                isRead: index > 2,
                url: DeepLink.app.url
            )
        }
        return FeedEntry(
            date: now,
            content: .items,
            configKey: FeedFilter().key,
            title: "All Feeds",
            isAllFeeds: true,
            unreadOnly: false,
            items: Array(items),
            unreadCount: 3,
            pageCount: 2,
            lastUpdated: now
        )
    }
}
