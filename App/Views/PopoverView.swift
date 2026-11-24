import AppKit
import FeedKit
import SwiftUI

/// The menu bar window: header, item list and footer.
struct PopoverView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            PopoverHeader()
            Divider()
            if let warning = model.storageWarning {
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Divider()
            }
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            PopoverFooter()
        }
        .frame(width: 360, height: 520)
    }

    @ViewBuilder
    private var content: some View {
        if model.snapshot.feeds.isEmpty {
            NoFeedsView()
        } else if model.visibleItems.isEmpty {
            ContentUnavailableView("No Articles Yet", systemImage: "tray", description: Text("New articles will appear here."))
        } else {
            List(model.visibleItems) { item in
                Button {
                    model.open(item)
                } label: {
                    ItemRow(item: item, feedTitle: model.feedTitles[item.feedID] ?? "", feedIcon: model.feedIcons[item.feedID])
                }
                .buttonStyle(.plain)
                .contextMenu { ItemContextMenu(item: item) }
            }
            .listStyle(.plain)
        }
    }
}

private struct PopoverHeader: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(unreadTitle)
                        .font(.headline)
                    TimelineView(.periodic(from: .now, by: 60)) { context in
                        Text(updatedText(now: context.date))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Group {
                    if model.isRefreshing {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Button {
                            Task { await model.refresh(force: true) }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .buttonStyle(.borderless)
                        .keyboardShortcut("r")
                        .help("Refresh all feeds")
                        .accessibilityLabel("Refresh")
                        .disabled(model.snapshot.feeds.isEmpty)
                    }
                }
                .frame(width: 20, height: 20)
            }
            if model.snapshot.feeds.count > 1 {
                Picker("Feed", selection: $model.filterFeedID) {
                    Text("All Feeds").tag(Feed.ID?.none)
                    Divider()
                    ForEach(model.snapshot.feeds) { feed in
                        Text(feed.displayTitle).tag(Feed.ID?.some(feed.id))
                    }
                }
                .labelsHidden()
            }
        }
        .padding(12)
    }

    private var unreadTitle: String {
        let unread = model.visibleItems.reduce(0) { $1.isRead ? $0 : $0 + 1 }
        return unread == 0 ? "All caught up" : "\(unread) unread"
    }

    private func updatedText(now: Date) -> String {
        guard let date = model.lastRefreshDate else { return "Not updated yet" }
        return "Updated \(RelativeTime.string(for: date, relativeTo: now))"
    }
}

private struct PopoverFooter: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack {
            SettingsButton {
                Label("Settings…", systemImage: "gearshape")
            }
            .keyboardShortcut(",")
            Spacer()
            Button("Mark All Read") {
                Task { await model.markAllVisibleRead() }
            }
            .disabled(!model.visibleItems.contains { !$0.isRead })
            Button("Quit") {
                NSApp.terminate(nil)
            }
            .keyboardShortcut("q")
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

private struct NoFeedsView: View {
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "dot.radiowaves.up.forward")
                .font(.system(size: 40))
                .foregroundStyle(.secondary)
            Text("No Feeds Yet")
                .font(.title3.weight(.semibold))
            Text("Add an RSS, Atom or JSON feed to see its latest headlines here and in FeedBar widgets.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            SettingsButton(tab: .feeds) {
                Text("Add Feed…")
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(24)
    }
}

private struct ItemContextMenu: View {
    @Environment(AppModel.self) private var model
    let item: FeedItem

    var body: some View {
        Button(item.isRead ? "Mark as Unread" : "Mark as Read") {
            Task { await model.setRead(!item.isRead, itemIDs: [item.id]) }
        }
        if let url = item.url {
            Button("Copy Link") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(url.absoluteString, forType: .string)
            }
        }
        if let siteURL = model.snapshot.feed(id: item.feedID)?.siteURL {
            Button("Open Feed Site") {
                NSWorkspace.shared.open(siteURL)
            }
        }
    }
}

/// Opens the Settings window, optionally on a given tab.
///
/// Uses `OpenSettingsAction`, the programmatic form of `SettingsLink`, so the app can activate
/// itself first: as a menu bar–only app it would otherwise open Settings behind other windows.
struct SettingsButton<Label: View>: View {
    var tab: SettingsTab?
    @ViewBuilder var label: () -> Label

    @Environment(\.openSettings) private var openSettings
    @Environment(AppModel.self) private var model

    var body: some View {
        Button {
            if let tab { model.settingsTab = tab }
            NSApp.activate()
            openSettings()
        } label: {
            label()
        }
    }
}
