import FeedKit
import SwiftUI
import WidgetKit

/// Relative times that stay current between timeline reloads on macOS 15+ ("5 minutes ago"); on
/// macOS 14 a compact string computed at the entry date.
enum WidgetTime {
    static func relative(_ date: Date, reference: Date) -> Text {
        if #available(macOS 15, *) {
            Text(.currentDate, format: .reference(to: date, allowedFields: [.year, .month, .day, .hour, .minute], maxFieldCount: 1))
        } else {
            Text(RelativeTime.string(for: date, relativeTo: reference))
        }
    }
}

struct WidgetHeader<Accessory: View>: View {
    let entry: FeedEntry
    /// Small and medium widgets have no footer, so stale and error hints go in the header.
    var showsIssues = false
    @ViewBuilder var accessory: () -> Accessory

    var body: some View {
        HStack(alignment: .center, spacing: 6) {
            FeedTitle(entry: entry)
                .font(.headline)
            Spacer(minLength: 4)
            StatusText(entry: entry, showsIssues: showsIssues)
            accessory()
        }
    }
}

extension WidgetHeader where Accessory == EmptyView {
    init(entry: FeedEntry, showsIssues: Bool = false) {
        self.init(entry: entry, showsIssues: showsIssues) { EmptyView() }
    }
}

struct FeedTitle: View {
    let entry: FeedEntry

    var body: some View {
        Label {
            Text(entry.title)
                .lineLimit(1)
        } icon: {
            Image(systemName: "dot.radiowaves.up.forward")
        }
        .widgetAccentable()
    }
}

/// The unread count. With `showsIssues` (widgets without a footer), stale data replaces it with
/// "Updated … ago" and feed errors add a warning glyph, so a feed that keeps failing never hides
/// the count.
struct StatusText: View {
    let entry: FeedEntry
    var showsIssues = false

    var body: some View {
        Group {
            if showsIssues, entry.isStale {
                Label { UpdatedText(entry: entry) } icon: { Image(systemName: "clock") }
            } else if showsIssues, let hint = entry.errorHint {
                HStack(spacing: 3) {
                    Image(systemName: "exclamationmark.triangle")
                    unreadText
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text("\(hint). \(unreadText)"))
            } else {
                unreadText
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }

    private var unreadText: Text {
        Text(entry.unreadCount == 0 ? "All read" : "\(entry.unreadCount) unread")
    }
}

/// "Updated 3 hours ago", or "Not updated yet".
struct UpdatedText: View {
    let entry: FeedEntry

    var body: some View {
        if let lastUpdated = entry.lastUpdated {
            Text("Updated \(WidgetTime.relative(lastUpdated, reference: entry.date))")
        } else {
            Text("Not updated yet")
        }
    }
}

/// Filled for unread items, empty for read ones: the state never depends on color alone, and
/// unread titles are also set in a heavier weight.
struct UnreadDot: View {
    let isRead: Bool

    var body: some View {
        Circle()
            .fill(isRead ? AnyShapeStyle(.clear) : AnyShapeStyle(.tint))
            .frame(width: 6, height: 6)
            .widgetAccentable()
            .accessibilityHidden(true)
    }
}

struct ItemRowView: View {
    @Environment(\.widgetRenderingMode) private var renderingMode
    let item: WidgetItem
    let entry: FeedEntry
    var summaryLines = 0

    var body: some View {
        Link(destination: item.url) {
            HStack(alignment: .top, spacing: 6) {
                UnreadDot(isRead: item.isRead)
                    .padding(.top, 4)
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.title)
                        .font(.subheadline.weight(item.isRead ? .regular : .semibold))
                        .foregroundStyle(item.isRead ? .secondary : .primary)
                        .lineLimit(2)
                    if summaryLines > 0, let summary = item.summary {
                        Text(summary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(summaryLines)
                    }
                    ItemMetadata(item: item, entry: entry)
                        .font(.caption2)
                        // Tertiary text is too faint once the system desaturates the widget.
                        .foregroundStyle(renderingMode == .fullColor ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.secondary))
                }
                Spacer(minLength: 0)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(item.isRead ? item.title : "Unread: \(item.title)")
    }
}

/// "Source · 5 minutes ago" for all-feeds widgets, just the time for single-feed ones. A long
/// source name truncates before the time does.
struct ItemMetadata: View {
    let item: WidgetItem
    let entry: FeedEntry

    var body: some View {
        HStack(spacing: 0) {
            if entry.isAllFeeds {
                Text(item.source)
                    .truncationMode(.tail)
                Text(" · ")
            }
            WidgetTime.relative(item.date, reference: entry.date)
                .fixedSize()
        }
        .lineLimit(1)
    }
}

/// A fixed number of equally tall row slots, so rows line up the same way on every page and long
/// titles shrink to one line instead of pushing rows out of the widget.
struct ItemListView: View {
    let entry: FeedEntry
    let items: [WidgetItem]
    let slots: Int
    var summaryLines = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(0..<slots, id: \.self) { index in
                Group {
                    if index < items.count {
                        ItemRowView(item: items[index], entry: entry, summaryLines: summaryLines)
                    } else {
                        Color.clear
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
    }
}

struct NoItemsView: View {
    let entry: FeedEntry

    var body: some View {
        VStack(spacing: 4) {
            Image(systemName: entry.unreadOnly ? "checkmark.circle" : "tray")
                .font(.title2)
                .widgetAccentable()
            Text(entry.unreadOnly ? "All caught up" : "No articles yet")
                .font(.subheadline.weight(.semibold))
            if let hint = entry.errorHint {
                Text(hint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Large and extra-large widgets: stale/error hint or page position, then the controls.
struct WidgetFooter<Controls: View>: View {
    let entry: FeedEntry
    @ViewBuilder var controls: () -> Controls

    var body: some View {
        HStack(spacing: 8) {
            Group {
                if entry.isStale {
                    Label { UpdatedText(entry: entry) } icon: { Image(systemName: "clock") }
                } else if let hint = entry.errorHint {
                    Label(hint, systemImage: "exclamationmark.triangle")
                } else if entry.pageCount > 1 {
                    Text("Page \(entry.page + 1) of \(entry.pageCount)")
                } else {
                    UpdatedText(entry: entry)
                }
            }
            .lineLimit(1)
            Spacer(minLength: 4)
            controls()
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}

extension WidgetFooter where Controls == EmptyView {
    init(entry: FeedEntry) {
        self.init(entry: entry) { EmptyView() }
    }
}
