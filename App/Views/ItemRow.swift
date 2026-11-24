import AppKit
import FeedKit
import SwiftUI

struct ItemRow: View {
    let item: FeedItem
    let feedTitle: String
    let feedIcon: NSImage?

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            // Unread is shown by a filled dot *and* heavier title weight, not by color alone.
            Circle()
                .fill(item.isRead ? Color.clear : Color.accentColor)
                .frame(width: 7, height: 7)
                .padding(.top, 5)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title)
                    .font(.system(size: 13, weight: item.isRead ? .regular : .semibold))
                    .foregroundStyle(item.isRead ? .secondary : .primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                HStack(spacing: 4) {
                    FeedIcon(image: feedIcon, size: 12)
                    TimelineView(.periodic(from: .now, by: 60)) { context in
                        Text(metadata(now: context.date))
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(item.isRead ? "" : "Unread. ")\(item.title). \(metadata(now: Date()))")
    }

    private func metadata(now: Date) -> String {
        "\(feedTitle) · \(RelativeTime.string(for: item.sortDate, relativeTo: now))"
    }
}
