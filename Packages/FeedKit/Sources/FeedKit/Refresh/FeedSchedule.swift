import Foundation

/// When a feed may be fetched next.
public enum FeedSchedule {
    public static let baseBackoff: TimeInterval = 15 * 60
    public static let maxBackoff: TimeInterval = 6 * 60 * 60
    /// `<ttl>` and `max-age` are honored up to this long, so a feed that asks to be read once a day is
    /// still checked every two hours.
    public static let maxFreshnessHint: TimeInterval = 2 * 60 * 60
    /// `Retry-After`, sent with a 429 or 503, is honored up to this long.
    public static let maxRetryAfter: TimeInterval = 24 * 60 * 60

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
        let hint = min(max(ttl, maxAge ?? 0), maxFreshnessHint)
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
        return max(next, min(retryAfter, now.addingTimeInterval(maxRetryAfter)))
    }
}
