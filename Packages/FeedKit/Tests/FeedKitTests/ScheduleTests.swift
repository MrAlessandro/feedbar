import Foundation
import Testing
@testable import FeedKit

@Suite struct ScheduleTests {
    let now = utc(2024, 11, 5, 12)
    let interval: TimeInterval = 30 * 60

    @Test func backoffDoublesUpToSixHours() {
        let minutes = (0...7).map { FeedSchedule.backoff(consecutiveFailures: $0) / 60 }
        #expect(minutes == [0, 30, 60, 120, 240, 360, 360, 360])
        #expect(FeedSchedule.backoff(consecutiveFailures: 1000) == 6 * 3600)
    }

    @Test func successUsesIntervalTTLAndMaxAgeAsLowerBounds() {
        func next(ttl: Int?, maxAge: TimeInterval?) -> TimeInterval {
            FeedSchedule.nextFetchAfterSuccess(now: now, interval: interval, ttlMinutes: ttl, maxAge: maxAge).timeIntervalSince(now)
        }
        #expect(next(ttl: nil, maxAge: nil) == 30 * 60)
        #expect(next(ttl: 10, maxAge: nil) == 30 * 60, "a short ttl never polls faster than the interval")
        #expect(next(ttl: 60, maxAge: nil) == 60 * 60)
        #expect(next(ttl: nil, maxAge: 7200) == 7200)
        #expect(next(ttl: 90, maxAge: 3600) == 90 * 60)
        #expect(next(ttl: 1440, maxAge: nil) == 2 * 3600, "a once-a-day ttl is still checked every two hours")
        #expect(next(ttl: nil, maxAge: 10 * 86400) == 2 * 3600, "max-age is capped at two hours too")
    }

    @Test func failureUsesBackoffAndRetryAfter() {
        func next(failures: Int, interval: TimeInterval = 30 * 60, retryAfter: Date? = nil) -> TimeInterval {
            FeedSchedule.nextFetchAfterFailure(now: now, interval: interval, consecutiveFailures: failures, retryAfter: retryAfter)
                .timeIntervalSince(now)
        }
        #expect(next(failures: 1) == 30 * 60)
        #expect(next(failures: 3) == 120 * 60)
        #expect(next(failures: 1, interval: 60 * 60) == 60 * 60, "never sooner than the interval")
        #expect(next(failures: 1, retryAfter: now.addingTimeInterval(3 * 3600)) == 3 * 3600)
        #expect(next(failures: 1, retryAfter: now.addingTimeInterval(60)) == 30 * 60)
        #expect(next(failures: 1, retryAfter: now.addingTimeInterval(5 * 86400)) == 86400, "Retry-After is honored for up to a day")
    }

    @Test func parsesCacheControl() {
        #expect(FeedFetcher.maxAge("public, max-age=600") == 600)
        #expect(FeedFetcher.maxAge("max-age=\"120\", must-revalidate") == 120)
        #expect(FeedFetcher.maxAge("no-cache, max-age=600") == nil)
        #expect(FeedFetcher.maxAge("max-age=0") == nil)
        #expect(FeedFetcher.maxAge("s-maxage=600") == nil)
        #expect(FeedFetcher.maxAge(nil) == nil)
        #expect(FeedFetcher.maxAge("=") == nil)
        #expect(FeedFetcher.maxAge("max-age=60,=") == 60)
        #expect(FeedFetcher.maxAge(", ,max-age=5") == 5)
        #expect(FeedFetcher.maxAge("max-age") == nil)
    }

    @Test func parsesRetryAfter() {
        #expect(FeedFetcher.retryAfter("120", now: now) == now.addingTimeInterval(120))
        #expect(FeedFetcher.retryAfter("Tue, 05 Nov 2024 13:00:00 GMT", now: now) == utc(2024, 11, 5, 13))
        #expect(FeedFetcher.retryAfter("soon", now: now) == nil)
        #expect(FeedFetcher.retryAfter(nil, now: now) == nil)
    }
}
