import SwiftUI
import WidgetKit

@main
struct FeedBarWidgetBundle: WidgetBundle {
    var body: some Widget {
        FeedBarWidget()
    }
}

struct FeedBarWidget: Widget {
    static let kind = "FeedBarWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Self.kind, provider: Provider()) { entry in
            PlaceholderView(entry: entry)
                .containerBackground(for: .widget) { Color.clear }
        }
        .configurationDisplayName("FeedBar")
        .description("Latest headlines from your feeds.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .systemExtraLarge])
    }
}
