import SwiftUI
import WidgetKit

@main
struct FeedBarWidgetBundle: WidgetBundle {
    var body: some Widget {
        FeedBarWidget()
    }
}

struct FeedBarWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: WidgetKind.feeds, intent: SelectFeedIntent.self, provider: Provider()) { entry in
            FeedWidgetView(entry: entry)
        }
        .configurationDisplayName("FeedBar")
        .description("The latest headlines from your feeds.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .systemExtraLarge])
    }
}

#Preview("Small", as: .systemSmall) {
    FeedBarWidget()
} timeline: {
    FeedEntry.sample(family: .systemSmall)
}

#Preview("Medium", as: .systemMedium) {
    FeedBarWidget()
} timeline: {
    FeedEntry.sample(family: .systemMedium)
}

#Preview("Large", as: .systemLarge) {
    FeedBarWidget()
} timeline: {
    FeedEntry.sample(family: .systemLarge)
}

#Preview("Extra Large", as: .systemExtraLarge) {
    FeedBarWidget()
} timeline: {
    FeedEntry.sample(family: .systemExtraLarge)
}
