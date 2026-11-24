import AppKit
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

struct FeedTitle: View {
    let entry: FeedEntry

    var body: some View {
        Label {
            Text(entry.title)
                .lineLimit(1)
        } icon: {
            if entry.feedIcon != nil {
                WidgetFeedIcon(data: entry.feedIcon, size: 14)
            } else {
                Image(systemName: "dot.radiowaves.up.forward")
            }
        }
        .widgetAccentable()
    }
}

/// A feed's site icon from the App Group's favicon cache; nothing when there is none.
struct WidgetFeedIcon: View {
    let data: Data?
    var size: CGFloat = 10

    var body: some View {
        if let data, let image = NSImage(data: data) {
            icon(Image(nsImage: image).resizable())
                .aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.2, style: .continuous))
                .accessibilityHidden(true)
        }
    }

    /// With a tinted or clear widget style, show the icon desaturated rather than as a solid tint.
    @ViewBuilder
    private func icon(_ image: Image) -> some View {
        if #available(macOS 15, *) {
            image.widgetAccentedRenderingMode(.desaturated)
        } else {
            image
        }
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
        .invalidatableContent()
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
            // The most detailed layout that fits the row's slot. Family sizes and margins differ
            // between Macs, displays and macOS versions, so rows adapt instead of overflowing.
            ViewThatFits(in: .vertical) {
                stacked(titleLines: 2, summaryLines: summaryLines)
                stacked(titleLines: 1, summaryLines: summaryLines)
                stacked(titleLines: 1, summaryLines: 0)
                inline
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(item.isRead ? item.title : "Unread: \(item.title)")
    }

    private func stacked(titleLines: Int, summaryLines: Int) -> some View {
        HStack(alignment: .top, spacing: 6) {
            UnreadDot(isRead: item.isRead)
                .padding(.top, 4)
            VStack(alignment: .leading, spacing: 1) {
                title
                    .lineLimit(titleLines)
                if summaryLines > 0, let summary = item.summary {
                    Text(summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(summaryLines)
                }
                ItemMetadata(item: item, entry: entry)
                    .font(.caption2)
                    .foregroundStyle(metadataStyle)
            }
            Spacer(minLength: 0)
        }
    }

    /// Title and age on one line, for the tightest slots.
    private var inline: some View {
        HStack(spacing: 6) {
            UnreadDot(isRead: item.isRead)
            title
                .lineLimit(1)
            Spacer(minLength: 4)
            WidgetTime.relative(item.date, reference: entry.date)
                .font(.caption2)
                .foregroundStyle(metadataStyle)
                .fixedSize()
        }
    }

    private var title: some View {
        Text(item.title)
            .font(.subheadline.weight(item.isRead ? .regular : .semibold))
            .foregroundStyle(item.isRead ? .secondary : .primary)
    }

    /// Tertiary text is too faint once the system desaturates the widget.
    private var metadataStyle: AnyShapeStyle {
        renderingMode == .fullColor ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.secondary)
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
                if item.icon != nil {
                    WidgetFeedIcon(data: item.icon)
                        .padding(.trailing, 3)
                }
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

/// A fixed number of equally tall row slots, so rows line up the same way on every page and each
/// row adapts its layout to the slot instead of pushing rows out of the widget.
struct ItemListView: View {
    let entry: FeedEntry
    let items: [WidgetItem]
    let slots: Int
    var summaryLines = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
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
        .invalidatableContent()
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

// MARK: - Interactive controls

/// Header button that runs `RefreshFeedsIntent` for the widget's configuration.
struct RefreshButton: View {
    let entry: FeedEntry

    var body: some View {
        Button(intent: RefreshFeedsIntent(configKey: entry.configKey)) {
            Image(systemName: "arrow.clockwise")
                .font(.caption.weight(.semibold))
                .frame(width: 18, height: 16)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .help("Refresh")
        .accessibilityLabel("Refresh")
    }
}

/// Footer controls of large and extra-large widgets: mark all read, previous page, next page.
struct ListControls: View {
    let entry: FeedEntry

    var body: some View {
        HStack(spacing: 12) {
            Button(intent: MarkAllReadIntent(configKey: entry.configKey)) {
                Label("Mark All Read", systemImage: "checkmark.circle")
            }
            .enabled(entry.unreadCount > 0)
            if entry.pageCount > 1 {
                HStack(spacing: 8) {
                    Button(intent: ChangePageIntent(direction: .previous, configKey: entry.configKey, currentPage: entry.page)) {
                        Image(systemName: "chevron.left")
                            .frame(width: 20, height: 18)
                            .contentShape(Rectangle())
                    }
                    .enabled(entry.hasPrevious)
                    .accessibilityLabel("Previous Page")
                    Button(intent: ChangePageIntent(direction: .next, configKey: entry.configKey, currentPage: entry.page)) {
                        Image(systemName: "chevron.right")
                            .frame(width: 20, height: 18)
                            .contentShape(Rectangle())
                    }
                    .enabled(entry.hasNext)
                    .accessibilityLabel("Next Page")
                }
            }
        }
        .buttonStyle(.plain)
        .font(.caption.weight(.medium))
        .lineLimit(1)
        .fixedSize() // the footer hint truncates first
    }
}

private extension View {
    /// Disables the control and dims it, since a disabled button isn't always drawn dimmed in a widget.
    func enabled(_ isEnabled: Bool) -> some View {
        disabled(!isEnabled)
            .opacity(isEnabled ? 1 : 0.35)
    }
}
