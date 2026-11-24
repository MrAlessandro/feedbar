import FeedKit
import SwiftUI
import WidgetKit

/// No feeds, a removed feed, or no access to the shared data. Clicking opens FeedBar.
struct EmptyStateView: View {
    let content: FeedEntry.Content

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.title2)
                .widgetAccentable()
            Text(title)
                .font(.headline)
            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .widgetURL(DeepLink.app.url)
    }

    private var symbol: String {
        switch content {
        case .feedMissing: "questionmark.circle"
        case .unavailable: "exclamationmark.triangle"
        case .noFeeds, .items: "dot.radiowaves.up.forward"
        }
    }

    private var title: String {
        switch content {
        case .feedMissing: "Feed not found"
        case .unavailable: "FeedBar data unavailable"
        case .noFeeds, .items: "Add feeds in FeedBar"
        }
    }

    private var message: String {
        switch content {
        case .feedMissing: "Edit the widget to choose another feed."
        case .unavailable: "Open FeedBar to finish setting it up."
        case .noFeeds, .items: "Click to open FeedBar."
        }
    }
}
