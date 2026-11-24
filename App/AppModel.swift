import AppKit
import FeedKit
import Observation
import ServiceManagement
import WidgetKit

enum SettingsTab: Hashable {
    case feeds, general
}

/// State and actions shared by the popover, the settings window and URL handling.
///
/// The store is the source of truth; this model keeps an in-memory copy that is reloaded after
/// every change, including changes made by the widget extension (observed via file presentation).
/// Blocking store I/O always runs off the main actor.
@MainActor
@Observable
final class AppModel {
    private enum Keys {
        static let markReadOnOpen = "markReadOnOpen"
        static let showUnreadCount = "showUnreadCount"
    }

    enum AddFeedInputError: LocalizedError {
        case invalidAddress

        var errorDescription: String? {
            "Enter a feed address such as https://example.com/feed.xml."
        }
    }

    // MARK: - State

    private(set) var snapshot = StoreSnapshot.empty {
        didSet { snapshotDidChange() }
    }
    /// Items matching the popover's feed filter, newest first.
    private(set) var visibleItems: [FeedItem] = []
    private(set) var unreadCount = 0
    private(set) var feedTitles: [Feed.ID: String] = [:]
    var filterFeedID: Feed.ID? {
        didSet { snapshotDidChange() }
    }
    private(set) var isRefreshing = false
    /// Last refresh of all feeds that fetched at least one feed successfully.
    private(set) var lastRefreshDate: Date?
    /// Set when the App Group container is unavailable and a private fallback store is used.
    let storageWarning: String?
    var settingsTab = SettingsTab.feeds
    /// Incremented to ask the menu bar label (a view that is always alive) to open Settings.
    private(set) var settingsRequests = 0

    // MARK: - Settings

    var refreshIntervalMinutes: Int {
        didSet {
            guard refreshIntervalMinutes != oldValue else { return }
            widgetState.setRefreshIntervalMinutes(refreshIntervalMinutes)
            Task { await rescheduleFeeds() }
        }
    }
    var markReadOnOpen: Bool {
        didSet { UserDefaults.standard.set(markReadOnOpen, forKey: Keys.markReadOnOpen) }
    }
    var showUnreadCount: Bool {
        didSet { UserDefaults.standard.set(showUnreadCount, forKey: Keys.showUnreadCount) }
    }
    private(set) var launchAtLoginStatus = SMAppService.mainApp.status
    private(set) var launchAtLoginError: String?

    // MARK: - Dependencies

    @ObservationIgnored let widgetState: WidgetState
    @ObservationIgnored private let store: FeedStore
    @ObservationIgnored private let refresher: FeedRefresher
    @ObservationIgnored private var scheduler: RefreshScheduler?
    @ObservationIgnored private var presenter: StorePresenter?
    @ObservationIgnored private var pendingReload: Task<Void, Never>?
    @ObservationIgnored private var pendingTrigger: Task<Void, Never>?

    init() {
        let widgetState = AppGroup.widgetState
        let store: FeedStore
        var warning: String?
        do {
            store = try AppGroup.store()
        } catch {
            Log.store.fault("Using a private store: \(error.localizedDescription, privacy: .public)")
            warning = "Widgets can't see FeedBar's data because the App Group isn't available. Check code signing (see README)."
            store = FeedStore(directory: .applicationSupportDirectory.appending(path: "FeedBar", directoryHint: .isDirectory))
        }
        Log.store.info("Store: \(store.fileURL.path(percentEncoded: false), privacy: .public)")
        self.widgetState = widgetState
        self.store = store
        self.storageWarning = warning
        self.refresher = FeedRefresher(store: store, fetcher: FeedFetcher(), state: widgetState)
        self.refreshIntervalMinutes = widgetState.refreshIntervalMinutes
        self.markReadOnOpen = UserDefaults.standard.object(forKey: Keys.markReadOnOpen) as? Bool ?? true
        self.showUnreadCount = UserDefaults.standard.bool(forKey: Keys.showUnreadCount)
    }

    // MARK: - Lifecycle

    func start() {
        guard scheduler == nil else { return }
        presenter = StorePresenter(url: store.fileURL) { [weak self] in
            Task { @MainActor in self?.scheduleReload() }
        }
        let scheduler = RefreshScheduler { [weak self] in
            await self?.refreshDueFeeds()
        }
        scheduler.start()
        self.scheduler = scheduler

        Task {
            await reload()
            if snapshot.feeds.isEmpty {
                showUI() // first launch: go straight to "Add feed"
            }
            await refreshDueFeeds()
        }
    }

    func stop() {
        scheduler?.stop()
        presenter?.invalidate()
    }

    /// Brings up FeedBar's UI for `feedbar://app` and on first launch.
    ///
    /// SwiftUI can't open a `MenuBarExtra` window programmatically, so this opens Settings on the
    /// Feeds tab, through the menu bar label (the one view that is always alive).
    func showUI() {
        settingsTab = .feeds
        settingsRequests += 1
    }

    // MARK: - Loading

    /// - Parameter reloadingWidgetsOnChange: For writes made by another process (the widget's
    ///   buttons): WidgetKit only reloads the widget that was tapped, so other widgets showing
    ///   the changed items are reloaded here. The app's own writes are already in `snapshot` by the
    ///   time this runs, so they never trigger a second reload.
    func reload(reloadingWidgetsOnChange: Bool = false) async {
        let previous = snapshot
        let store = self.store
        do {
            snapshot = try await Self.background { try store.load() }
            Log.store.debug("Loaded \(self.snapshot.feeds.count) feeds, \(self.snapshot.items.count) items, \(self.unreadCount) unread")
        } catch {
            Log.store.error("Could not load the store: \(error.localizedDescription, privacy: .public)")
        }
        lastRefreshDate = widgetState.lastSuccessfulRefresh
        if reloadingWidgetsOnChange, snapshot.differsVisibly(from: previous) {
            reloadWidgets(reason: "changed by another process")
        }
    }

    /// Coalesces bursts of file-presenter notifications into one reload.
    private func scheduleReload() {
        pendingReload?.cancel()
        pendingReload = Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            await reload(reloadingWidgetsOnChange: true)
        }
    }

    // MARK: - Refreshing

    /// Refreshes the feeds whose `nextFetchAt` has passed: on schedule, at launch, after wake and
    /// when the network comes back.
    func refreshDueFeeds() async {
        let now = Date()
        guard snapshot.feeds.contains(where: { ($0.nextFetchAt ?? .distantPast) <= now }) else { return }
        await refresh(force: false)
    }

    /// Debounced `refreshDueFeeds()`, for bursts of wake and network events.
    func refreshSoon(reason: String) {
        Log.app.info("Refresh requested: \(reason, privacy: .public)")
        pendingTrigger?.cancel()
        pendingTrigger = Task {
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            await refreshDueFeeds()
        }
    }

    /// - Parameter force: Ignore `nextFetchAt` (the Refresh button).
    func refresh(force: Bool) async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        let staleBefore = staleState(now: Date())
        let result = await refresher.refresh(force: force)
        await reload()

        let staleAfter = staleState(now: Date())
        let recovered = !staleBefore.feeds.isDisjoint(with: staleAfter.freshFeeds)
            || (staleBefore.global && !staleAfter.global)
        if result.changed {
            reloadWidgets(reason: "refresh changed visible content")
        } else if recovered {
            reloadWidgets(reason: "data is no longer stale")
        }
    }

    private func staleState(now: Date) -> (global: Bool, feeds: Set<Feed.ID>, freshFeeds: Set<Feed.ID>) {
        let threshold = now.addingTimeInterval(-WidgetState.staleAge)
        var stale = Set<Feed.ID>(), fresh = Set<Feed.ID>()
        for feed in snapshot.feeds {
            if (feed.lastFetchedAt ?? .distantPast) < threshold { stale.insert(feed.id) } else { fresh.insert(feed.id) }
        }
        return ((widgetState.lastSuccessfulRefresh ?? .distantPast) < threshold, stale, fresh)
    }

    // MARK: - Items

    func open(_ item: FeedItem) {
        if let url = item.url {
            NSWorkspace.shared.open(url)
        } else {
            Log.app.error("Item \(item.id, privacy: .public) has no link")
        }
        if markReadOnOpen, !item.isRead {
            Task { await setRead(true, itemIDs: [item.id]) }
        }
    }

    /// `feedbar://open?item=…` from a widget.
    func openItem(id: FeedItem.ID) async {
        await reload() // the widget may know about items this process hasn't loaded yet
        guard let item = snapshot.items.first(where: { $0.id == id }) else {
            Log.app.error("Unknown item \(id, privacy: .public)")
            return
        }
        open(item)
    }

    func setRead(_ isRead: Bool, itemIDs: [FeedItem.ID]) async {
        guard !itemIDs.isEmpty else { return }
        let store = self.store
        do {
            let (saved, changed) = try await Self.background {
                var changed = 0
                let saved = try store.mutate { changed = $0.setRead(isRead, itemIDs: itemIDs) }
                return (saved, changed)
            }
            snapshot = saved
            if changed > 0 { reloadWidgets(reason: "read state changed") }
        } catch {
            Log.store.error("Could not save read state: \(error.localizedDescription, privacy: .public)")
        }
    }

    func markAllVisibleRead() async {
        await setRead(true, itemIDs: visibleItems.filter { !$0.isRead }.map(\.id))
    }

    // MARK: - Feeds

    func addFeed(_ input: String) async throws {
        guard let url = FeedAddress.url(from: input) else { throw AddFeedInputError.invalidAddress }
        _ = try await refresher.addFeed(url: url)
        await reload()
        reloadWidgets(reason: "feed added")
    }

    func renameFeed(_ id: Feed.ID, to name: String) async {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        await mutate(reason: "feed renamed") { snapshot in
            guard let index = snapshot.feeds.firstIndex(where: { $0.id == id }) else { return }
            snapshot.feeds[index].customTitle = name.isEmpty ? nil : name
        }
    }

    func removeFeed(_ id: Feed.ID) async {
        if filterFeedID == id { filterFeedID = nil }
        await mutate(reason: "feed removed") { $0.removeFeed(id: id) }
    }

    /// Applies a new refresh interval to feeds that were fetched successfully, so it takes effect
    /// now rather than after each feed's next fetch.
    private func rescheduleFeeds() async {
        let interval = TimeInterval(refreshIntervalMinutes * 60)
        await mutate(reason: "refresh interval changed") { snapshot in
            for index in snapshot.feeds.indices {
                let feed = snapshot.feeds[index]
                guard feed.consecutiveFailures == 0, let lastFetchedAt = feed.lastFetchedAt else { continue }
                snapshot.feeds[index].nextFetchAt = FeedSchedule.nextFetchAfterSuccess(
                    now: lastFetchedAt,
                    interval: interval,
                    ttlMinutes: feed.ttlMinutes,
                    maxAge: nil
                )
            }
        }
    }

    private func mutate(reason: String, _ body: @escaping @Sendable (inout StoreSnapshot) -> Void) async {
        let store = self.store
        do {
            snapshot = try await Self.background { try store.mutate(body) }
            reloadWidgets(reason: reason)
        } catch {
            Log.store.error("Could not save (\(reason, privacy: .public)): \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: - Settings

    func setLaunchAtLogin(_ enabled: Bool) {
        launchAtLoginError = nil
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            launchAtLoginError = error.localizedDescription
        }
        launchAtLoginStatus = SMAppService.mainApp.status
    }

    func updateLaunchAtLoginStatus() {
        launchAtLoginStatus = SMAppService.mainApp.status
    }

    // MARK: - Helpers

    func reloadWidgets(reason: String) {
        Log.widget.info("Reloading widget timelines: \(reason, privacy: .public)")
        WidgetCenter.shared.reloadTimelines(ofKind: WidgetKind.feeds)
    }

    private func snapshotDidChange() {
        if let filterFeedID, snapshot.feed(id: filterFeedID) == nil {
            self.filterFeedID = nil // triggers this method again
            return
        }
        visibleItems = FeedFilter(feedID: filterFeedID).items(in: snapshot)
        unreadCount = snapshot.unreadCount
        feedTitles = Dictionary(snapshot.feeds.map { ($0.id, $0.displayTitle) }, uniquingKeysWith: { first, _ in first })
    }

    private nonisolated static func background<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await Task.detached(priority: .userInitiated) { try work() }.value
    }
}
