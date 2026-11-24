import Foundation
import os
import Testing
@testable import FeedKit

@Suite struct RefresherTests {
    /// A store, a defaults suite and a refresher wired to the HTTP stub.
    struct Harness {
        let directory: TemporaryDirectory
        let widgetState: TemporaryWidgetState
        let store: FeedStore
        let refresher: FeedRefresher
        let clock: Clock

        final class Clock: Sendable {
            private let value = OSAllocatedUnfairLock(initialState: utc(2024, 11, 5, 12))
            var now: Date { value.withLock { $0 } }
            func advance(_ seconds: TimeInterval) { value.withLock { $0.addTimeInterval(seconds) } }
        }

        init(maxResponseBytes: Int = 5 * 1024 * 1024) throws {
            directory = try TemporaryDirectory()
            widgetState = TemporaryWidgetState()
            store = FeedStore(directory: directory.url)
            let clock = Clock()
            self.clock = clock
            refresher = FeedRefresher(
                store: store,
                fetcher: StubURLProtocol.makeFetcher(maxResponseBytes: maxResponseBytes),
                state: widgetState.state,
                now: { clock.now }
            )
        }

        func cleanUp() {
            directory.remove()
            widgetState.remove()
        }

        @discardableResult
        func addFeed(_ url: URL, nextFetchAt: Date? = nil, etag: String? = nil) throws -> Feed {
            let feed = Feed(url: url, title: "", etag: etag, nextFetchAt: nextFetchAt)
            try store.mutate { $0.feeds.append(feed) }
            return feed
        }
    }

    static func rss(_ titles: [String], ttl: Int? = nil) -> Data {
        let items = titles.map { "<item><title>\($0)</title><guid>\($0)</guid></item>" }.joined()
        let ttlElement = ttl.map { "<ttl>\($0)</ttl>" } ?? ""
        return Data("<rss version=\"2.0\"><channel><title>Stub Feed</title><link>https://site.example.com/</link>\(ttlElement)\(items)</channel></rss>".utf8)
    }

    @Test func fetchesDueFeedsAndReportsChanges() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let host = StubURLProtocol.register { _ in .ok(Self.rss(["a", "b"]), headers: ["ETag": "\"1\""]) }
        let feed = try harness.addFeed(URL(string: "https://\(host)/feed")!)

        let result = await harness.refresher.refresh()
        #expect(result.attempted == 1 && result.succeeded == 1 && result.failed == 0)
        #expect(result.newItems == 2)
        #expect(result.changed)

        let snapshot = try harness.store.load()
        let saved = try #require(snapshot.feed(id: feed.id))
        #expect(saved.title == "Stub Feed")
        #expect(saved.siteURL == URL(string: "https://site.example.com/"))
        #expect(saved.etag == "\"1\"")
        #expect(saved.lastFetchedAt == harness.clock.now)
        #expect(saved.nextFetchAt == harness.clock.now.addingTimeInterval(30 * 60))
        #expect(snapshot.items.count == 2)
        #expect(harness.widgetState.state.lastSuccessfulRefresh == harness.clock.now)
    }

    @Test func feedsAreNotPolledBeforeTheyAreDue() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let host = StubURLProtocol.register { _ in .ok(Self.rss(["a"])) }
        try harness.addFeed(URL(string: "https://\(host)/feed")!)

        _ = await harness.refresher.refresh()
        harness.clock.advance(29 * 60)
        let early = await harness.refresher.refresh()
        #expect(early == RefreshResult())
        #expect(StubURLProtocol.requests(for: host).count == 1)

        harness.clock.advance(60)
        let due = await harness.refresher.refresh()
        #expect(due.attempted == 1)
        #expect(!due.changed, "same items, nothing visible changed")
        #expect(StubURLProtocol.requests(for: host).count == 2)
    }

    @Test func forcedRefreshUsesConditionalGET() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let host = StubURLProtocol.register { request in
            request.value(forHTTPHeaderField: "If-None-Match") == "\"1\""
                ? StubResponse(status: 304)
                : .ok(Self.rss(["a"]), headers: ["ETag": "\"1\""])
        }
        try harness.addFeed(URL(string: "https://\(host)/feed")!)
        _ = await harness.refresher.refresh()

        let forced = await harness.refresher.refresh(force: true)
        #expect(forced.attempted == 1 && forced.succeeded == 1)
        #expect(!forced.changed)
        #expect(StubURLProtocol.requests(for: host).last?.value(forHTTPHeaderField: "If-None-Match") == "\"1\"")
        #expect(try harness.store.load().feeds.first?.etag == "\"1\"", "validators survive a 304")
    }

    @Test func failuresBackOffAndToggleTheErrorState() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let host = StubURLProtocol.register { _ in StubResponse(status: 500) }
        let feed = try harness.addFeed(URL(string: "https://\(host)/feed")!)

        let first = await harness.refresher.refresh()
        #expect(first.failed == 1 && first.changed, "the error appearing is a visible change")
        var saved = try #require(try harness.store.load().feed(id: feed.id))
        #expect(saved.consecutiveFailures == 1)
        #expect(saved.lastError?.contains("500") == true)
        #expect(saved.nextFetchAt == harness.clock.now.addingTimeInterval(30 * 60))
        #expect(harness.widgetState.state.lastSuccessfulRefresh == nil)

        harness.clock.advance(30 * 60)
        let second = await harness.refresher.refresh()
        #expect(second.failed == 1 && !second.changed, "still failing: nothing new to show")
        saved = try #require(try harness.store.load().feed(id: feed.id))
        #expect(saved.consecutiveFailures == 2)
        #expect(saved.nextFetchAt == harness.clock.now.addingTimeInterval(60 * 60))
    }

    @Test func retryAfterPostponesTheNextFetch() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let host = StubURLProtocol.register { _ in StubResponse(status: 429, headers: ["Retry-After": "Tue, 05 Nov 2024 15:00:00 GMT"]) }
        let feed = try harness.addFeed(URL(string: "https://\(host)/feed")!)
        _ = await harness.refresher.refresh()
        #expect(try harness.store.load().feed(id: feed.id)?.nextFetchAt == utc(2024, 11, 5, 15))
    }

    @Test func ttlIsALowerBoundAndSurvives304() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let host = StubURLProtocol.register { request in
            request.value(forHTTPHeaderField: "If-None-Match") != nil
                ? StubResponse(status: 304)
                : .ok(Self.rss(["a"], ttl: 120), headers: ["ETag": "\"1\""])
        }
        let feed = try harness.addFeed(URL(string: "https://\(host)/feed")!)
        _ = await harness.refresher.refresh()
        #expect(try harness.store.load().feed(id: feed.id)?.nextFetchAt == harness.clock.now.addingTimeInterval(120 * 60))

        _ = await harness.refresher.refresh(force: true)
        #expect(try harness.store.load().feed(id: feed.id)?.nextFetchAt == harness.clock.now.addingTimeInterval(120 * 60))
    }

    @Test func permanentRedirectUpdatesTheFeedURL() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let host = StubURLProtocol.register { request in
            request.url?.path() == "/old"
                ? StubResponse(status: 301, redirectTo: URL(string: "https://\(request.url!.host()!)/new")!)
                : .ok(Self.rss(["a"]))
        }
        let feed = try harness.addFeed(URL(string: "https://\(host)/old")!)
        let result = await harness.refresher.refresh()
        #expect(!result.timedOut)
        #expect(try harness.store.load().feed(id: feed.id)?.url == URL(string: "https://\(host)/new"))
    }

    @Test func deadlineCancelsSlowFetchesWithoutPenalty() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let fast = StubURLProtocol.register { _ in .ok(Self.rss(["fast"])) }
        let slow = StubURLProtocol.register { _ in StubResponse(hang: true) }
        let fastFeed = try harness.addFeed(URL(string: "https://\(fast)/feed")!)
        let slowFeed = try harness.addFeed(URL(string: "https://\(slow)/feed")!)

        let started = ContinuousClock.now
        let result = await harness.refresher.refresh(deadline: .milliseconds(500))
        #expect(ContinuousClock.now - started < .seconds(5))
        #expect(result.timedOut)
        #expect(result.succeeded == 1 && result.failed == 0)

        let snapshot = try harness.store.load()
        #expect(snapshot.feed(id: fastFeed.id)?.lastFetchedAt != nil)
        let untouched = try #require(snapshot.feed(id: slowFeed.id))
        #expect(untouched.consecutiveFailures == 0 && untouched.lastError == nil && untouched.nextFetchAt == nil)
    }

    @Test func restrictsToRequestedFeeds() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let one = StubURLProtocol.register { _ in .ok(Self.rss(["1"])) }
        let two = StubURLProtocol.register { _ in .ok(Self.rss(["2"])) }
        let first = try harness.addFeed(URL(string: "https://\(one)/feed")!)
        try harness.addFeed(URL(string: "https://\(two)/feed")!)

        let result = await harness.refresher.refresh(feeds: [first.id])
        #expect(result.attempted == 1)
        #expect(StubURLProtocol.requests(for: two).isEmpty)
        #expect(harness.widgetState.state.lastSuccessfulRefresh == nil, "only full refreshes count as global")
    }

    @Test func fetchesAtMostFourFeedsAtOnce() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let host = StubURLProtocol.register { _ in
            var response = StubResponse.ok(Self.rss(["x"]))
            response.delay = 0.2
            return response
        }
        for index in 0..<10 {
            try harness.addFeed(URL(string: "https://\(host)/feed\(index)")!)
        }
        let result = await harness.refresher.refresh()
        #expect(result.attempted == 10 && result.succeeded == 10)
        #expect(StubURLProtocol.maxConcurrentRequests(for: host) <= FeedRefresher.maxConcurrentFetches)
        #expect(StubURLProtocol.maxConcurrentRequests(for: host) > 1)
    }

    @Test func feedRemovedDuringRefreshIsNotResurrected() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let store = harness.store
        let host = StubURLProtocol.register { _ in
            var response = StubResponse.ok(Self.rss(["a"]))
            response.delay = 0.3
            return response
        }
        let feed = try harness.addFeed(URL(string: "https://\(host)/feed")!)
        async let result = harness.refresher.refresh()
        try await Task.sleep(for: .milliseconds(100))
        try store.mutate { $0.removeFeed(id: feed.id) }
        _ = await result
        let snapshot = try store.load()
        #expect(snapshot.feeds.isEmpty && snapshot.items.isEmpty)
    }

    @Test func addFeedValidatesAndStoresItems() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let host = StubURLProtocol.register { request in
            request.url?.path() == "/page" ? .ok(try! Fixture.data("not-a-feed.html")) : .ok(Self.rss(["a", "b", "c"]))
        }
        let url = URL(string: "https://\(host)/feed")!
        let feed = try await harness.refresher.addFeed(url: url)
        #expect(feed.title == "Stub Feed")
        let snapshot = try harness.store.load()
        #expect(snapshot.feeds.map(\.id) == [feed.id])
        #expect(snapshot.items.count == 3)
        #expect(snapshot.feeds[0].nextFetchAt == harness.clock.now.addingTimeInterval(30 * 60))

        await #expect(throws: FeedRefresher.AddFeedError.alreadySubscribed) {
            _ = try await harness.refresher.addFeed(url: url)
        }
        await #expect(throws: FeedParserError.notAFeed) {
            _ = try await harness.refresher.addFeed(url: URL(string: "https://\(host)/page")!)
        }
    }
}
