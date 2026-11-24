import AppIntents
import FeedKit

// Intents behind the widget's buttons. They run in the widget extension; WidgetKit reloads the
// widget once `perform()` returns (that reload isn't counted against the widget's budget), so
// they never call `reloadTimelines` themselves. The menu bar app picks up their store writes
// through file coordination.

/// "Refresh": fetches the configured feeds now, regardless of their schedule.
struct RefreshFeedsIntent: AppIntent {
    static let title: LocalizedStringResource = "Refresh Feeds"
    static let isDiscoverable = false

    /// `FeedFilter.key` of the widget's configuration.
    @Parameter(title: "Configuration", default: "all")
    var configKey: String

    init() {}

    init(configKey: String) {
        self.configKey = configKey
    }

    func perform() async throws -> some IntentResult {
        guard let filter = FeedFilter(key: configKey) else { return .result() }
        let state = AppGroup.widgetState
        state.setPage(0, for: configKey) // show the newest items after refreshing
        let refresher = FeedRefresher(store: try AppGroup.store(), fetcher: FeedFetcher(), state: state)
        let result = await refresher.refresh(feeds: filter.feedIDs, force: true, deadline: .seconds(15))
        Log.widget.info("Widget refresh of \(configKey, privacy: .public): \(result.succeeded) ok, \(result.failed) failed, \(result.newItems) new")
        return .result()
    }
}

enum PageDirection: String, AppEnum {
    case previous
    case next

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Page Direction"
    static let caseDisplayRepresentations: [PageDirection: DisplayRepresentation] = [
        .previous: "Previous",
        .next: "Next",
    ]
}

/// "‹" and "›": moves the configuration's page.
struct ChangePageIntent: AppIntent {
    static let title: LocalizedStringResource = "Change Page"
    static let isDiscoverable = false

    @Parameter(title: "Direction", default: .next)
    var direction: PageDirection

    @Parameter(title: "Configuration", default: "all")
    var configKey: String

    /// The page the widget was showing. The stored page can be out of range (items were removed
    /// and the provider clamped it), so the new page is computed from what the user saw.
    @Parameter(title: "Current Page", default: 0)
    var currentPage: Int

    init() {}

    init(direction: PageDirection, configKey: String, currentPage: Int) {
        self.direction = direction
        self.configKey = configKey
        self.currentPage = currentPage
    }

    func perform() async throws -> some IntentResult {
        let page = max(currentPage + (direction == .next ? 1 : -1), 0)
        AppGroup.widgetState.setPage(page, for: configKey)
        return .result()
    }
}

/// "Mark all read": marks every item of the configured feed (or of all feeds) as read.
struct MarkAllReadIntent: AppIntent {
    static let title: LocalizedStringResource = "Mark All as Read"
    static let isDiscoverable = false

    @Parameter(title: "Configuration", default: "all")
    var configKey: String

    init() {}

    init(configKey: String) {
        self.configKey = configKey
    }

    func perform() async throws -> some IntentResult {
        guard let filter = FeedFilter(key: configKey) else { return .result() }
        let scope = FeedFilter(feedID: filter.feedID) // read or not, every item of the feed(s)
        var changed = 0
        try AppGroup.store().mutate { snapshot in
            changed = snapshot.setRead(true, itemIDs: snapshot.items.filter(scope.matches).map(\.id))
        }
        Log.widget.info("Widget marked \(changed) items read for \(configKey, privacy: .public)")
        return .result()
    }
}
