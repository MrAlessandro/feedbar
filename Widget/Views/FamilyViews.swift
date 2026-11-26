import FeedKit
import SwiftUI
import WidgetKit

struct FeedWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: FeedEntry

    var body: some View {
        Group {
            switch entry.content {
            case .items:
                switch family {
                case .systemSmall: SmallWidgetView(entry: entry)
                case .systemLarge: LargeWidgetView(entry: entry)
                case .systemExtraLarge: ExtraLargeWidgetView(entry: entry)
                default: MediumWidgetView(entry: entry)
                }
            case .noFeeds, .feedMissing, .unavailable:
                EmptyStateView(content: entry.content)
            }
        }
        // The standard widget fill rather than an AppKit color: the system archives the views and
        // draws them in its own process.
        .containerBackground(.fill.tertiary, for: .widget)
        .environment(\.locale, UILocale.current)
    }
}

/// Feed name, unread count, the latest headline and its age. The whole widget opens the headline.
struct SmallWidgetView: View {
    let entry: FeedEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            FeedTitle(entry: entry)
                .font(.caption.weight(.semibold))
            StatusText(entry: entry, showsIssues: true)
            if let item = entry.items.first {
                HStack(alignment: .top, spacing: 4) {
                    UnreadDot(isRead: item.isRead)
                        .padding(.top, 5)
                    Text(item.title)
                        .font(.headline.weight(item.isRead ? .regular : .semibold))
                        .foregroundStyle(item.isRead ? .secondary : .primary)
                        .lineLimit(3)
                }
                .padding(.top, 2)
                Spacer(minLength: 0)
                ItemMetadata(item: item, entry: entry)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else {
                NoItemsView(entry: entry)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .widgetURL(entry.items.first?.url ?? DeepLink.app.url)
    }
}

struct MediumWidgetView: View {
    let entry: FeedEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            WidgetHeader(entry: entry, showsIssues: true) {
                RefreshButton(entry: entry)
            }
            if entry.items.isEmpty {
                NoItemsView(entry: entry)
                    .widgetURL(DeepLink.app.url)
            } else {
                ItemListView(entry: entry, items: entry.items, slots: FeedEntry.pageSize(for: .systemMedium))
            }
        }
    }
}

struct LargeWidgetView: View {
    let entry: FeedEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            WidgetHeader(entry: entry) {
                RefreshButton(entry: entry)
            }
            if entry.items.isEmpty {
                NoItemsView(entry: entry)
                    .widgetURL(DeepLink.app.url)
            } else {
                ItemListView(entry: entry, items: entry.items, slots: FeedEntry.pageSize(for: .systemLarge))
            }
            WidgetFooter(entry: entry) {
                ListControls(entry: entry)
            }
        }
    }
}

/// Two columns of six, with a summary line under each title.
struct ExtraLargeWidgetView: View {
    let entry: FeedEntry

    var body: some View {
        let perColumn = FeedEntry.pageSize(for: .systemExtraLarge) / 2
        VStack(alignment: .leading, spacing: 8) {
            WidgetHeader(entry: entry) {
                RefreshButton(entry: entry)
            }
            if entry.items.isEmpty {
                NoItemsView(entry: entry)
                    .widgetURL(DeepLink.app.url)
            } else {
                HStack(alignment: .top, spacing: 16) {
                    ItemListView(entry: entry, items: Array(entry.items.prefix(perColumn)), slots: perColumn, summaryLines: 1)
                    ItemListView(entry: entry, items: Array(entry.items.dropFirst(perColumn)), slots: perColumn, summaryLines: 1)
                }
            }
            WidgetFooter(entry: entry) {
                ListControls(entry: entry)
            }
        }
    }
}
