import Foundation
import Testing
@testable import FeedKit

@Suite struct FeedStoreTests {
    @Test func loadsEmptyWhenNothingWasSaved() throws {
        let directory = try TemporaryDirectory()
        defer { directory.remove() }
        #expect(try FeedStore(directory: directory.url).load() == .empty)
    }

    @Test func mutationsRoundTrip() throws {
        let directory = try TemporaryDirectory()
        defer { directory.remove() }
        let store = FeedStore(directory: directory.url)
        let feed = Feed(url: URL(string: "https://example.com/feed")!, title: "Example", etag: "\"abc\"", nextFetchAt: utc(2024, 11, 5))
        let saved = try store.mutate { snapshot in
            snapshot.feeds.append(feed)
            snapshot.items.append(makeItem("1", feedID: feed.id, published: utc(2024, 11, 4, millisecond: 1)))
        }
        #expect(saved.updatedAt > .distantPast)
        #expect(try store.load() == saved)
        #expect(FileManager.default.fileExists(atPath: directory.url.appending(path: FeedStore.fileName).path()))
    }

    @Test func noOpMutationDoesNotWrite() throws {
        let directory = try TemporaryDirectory()
        defer { directory.remove() }
        let store = FeedStore(directory: directory.url)
        try store.mutate { _ in }
        #expect(!FileManager.default.fileExists(atPath: store.fileURL.path()))
    }

    @Test func throwingMutationSavesNothing() throws {
        struct Failure: Error {}
        let directory = try TemporaryDirectory()
        defer { directory.remove() }
        let store = FeedStore(directory: directory.url)
        #expect(throws: Failure.self) {
            try store.mutate { snapshot in
                snapshot.feeds.append(Feed(url: URL(string: "https://example.com")!, title: "x"))
                throw Failure()
            }
        }
        #expect(try store.load() == .empty)
    }

    @Test func corruptFileIsBackedUpAndReplacedWithAnEmptyStore() throws {
        let directory = try TemporaryDirectory()
        defer { directory.remove() }
        let store = FeedStore(directory: directory.url)
        try Data("{ definitely not a snapshot".utf8).write(to: store.fileURL)

        #expect(try store.load() == .empty)
        let backups = try FileManager.default.contentsOfDirectory(atPath: directory.url.path())
            .filter { $0.hasPrefix("feedbar-store.corrupt-") && $0.hasSuffix(".json") }
        #expect(backups.count == 1)

        // The store keeps working afterwards.
        try store.mutate { $0.feeds.append(Feed(url: URL(string: "https://example.com")!, title: "x")) }
        #expect(try store.load().feeds.count == 1)
    }

    @Test func newerSchemaVersionIsTreatedAsCorrupt() throws {
        let directory = try TemporaryDirectory()
        defer { directory.remove() }
        let store = FeedStore(directory: directory.url)
        try Data(#"{"schemaVersion": 99, "feeds": [], "items": [], "updatedAt": 0}"#.utf8).write(to: store.fileURL)
        #expect(try store.load() == .empty)
    }

    @Test func missingSchemaVersionDecodesAsVersionOne() throws {
        let directory = try TemporaryDirectory()
        defer { directory.remove() }
        let store = FeedStore(directory: directory.url)
        try Data(#"{"feeds": [], "items": [], "updatedAt": 1000}"#.utf8).write(to: store.fileURL)
        let snapshot = try store.load()
        #expect(snapshot.schemaVersion == StoreSnapshot.currentSchemaVersion)
        #expect(snapshot.updatedAt == Date(timeIntervalSinceReferenceDate: 1000))
    }

    @Test func concurrentMutationsFromTwoTasksAreSerialized() async throws {
        let directory = try TemporaryDirectory()
        defer { directory.remove() }
        let store = FeedStore(directory: directory.url)
        let perTask = 40

        let failures = await withTaskGroup(of: Int.self) { group in
            for worker in 0..<2 {
                group.addTask {
                    var failures = 0
                    for index in 0..<perTask {
                        do {
                            try store.mutate { snapshot in
                                snapshot.feeds.append(Feed(url: URL(string: "https://example.com/\(worker)/\(index)")!, title: "\(worker)-\(index)"))
                            }
                        } catch {
                            failures += 1
                        }
                    }
                    return failures
                }
            }
            return await group.reduce(0, +)
        }

        #expect(failures == 0)
        let titles = try store.load().feeds.map(\.title)
        #expect(titles.count == 2 * perTask, "no read-modify-write was lost")
        #expect(Set(titles).count == 2 * perTask)
    }
}

@Suite struct WidgetStateTests {
    @Test func refreshIntervalDefaultsAndValidates() {
        let temporary = TemporaryWidgetState()
        defer { temporary.remove() }
        let state = temporary.state
        #expect(state.refreshIntervalMinutes == 30)
        state.setRefreshIntervalMinutes(15)
        #expect(state.refreshInterval == 15 * 60)
        state.setRefreshIntervalMinutes(7)
        #expect(state.refreshIntervalMinutes == 30, "unsupported values fall back to the default")
    }

    @Test func pagesExpire() {
        let temporary = TemporaryWidgetState()
        defer { temporary.remove() }
        let state = temporary.state
        let now = utc(2024, 11, 5, 12)
        #expect(state.page(for: "all", now: now) == 0)
        state.setPage(2, for: "all", now: now)
        #expect(state.page(for: "all", now: now.addingTimeInterval(60)) == 2)
        #expect(state.page(for: "all+unread", now: now) == 0, "pages are per configuration")
        #expect(state.page(for: "all", now: now.addingTimeInterval(WidgetState.pageLifetime + 1)) == 0)
        state.setPage(0, for: "all", now: now)
        #expect(state.page(for: "all", now: now) == 0)
    }

    @Test func lastSuccessfulRefreshRoundTrips() {
        let temporary = TemporaryWidgetState()
        defer { temporary.remove() }
        #expect(temporary.state.lastSuccessfulRefresh == nil)
        let date = utc(2024, 11, 5, 12)
        temporary.state.setLastSuccessfulRefresh(date)
        #expect(temporary.state.lastSuccessfulRefresh == date)
    }
}
