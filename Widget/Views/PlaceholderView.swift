import SwiftUI
import WidgetKit

struct PlaceholderView: View {
    let entry: PlaceholderEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("FeedBar", systemImage: "dot.radiowaves.up.forward")
                .font(.headline)
                .widgetAccentable()
            Text(entry.appGroupReady ? "Headlines will appear here." : "App Group unavailable")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
