import Foundation

/// When a feed may be fetched next.
public enum FeedSchedule {
    public static let baseBackoff: TimeInterval = 15 * 60
    public static let maxBackoff: TimeInterval = 6 * 60 * 60
    /// Server hints (`<ttl>`, `max-age`, `Retry-After`) are honored up to this long.
    public static let maxServerHint: TimeInterval = 24 * 60 * 60

    /// `min(15 min × 2^failures, 6 h)`, where `failures` includes the failure being scheduled.
    public static func backoff(consecutiveFailures failures: Int) -> TimeInterval {
        guard failures > 0 else { return 0 }
        return min(baseBackoff * pow(2, Double(min(failures, 16))), maxBackoff)
    }

    /// Never sooner than the refresh interval; `<ttl>` and `max-age` can only push it further out.
    public static func nextFetchAfterSuccess(
        now: Date,
        interval: TimeInterval,
        ttlMinutes: Int?,
        maxAge: TimeInterval?
    ) -> Date {
        let ttl = TimeInterval(max(ttlMinutes ?? 0, 0)) * 60
        let hint = min(max(ttl, maxAge ?? 0), maxServerHint)
        return now.addingTimeInterval(max(interval, hint))
    }

    /// The larger of the refresh interval and the backoff, pushed out further by `Retry-After`.
    public static func nextFetchAfterFailure(
        now: Date,
        interval: TimeInterval,
        consecutiveFailures: Int,
        retryAfter: Date?
    ) -> Date {
        let next = now.addingTimeInterval(max(interval, backoff(consecutiveFailures: consecutiveFailures)))
        guard let retryAfter else { return next }
        return max(next, min(retryAfter, now.addingTimeInterval(maxServerHint)))
    }
}
