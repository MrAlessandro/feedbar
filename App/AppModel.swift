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
    /// Set to ask the menu bar label, the one view that is always alive, to open Settings. The
    /// label clears it once handled.
    var isSettingsRequested = false
    /// Kept up to date by the app delegate's path monitor; automatic refreshes wait for a network.
    @ObservationIgnored var isNetworkAvailable = true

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
    @ObservationIgnored private var hasShownSnapshot = false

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
        isSettingsRequested = true
    }

    // MARK: - Loading

    /// Loads the store and shows it.
    /// - Returns: Whether widget timelines were reloaded.
    @discardableResult
    func reload(reason: String = "changed by another process") async -> Bool {
        let store = self.store
        do {
            return show(try await Self.background { try store.load() }, reason: reason)
        } catch {
            Log.store.error("Could not load the store: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    /// Makes `newSnapshot` the one on screen, unless it's older than what is shown already (loads
    /// and saves can finish out of order).
    ///
    /// Every change goes through here, so this is where widget timelines are reloaded, once per
    /// visible change: for the app's own changes (for a refresh this matches
    /// `RefreshResult.changed`), and for changes made by widget buttons, after which WidgetKit
    /// reloads only the widget that was tapped.
    /// - Returns: Whether widget timelines were reloaded.
    @discardableResult
    private func show(_ newSnapshot: StoreSnapshot, reason: String) -> Bool {
        guard newSnapshot.updatedAt >= snapshot.updatedAt else { return false }
        let previous = snapshot
        snapshot = newSnapshot
        lastRefreshDate = ([widgetState.lastSuccessfulRefresh] + newSnapshot.feeds.map(\.lastFetchedAt)).compactMap { $0 }.max()
        Log.store.debug("Showing \(newSnapshot.feeds.count) feeds, \(newSnapshot.items.count) items, \(self.unreadCount) unread")
        defer { hasShownSnapshot = true }
        guard hasShownSnapshot, newSnapshot.differsVisibly(from: previous) else { return false }
        reloadWidgets(reason: reason)
        return true
    }

    /// Coalesces bursts of file-presenter notifications into one reload.
    private func scheduleReload() {
        pendingReload?.cancel()
        pendingReload = Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            await reload()
        }
    }

    // MARK: - Refreshing

    /// Refreshes the feeds whose `nextFetchAt` has passed: on schedule, at launch, after wake and
    /// when the network comes back.
    func refreshDueFeeds() async {
        let now = Date()
        guard isNetworkAvailable,
              snapshot.feeds.contains(where: { ($0.nextFetchAt ?? .distantPast) <= now }) else { return }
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
        _ = await refresher.refresh(force: force)
        let reloaded = await reload(reason: "refresh changed visible content")

        // Widgets flag data older than two hours; clear that as soon as it's fresh again.
        let staleAfter = staleState(now: Date())
        let recovered = !staleBefore.feeds.isDisjoint(with: staleAfter.freshFeeds)
            || (staleBefore.global && !staleAfter.global)
        if recovered, !reloaded {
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

    /// `feedbar://open?item=…` from a widget. Marks the item read when "mark read on open" is on.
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
            show(try await Self.background { try store.mutate { $0.setRead(isRead, itemIDs: itemIDs) } }, reason: "read state changed")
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
        await reload(reason: "feed added")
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

    /// Applies a longer refresh interval right away. A shorter one takes effect after each feed's
    /// next fetch: moving fetches earlier could poll sooner than a server's `max-age` allows.
    private func rescheduleFeeds() async {
        let interval = TimeInterval(refreshIntervalMinutes * 60)
        await mutate(reason: "refresh interval changed") { snapshot in
            for index in snapshot.feeds.indices {
                let feed = snapshot.feeds[index]
                guard let lastFetchedAt = feed.lastFetchedAt, let nextFetchAt = feed.nextFetchAt else { continue }
                snapshot.feeds[index].nextFetchAt = max(nextFetchAt, lastFetchedAt.addingTimeInterval(interval))
            }
        }
    }

    private func mutate(reason: String, _ body: @escaping @Sendable (inout StoreSnapshot) -> Void) async {
        let store = self.store
        do {
            show(try await Self.background { try store.mutate(body) }, reason: reason)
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
