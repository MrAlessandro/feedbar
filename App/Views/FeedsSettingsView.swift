import AppKit
import FeedKit
import SwiftUI

struct FeedsSettingsView: View {
    @Environment(AppModel.self) private var model

    @State private var address = ""
    @State private var isAdding = false
    @State private var addError: String?
    @State private var selection: Feed.ID?
    @State private var renaming: Feed?
    @State private var newName = ""
    @State private var removing: Feed?
    @FocusState private var addressFieldFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                TextField("Feed address", text: $address, prompt: Text("https://example.com/feed.xml"))
                    .textFieldStyle(.roundedBorder)
                    .focused($addressFieldFocused)
                    .onSubmit(addFeed)
                    .disabled(isAdding)
                if isAdding {
                    ProgressView()
                        .controlSize(.small)
                }
                Button("Add", action: addFeed)
                    .disabled(address.trimmingCharacters(in: .whitespaces).isEmpty || isAdding)
            }
            if let addError {
                Text(addError)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            List(selection: $selection) {
                ForEach(model.snapshot.feeds) { feed in
                    FeedRow(feed: feed)
                        .tag(feed.id)
                        .contextMenu { contextMenu(for: feed) }
                }
            }
            .listStyle(.bordered(alternatesRowBackgrounds: true))
            .overlay {
                if model.snapshot.feeds.isEmpty {
                    Text("Add a feed address above to get started.")
                        .foregroundStyle(.secondary)
                }
            }
            .onDeleteCommand {
                removing = selectedFeed
            }

            HStack {
                Button("Rename…") { beginRename(selectedFeed) }
                    .disabled(selectedFeed == nil)
                Button("Remove…") { removing = selectedFeed }
                    .disabled(selectedFeed == nil)
                Spacer()
                if model.isRefreshing {
                    ProgressView()
                        .controlSize(.small)
                }
                Button("Refresh Now") {
                    Task { await model.refresh(force: true) }
                }
                .disabled(model.isRefreshing || model.snapshot.feeds.isEmpty)
            }
        }
        .padding(20)
        .alert("Rename Feed", isPresented: isPresented($renaming), presenting: renaming) { feed in
            TextField("Name", text: $newName)
            Button("Rename") {
                Task { await model.renameFeed(feed.id, to: newName) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { feed in
            Text("Leave empty to use the feed's own title, “\(feed.title)”.")
        }
        .confirmationDialog(
            "Remove “\(removing?.displayTitle ?? "")”?",
            isPresented: isPresented($removing),
            presenting: removing
        ) { feed in
            Button("Remove", role: .destructive) {
                Task { await model.removeFeed(feed.id) }
            }
        } message: { _ in
            Text("Its articles are removed too.")
        }
        .onAppear {
            addressFieldFocused = model.snapshot.feeds.isEmpty
        }
    }

    private var selectedFeed: Feed? {
        selection.flatMap { model.snapshot.feed(id: $0) }
    }

    @ViewBuilder
    private func contextMenu(for feed: Feed) -> some View {
        Button("Rename…") { beginRename(feed) }
        if let siteURL = feed.siteURL {
            Button("Open Site") { NSWorkspace.shared.open(siteURL) }
        }
        Button("Copy Feed Address") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(feed.url.absoluteString, forType: .string)
        }
        Divider()
        Button("Remove…") { removing = feed }
    }

    private func beginRename(_ feed: Feed?) {
        guard let feed else { return }
        newName = feed.customTitle ?? ""
        renaming = feed
    }

    private func addFeed() {
        let input = address
        guard !input.trimmingCharacters(in: .whitespaces).isEmpty, !isAdding else { return }
        isAdding = true
        addError = nil
        Task {
            do {
                try await model.addFeed(input)
                address = ""
            } catch {
                addError = error.localizedDescription
            }
            isAdding = false
        }
    }

    private func isPresented(_ item: Binding<Feed?>) -> Binding<Bool> {
        Binding(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })
    }
}

private struct FeedRow: View {
    let feed: Feed

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(feed.displayTitle)
                .fontWeight(.medium)
                .lineLimit(1)
            Text(feed.url.absoluteString)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            status
                .font(.caption)
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private var status: some View {
        if let error = feed.lastError {
            Label(error, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .lineLimit(2)
        } else if let lastFetchedAt = feed.lastFetchedAt {
            TimelineView(.periodic(from: .now, by: 60)) { context in
                Text("Updated \(RelativeTime.string(for: lastFetchedAt, relativeTo: context.date))")
            }
            .foregroundStyle(.secondary)
        } else {
            Text("Not updated yet")
                .foregroundStyle(.secondary)
        }
    }
}
