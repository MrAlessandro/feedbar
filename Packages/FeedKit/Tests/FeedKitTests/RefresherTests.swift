import Foundation
import os
import Testing
@testable import FeedKit

@Suite struct RefresherTests {
    /// A store, a defaults suite and a refresher wired to the HTTP stub.
    struct Harness {
        let directory: TemporaryDirectory
        let widgetState: WidgetState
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
            widgetState = .inMemory()
            store = FeedStore(directory: directory.url)
            let clock = Clock()
            self.clock = clock
            refresher = FeedRefresher(
                store: store,
                fetcher: StubURLProtocol.makeFetcher(maxResponseBytes: maxResponseBytes),
                state: widgetState,
                now: { clock.now }
            )
        }

        func cleanUp() {
            directory.remove()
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
        #expect(harness.widgetState.lastSuccessfulRefresh == harness.clock.now)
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
        #expect(harness.widgetState.lastSuccessfulRefresh == nil)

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
        let cutOff = try #require(snapshot.feed(id: slowFeed.id))
        #expect(cutOff.consecutiveFailures == 0 && cutOff.lastError == nil, "not a failure")
        #expect(cutOff.nextFetchAt == harness.clock.now.addingTimeInterval(30 * 60), "but the request was sent: next poll after an interval")

        // A second refresh right away (e.g. the widget reloading after a button tap) must not poll it again.
        _ = await harness.refresher.refresh(deadline: .milliseconds(200))
        #expect(StubURLProtocol.requests(for: slow).count == 1)
    }

    @Test func overlappingRefreshesPollEachFeedOnce() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let host = StubURLProtocol.register { _ in
            var response = StubResponse.ok(Self.rss(["a"]))
            response.delay = 0.3
            return response
        }
        try harness.addFeed(URL(string: "https://\(host)/feed")!)

        async let first = harness.refresher.refresh()
        async let second = harness.refresher.refresh()
        let results = await [first, second]
        #expect(results.map(\.attempted).sorted() == [0, 1])
        #expect(StubURLProtocol.requests(for: host).count == 1)
    }

    @Test func feedsNeverStartedBeforeTheDeadlineStayDue() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let host = StubURLProtocol.register { _ in StubResponse(hang: true) }
        for index in 0..<6 {
            try harness.addFeed(URL(string: "https://\(host)/feed\(index)")!)
        }
        let result = await harness.refresher.refresh(deadline: .milliseconds(300))
        #expect(result.attempted == FeedRefresher.maxConcurrentFetches)

        let schedule = try harness.store.load().feeds.map(\.nextFetchAt)
        #expect(schedule.filter { $0 == nil }.count == 6 - FeedRefresher.maxConcurrentFetches, "unstarted claims are released")
        #expect(schedule.filter { $0 == harness.clock.now.addingTimeInterval(30 * 60) }.count == FeedRefresher.maxConcurrentFetches)
    }

    @Test func offlineLeavesFeedsDue() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let host = StubURLProtocol.register { _ in StubResponse(error: .notConnectedToInternet) }
        let feed = try harness.addFeed(URL(string: "https://\(host)/feed")!)

        let result = await harness.refresher.refresh()
        #expect(result.offline == 1 && result.failed == 0 && !result.changed)
        let saved = try #require(try harness.store.load().feed(id: feed.id))
        #expect(saved.consecutiveFailures == 0 && saved.lastError == nil && saved.nextFetchAt == nil)
    }

    /// One new item and five old ones, all read; then a broken or empty document; then the full one again.
    @Test(arguments: [
        "<rss version=\"2.0\"><channel><title>T</title><item><title>New</title><guid>new</guid></item><item><title>Broken",
        "<rss version=\"2.0\"><channel><title>T</title></channel></rss>",
    ])
    func readItemsSurviveTruncatedAndEmptyDocuments(_ degraded: String) async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let oldItems = (1...5).map { "<item><title>Old\($0)</title><guid>old\($0)</guid><pubDate>Sun, 01 Sep 2024 10:00:00 GMT</pubDate></item>" }
        let full = Data("<rss version=\"2.0\"><channel><title>T</title><item><title>New</title><guid>new</guid></item>\(oldItems.joined())</channel></rss>".utf8)
        let phase = OSAllocatedUnfairLock(initialState: 0)
        let host = StubURLProtocol.register { _ in
            phase.withLock { $0 } == 1 ? .ok(Data(degraded.utf8), headers: ["ETag": "\"broken\""]) : .ok(full, headers: ["ETag": "\"full\""])
        }
        let feed = try harness.addFeed(URL(string: "https://\(host)/feed")!)

        _ = await harness.refresher.refresh(force: true)
        try harness.store.mutate { $0.setRead(true, itemIDs: $0.items.map(\.id)) }

        phase.withLock { $0 = 1 }
        _ = await harness.refresher.refresh(force: true)
        let afterDegraded = try harness.store.load()
        #expect(afterDegraded.items.count == 6, "nothing dropped for missing from an incomplete document")
        if degraded.hasSuffix("Broken") {
            #expect(afterDegraded.feed(id: feed.id)?.etag == nil, "a truncated document isn't cached")
        }

        phase.withLock { $0 = 2 }
        let restored = await harness.refresher.refresh(force: true)
        #expect(restored.newItems == 0)
        #expect(try harness.store.load().items.allSatisfy { $0.isRead })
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
        #expect(harness.widgetState.lastSuccessfulRefresh == nil, "only full refreshes count as global")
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
        guard case .added(let feed) = try await harness.refresher.addFeed(url: url) else {
            Issue.record("expected the feed to be added")
            return
        }
        #expect(feed.title == "Stub Feed")
        let snapshot = try harness.store.load()
        #expect(snapshot.feeds.map(\.id) == [feed.id])
        #expect(snapshot.items.count == 3)
        #expect(snapshot.feeds[0].nextFetchAt == harness.clock.now.addingTimeInterval(30 * 60))

        await #expect(throws: FeedRefresher.AddFeedError.alreadySubscribed) {
            _ = try await harness.refresher.addFeed(url: url)
        }
        await #expect(throws: FeedRefresher.AddFeedError.noFeedFound, "a page without feed links") {
            _ = try await harness.refresher.addFeed(url: URL(string: "https://\(host)/page")!)
        }
    }

    @Test func addFeedDiscoversTheFeedOfAWebPage() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        // Unquoted attributes make this invalid XML, as most real pages are.
        let page = "<!DOCTYPE html><html lang=en><head><link rel=alternate type=application/rss+xml href=/feed.xml></head><body><p>Hi<br></body></html>"
        let host = StubURLProtocol.register { request in
            request.url?.path() == "/feed.xml" ? .ok(Self.rss(["a"])) : .ok(Data(page.utf8), headers: ["Content-Type": "text/html"])
        }
        guard case .added(let feed) = try await harness.refresher.addFeed(url: URL(string: "https://\(host)/")!) else {
            Issue.record("expected the linked feed to be added")
            return
        }
        #expect(feed.url == URL(string: "https://\(host)/feed.xml"))
        #expect(StubURLProtocol.requests(for: host).map { $0.url?.path() } == ["/", "/feed.xml"])
    }

    @Test func addFeedOffersAChoiceWhenAPageLinksSeveralFeeds() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let page = """
        <html><head>
        <link rel="alternate" type="application/rss+xml" title="Comments" href="/comments.xml">
        <link rel="alternate" type="application/atom+xml" title="Posts" href="/atom.xml">
        </head></html>
        """
        let host = StubURLProtocol.register { _ in .ok(Data(page.utf8), headers: ["Content-Type": "text/html; charset=utf-8"]) }
        let outcome = try await harness.refresher.addFeed(url: URL(string: "https://\(host)/")!)
        #expect(outcome == .choose([
            DiscoveredFeed(url: URL(string: "https://\(host)/atom.xml")!, title: "Posts"),
            DiscoveredFeed(url: URL(string: "https://\(host)/comments.xml")!, title: "Comments"),
        ]))
        #expect(try harness.store.load().feeds.isEmpty)
    }

    @Test func importedCustomTitlesMatchingTheFeedAreDropped() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let host = StubURLProtocol.register { request in .ok(Self.rss(["a"])) }
        try harness.store.mutate { snapshot in
            _ = snapshot.importFeeds([
                OPML.Outline(title: "Stub Feed", feedURL: URL(string: "https://\(host)/same")!, siteURL: nil),
                OPML.Outline(title: "My Name", feedURL: URL(string: "https://\(host)/renamed")!, siteURL: nil),
            ])
        }
        _ = await harness.refresher.refresh()
        let feeds = try harness.store.load().feeds
        #expect(feeds.map(\.customTitle) == [nil, "My Name"])
        #expect(feeds.map(\.displayTitle) == ["Stub Feed", "My Name"])
    }
}
