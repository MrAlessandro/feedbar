import Foundation

/// The locale for formatted values: the language the UI is shown in, with the user's region.
///
/// FeedBar's strings are English-only, so dates and numbers are formatted in English too and never
/// mix languages with the surrounding text. SwiftUI formats `Text(_:format:)` with the
/// environment's locale, so root views set `.environment(\.locale, UILocale.current)`.
enum UILocale {
    static let current: Locale = {
        let language = Bundle.main.preferredLocalizations.first ?? "en"
        guard let region = Locale.current.region?.identifier else { return Locale(identifier: language) }
        return Locale(identifier: "\(language)_\(region)")
    }()
}

/// Compact relative times for list rows: "now", "5m ago", "yesterday", then "Nov 5".
enum RelativeTime {
    static func string(for date: Date, relativeTo now: Date = Date()) -> String {
        let elapsed = now.timeIntervalSince(date)
        guard elapsed < 7 * 24 * 60 * 60 else {
            return date.formatted(.dateTime.month(.abbreviated).day().locale(UILocale.current))
        }
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = UILocale.current
        formatter.unitsStyle = .abbreviated
        formatter.dateTimeStyle = .named
        // Anything under a minute (or slightly in the future, from clock skew) reads as "now".
        return formatter.localizedString(for: elapsed < 60 ? now : date, relativeTo: now)
    }
}
