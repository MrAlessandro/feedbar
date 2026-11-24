import Foundation

/// Compact, localized relative times for list rows: "now", "5m ago", "yesterday", then "Nov 5".
enum RelativeTime {
    static func string(for date: Date, relativeTo now: Date = Date()) -> String {
        let elapsed = now.timeIntervalSince(date)
        guard elapsed < 7 * 24 * 60 * 60 else {
            return date.formatted(.dateTime.month(.abbreviated).day())
        }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        formatter.dateTimeStyle = .named
        // Anything under a minute (or slightly in the future, from clock skew) reads as "now".
        return formatter.localizedString(for: elapsed < 60 ? now : date, relativeTo: now)
    }
}
