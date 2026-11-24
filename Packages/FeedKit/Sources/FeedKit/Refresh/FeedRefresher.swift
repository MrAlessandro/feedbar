import Foundation

public struct RefreshResult: Sendable, Equatable {
    /// Something a user can see changed: items added/updated/removed, a feed's title or site, or a
    /// feed's error state toggled. Callers reload widget timelines only when this is true.
    public var changed = false
    public var newItems = 0
    /// Fetches started.
    public var attempted = 0
    /// 200 or 304 responses that were parsed and saved.
    public var succeeded = 0
    public var failed = 0
    /// The deadline cut the refresh short.
    public var timedOut = false

    public init() {}
}

/// fetch → parse → merge → save. Used by the app's scheduler and by the widget.
public struct FeedRefresher: Sendable {
    public static let maxConcurrentFetches = 4

    public let store: FeedStore
    public let fetcher: FeedFetcher
    public let state: WidgetState
    public let parser: FeedParser
    private let now: @Sendable () -> Date

    public init(
        store: FeedStore,
        fetcher: FeedFetcher,
        state: WidgetState,
        parser: FeedParser = FeedParser(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.store = store
        self.fetcher = fetcher
        self.state = state
        self.parser = parser
        self.now = now
    }

    /// Fetches due feeds (or all of `feeds` when `force` is true), at most four at a time.
    ///
    /// - Parameters:
    ///   - feeds: Restricts the refresh to these feeds; `nil` means all feeds.
    ///   - force: Ignores `nextFetchAt` (explicit user refresh).
    ///   - deadline: When reached, in-flight fetches are cancelled and whatever finished is saved.
    public func refresh(feeds feedIDs: [Feed.ID]? = nil, force: Bool = false, deadline: Duration? = nil) async -> RefreshResult {
        let startedAt = now()
        let snapshot: StoreSnapshot
        do {
            snapshot = try store.load()
        } catch {
            Log.store.error("Refresh could not load the store: \(error.localizedDescription, privacy: .public)")
            return RefreshResult()
        }

        let wanted = feedIDs.map(Set.init)
        let due = snapshot.feeds.filter { feed in
            (wanted?.contains(feed.id) ?? true) && (force || (feed.nextFetchAt ?? .distantPast) <= startedAt)
        }
        guard !due.isEmpty else { return RefreshResult() }

        let batch = await fetchAll(due, deadline: deadline)
        let finishedAt = now()
        let interval = state.refreshInterval

        var result = RefreshResult()
        result.attempted = batch.started
        result.timedOut = batch.timedOut
        do {
            var merged = result
            try store.mutate { snapshot in
                for (feedID, outcome) in batch.outcomes {
                    apply(outcome, feedID: feedID, to: &snapshot, now: finishedAt, interval: interval, result: &merged)
                }
                snapshot.items.sort(by: FeedItem.displayOrder)
            }
            result = merged
        } catch {
            Log.store.error("Refresh could not save: \(error.localizedDescription, privacy: .public)")
            return result
        }

        if feedIDs == nil, result.succeeded > 0 {
            state.setLastSuccessfulRefresh(finishedAt)
        }
        Log.fetch.info("Refresh: \(result.attempted) fetched, \(result.succeeded) ok, \(result.failed) failed, \(result.newItems) new, changed: \(result.changed), timed out: \(result.timedOut)")
        return result
    }

    public enum AddFeedError: Error, Equatable, LocalizedError {
        case alreadySubscribed

        public var errorDescription: String? {
            switch self {
            case .alreadySubscribed: "You're already subscribed to this feed."
            }
        }
    }

    /// Validates `url` by fetching and parsing it once, then saves the feed with its items.
    public func addFeed(url: URL) async throws -> Feed {
        guard try !store.load().feeds.contains(where: { $0.url == url }) else {
            throw AddFeedError.alreadySubscribed
        }
        let response = try await fetcher.fetch(FetchRequest(url: url))
        guard case .content(let data, let contentType) = response.body else {
            throw FetchError(kind: .invalidResponse)
        }
        let parsed = try parser.parse(data, contentType: contentType, baseURL: response.finalURL)
        let fetchedAt = now()
        let feedURL = response.permanentRedirectURL ?? url
        let feed = Feed(
            url: feedURL,
            title: parsed.title ?? feedURL.host() ?? feedURL.absoluteString,
            siteURL: parsed.siteURL,
            etag: response.etag,
            lastModified: response.lastModified,
            lastFetchedAt: fetchedAt,
            nextFetchAt: FeedSchedule.nextFetchAfterSuccess(
                now: fetchedAt,
                interval: state.refreshInterval,
                ttlMinutes: parsed.ttlMinutes,
                maxAge: response.maxAge
            ),
            ttlMinutes: parsed.ttlMinutes
        )
        try store.mutate { snapshot in
            guard !snapshot.feeds.contains(where: { $0.url == feed.url }) else {
                throw AddFeedError.alreadySubscribed
            }
            snapshot.feeds.append(feed)
            FeedMerger.merge(parsed.items, feedID: feed.id, into: &snapshot, now: fetchedAt)
            snapshot.items.sort(by: FeedItem.displayOrder)
        }
        Log.fetch.info("Added feed \(feed.url.absoluteString, privacy: .public) with \(parsed.items.count) items")
        return feed
    }

    // MARK: - Fetching

    private enum Outcome: Sendable {
        /// `parsed` is nil for 304 Not Modified.
        case fetched(FetchResponse, parsed: ParsedFeed?)
        case failed(String, retryAfter: Date?)
        /// Cut off by the deadline or task cancellation: leaves the feed untouched.
        case cancelled
    }

    private enum Event: Sendable {
        case finished(Feed.ID, Outcome)
        case deadline
        case deadlineCancelled
    }

    private struct Batch {
        var outcomes: [(Feed.ID, Outcome)] = []
        var started = 0
        var timedOut = false
    }

    private func fetchAll(_ feeds: [Feed], deadline: Duration?) async -> Batch {
        await withTaskGroup(of: Event.self) { group in
            var batch = Batch()
            var pending = feeds[...]
            var running = 0

            if let deadline {
                group.addTask {
                    do {
                        try await Task.sleep(for: deadline)
                        return .deadline
                    } catch {
                        return .deadlineCancelled
                    }
                }
            }
            while running < Self.maxConcurrentFetches, let feed = pending.popFirst() {
                group.addTask { .finished(feed.id, await fetchOne(feed)) }
                running += 1
            }
            batch.started = running

            while running > 0, let event = await group.next() {
                switch event {
                case .finished(let id, let outcome):
                    running -= 1
                    batch.outcomes.append((id, outcome))
                    if !batch.timedOut, !Task.isCancelled, let feed = pending.popFirst() {
                        group.addTask { .finished(feed.id, await fetchOne(feed)) }
                        running += 1
                        batch.started += 1
                    }
                case .deadline:
                    batch.timedOut = true
                    group.cancelAll()
                case .deadlineCancelled:
                    break
                }
            }
            group.cancelAll() // stops the deadline timer
            return batch
        }
    }

    private func fetchOne(_ feed: Feed) async -> Outcome {
        do {
            let response = try await fetcher.fetch(FetchRequest(feed: feed))
            guard case .content(let data, let contentType) = response.body else {
                return .fetched(response, parsed: nil)
            }
            do {
                return .fetched(response, parsed: try parser.parse(data, contentType: contentType, baseURL: response.finalURL))
            } catch {
                Log.parse.error("\(feed.url.absoluteString, privacy: .public): \(error.localizedDescription, privacy: .public)")
                return .failed(error.localizedDescription, retryAfter: nil)
            }
        } catch is CancellationError {
            return .cancelled
        } catch let error as FetchError {
            return .failed(error.localizedDescription, retryAfter: error.retryAfter)
        } catch {
            return Task.isCancelled ? .cancelled : .failed(error.localizedDescription, retryAfter: nil)
        }
    }

    // MARK: - Merging

    private func apply(
        _ outcome: Outcome,
        feedID: Feed.ID,
        to snapshot: inout StoreSnapshot,
        now: Date,
        interval: TimeInterval,
        result: inout RefreshResult
    ) {
        // The feed may have been removed while it was being fetched.
        guard let index = snapshot.feeds.firstIndex(where: { $0.id == feedID }) else { return }
        var feed = snapshot.feeds[index]
        let visibleBefore = feed.visibleState

        switch outcome {
        case .cancelled:
            return

        case .failed(let message, let retryAfter):
            result.failed += 1
            feed.consecutiveFailures += 1
            feed.lastError = message
            feed.nextFetchAt = FeedSchedule.nextFetchAfterFailure(
                now: now,
                interval: interval,
                consecutiveFailures: feed.consecutiveFailures,
                retryAfter: retryAfter
            )
            Log.fetch.error("\(feed.url.absoluteString, privacy: .public) failed (\(feed.consecutiveFailures)x): \(message, privacy: .public)")

        case .fetched(let response, let parsed):
            result.succeeded += 1
            feed.consecutiveFailures = 0
            feed.lastError = nil
            feed.lastFetchedAt = now
            if let movedTo = response.permanentRedirectURL {
                Log.fetch.info("\(feed.url.absoluteString, privacy: .public) moved permanently to \(movedTo.absoluteString, privacy: .public)")
                feed.url = movedTo
            }
            if let parsed {
                // A full response replaces the validators; a 304 may omit them.
                feed.etag = response.etag
                feed.lastModified = response.lastModified
                feed.ttlMinutes = parsed.ttlMinutes
                if let title = parsed.title { feed.title = title }
                if let siteURL = parsed.siteURL { feed.siteURL = siteURL }
                let merge = FeedMerger.merge(parsed.items, feedID: feedID, into: &snapshot, now: now)
                result.newItems += merge.inserted
                result.changed = result.changed || merge.changed
            } else {
                feed.etag = response.etag ?? feed.etag
                feed.lastModified = response.lastModified ?? feed.lastModified
            }
            feed.nextFetchAt = FeedSchedule.nextFetchAfterSuccess(
                now: now,
                interval: interval,
                ttlMinutes: feed.ttlMinutes,
                maxAge: response.maxAge
            )
        }

        result.changed = result.changed || feed.visibleState != visibleBefore
        snapshot.feeds[index] = feed
    }
}
