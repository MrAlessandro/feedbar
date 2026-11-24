import AppIntents
import FeedKit

/// The widget's configuration: one feed (or all feeds), optionally unread items only.
struct SelectFeedIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Choose Feed"
    static let description: IntentDescription? = IntentDescription("Show the latest headlines from one feed or from all feeds.")

    @Parameter(title: "Feed", description: "Leave empty to show all feeds.")
    var feed: FeedEntity?

    @Parameter(title: "Unread Only", default: false)
    var unreadOnly: Bool

    init() {}

    init(feed: FeedEntity?, unreadOnly: Bool = false) {
        self.feed = feed
        self.unreadOnly = unreadOnly
    }

    var filter: FeedFilter {
        FeedFilter(feedID: feed?.id, unreadOnly: unreadOnly)
    }
}
