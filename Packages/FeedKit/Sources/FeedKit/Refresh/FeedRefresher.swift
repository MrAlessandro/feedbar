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
    /// Fetches that found this Mac offline; the feeds stay due.
    public var offline = 0
    /// The deadline cut the refresh short.
    public var timedOut = false

    public init() {}
}

/// fetch → parse → merge → save. Used by the app's scheduler and by the widget.
public struct FeedRefresher: Sendable {
    public static let maxConcurrentFetches = 4
    /// How long a refresh owns the feeds it fetches. Longer than any fetch can take (the resource
    /// timeout is 30 s), short enough that a refresh whose process died doesn't hold feeds for long.
    public static let claimDuration: TimeInterval = 2 * 60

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
    /// The feeds are claimed first, inside one coordinated store write, by moving their
    /// `nextFetchAt` a little into the future. Overlapping refreshes (the app and several widgets
    /// reloading at once) therefore never poll the same feed twice.
    ///
    /// - Parameters:
    ///   - feeds: Restricts the refresh to these feeds; `nil` means all feeds.
    ///   - force: Ignores `nextFetchAt` (explicit user refresh).
    ///   - deadline: When reached, in-flight fetches are cancelled and whatever finished is saved.
    public func refresh(feeds feedIDs: [Feed.ID]? = nil, force: Bool = false, deadline: Duration? = nil) async -> RefreshResult {
        let startedAt = now()
        let lease = startedAt.addingTimeInterval(Self.claimDuration)
        let wanted = feedIDs.map(Set.init)
        var claimed: [Feed] = []
        do {
            try store.mutate { snapshot in
                for index in snapshot.feeds.indices {
                    let feed = snapshot.feeds[index]
                    guard wanted?.contains(feed.id) ?? true,
                          force || (feed.nextFetchAt ?? .distantPast) <= startedAt else { continue }
                    claimed.append(feed)
                    snapshot.feeds[index].nextFetchAt = lease
                }
            }
        } catch {
            Log.store.error("Refresh could not claim feeds: \(error.localizedDescription, privacy: .public)")
            return RefreshResult()
        }
        guard !claimed.isEmpty else { return RefreshResult() }

        let batch = await fetchAll(claimed, deadline: deadline)
        let finishedAt = now()
        let interval = state.refreshInterval

        var result = RefreshResult()
        result.attempted = batch.outcomes.count
        result.timedOut = batch.timedOut
        do {
            var merged = result
            try store.mutate { snapshot in
                for feed in claimed {
                    apply(batch.outcomes[feed.id], claimed: feed, lease: lease, to: &snapshot, now: finishedAt, interval: interval, result: &merged)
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
        Log.fetch.info("Refresh: \(result.attempted) fetched, \(result.succeeded) ok, \(result.failed) failed, \(result.offline) offline, \(result.newItems) new, changed: \(result.changed), timed out: \(result.timedOut)")
        return result
    }

    public enum AddFeedError: Error, Equatable, LocalizedError {
        case alreadySubscribed
        case noFeedFound

        public var errorDescription: String? {
            switch self {
            case .alreadySubscribed: "You're already subscribed to this feed."
            case .noFeedFound: "This page doesn't link to an RSS, Atom or JSON feed."
            }
        }
    }

    public enum AddFeedOutcome: Sendable, Equatable {
        case added(Feed)
        /// The address is a web page that links several feeds: add one with `addFeed(url:)`.
        case choose([DiscoveredFeed])
    }

    /// Validates `url` by fetching and parsing it once, then saves the feed with its items.
    ///
    /// When `url` is a web page rather than a feed, the feeds it links are used instead: a single
    /// one is added right away, several are returned to choose from.
    public func addFeed(url: URL, discoversFeeds: Bool = true) async throws -> AddFeedOutcome {
        guard try !store.load().feeds.contains(where: { $0.url == url }) else {
            throw AddFeedError.alreadySubscribed
        }
        let response = try await fetcher.fetch(FetchRequest(url: url))
        guard case .content(let data, let contentType) = response.body else {
            throw FetchError(kind: .invalidResponse)
        }
        let parsed: ParsedFeed
        do {
            parsed = try parser.parse(data, contentType: contentType, baseURL: response.finalURL)
        } catch where discoversFeeds && error is FeedParserError && FeedDiscovery.looksLikeHTML(data, contentType: contentType) {
            let candidates = FeedDiscovery.feeds(inHTML: data, baseURL: response.finalURL)
            Log.fetch.info("\(url.absoluteString, privacy: .public) is a web page linking \(candidates.count) feeds")
            switch candidates.count {
            case 0: throw AddFeedError.noFeedFound
            case 1: return try await addFeed(url: candidates[0].url, discoversFeeds: false)
            default: return .choose(candidates)
            }
        }
        let fetchedAt = now()
        let feedURL = response.permanentRedirectURL ?? url
        let feed = Feed(
            url: feedURL,
            title: parsed.title ?? feedURL.host() ?? feedURL.absoluteString,
            siteURL: parsed.siteURL,
            etag: parsed.isPartial ? nil : response.etag,
            lastModified: parsed.isPartial ? nil : response.lastModified,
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
        return .added(feed)
    }

    // MARK: - Fetching

    private enum Outcome: Sendable {
        /// `parsed` is nil for 304 Not Modified.
        case fetched(FetchResponse, parsed: ParsedFeed?)
        case failed(String, retryAfter: Date?)
        /// No connection at all: says nothing about the feed.
        case offline
        /// Cut off by the deadline or task cancellation after the request was sent.
        case cancelled
    }

    private enum Event: Sendable {
        case finished(Feed.ID, Outcome)
        case deadline
        case deadlineCancelled
    }

    private struct Batch {
        /// One entry per fetch that was started.
        var outcomes: [Feed.ID: Outcome] = [:]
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

            while running > 0, let event = await group.next() {
                switch event {
                case .finished(let id, let outcome):
                    running -= 1
                    batch.outcomes[id] = outcome
                    if !batch.timedOut, !Task.isCancelled, let feed = pending.popFirst() {
                        group.addTask { .finished(feed.id, await fetchOne(feed)) }
                        running += 1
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
        } catch let error as FetchError where error.isOffline {
            return .offline
        } catch let error as FetchError {
            return .failed(error.localizedDescription, retryAfter: error.retryAfter)
        } catch {
            return Task.isCancelled ? .cancelled : .failed(error.localizedDescription, retryAfter: nil)
        }
    }

    // MARK: - Merging

    /// - Parameters:
    ///   - outcome: `nil` when the feed was claimed but its fetch never started (deadline).
    ///   - claimed: The feed as it was before it was claimed.
    private func apply(
        _ outcome: Outcome?,
        claimed: Feed,
        lease: Date,
        to snapshot: inout StoreSnapshot,
        now: Date,
        interval: TimeInterval,
        result: inout RefreshResult
    ) {
        // The feed may have been removed while it was being fetched.
        guard let index = snapshot.feeds.firstIndex(where: { $0.id == claimed.id }) else { return }
        var feed = snapshot.feeds[index]
        let visibleBefore = feed.visibleState

        switch outcome {
        case nil, .offline:
            // Nothing reached the server: give the claim back so the feed is due again.
            if outcome != nil { result.offline += 1 }
            if feed.nextFetchAt == lease { feed.nextFetchAt = claimed.nextFetchAt }

        case .cancelled:
            // The request may have reached the server, so this counts as a poll, but not as a failure.
            feed.nextFetchAt = now.addingTimeInterval(interval)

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
                // A full response replaces the validators. A truncated one drops them, so the next
                // fetch downloads the whole document instead of getting a 304 for the broken copy.
                feed.etag = parsed.isPartial ? nil : response.etag
                feed.lastModified = parsed.isPartial ? nil : response.lastModified
                feed.ttlMinutes = parsed.ttlMinutes
                if let title = parsed.title { feed.title = title }
                // A custom name equal to the feed's own (typical after an OPML import) adds
                // nothing, and would hide the publisher's later renames.
                if feed.customTitle == feed.title { feed.customTitle = nil }
                if let siteURL = parsed.siteURL { feed.siteURL = siteURL }
                let merge = FeedMerger.merge(
                    parsed.items,
                    feedID: feed.id,
                    into: &snapshot,
                    now: now,
                    documentIsComplete: !parsed.isPartial && !parsed.items.isEmpty
                )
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
