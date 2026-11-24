import AppKit
import FeedKit
import SwiftUI

struct FeedsSettingsView: View {
    @Environment(AppModel.self) private var model

    @State private var address = ""
    @State private var isAdding = false
    @State private var addError: String?
    @State private var feedChoice: FeedChoice?
    @State private var selection: Feed.ID?
    @State private var renaming: Feed?
    @State private var newName = ""
    @State private var removing: Feed?
    @State private var isImporting = false
    @State private var exportDocument: OPMLDocument?
    @State private var transferMessage: String?
    @FocusState private var addressFieldFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                TextField("Feed or website address", text: $address, prompt: Text("https://example.com"))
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
                    FeedRow(feed: feed, icon: model.feedIcons[feed.id])
                        .tag(feed.id)
                        .contextMenu { contextMenu(for: feed) }
                }
            }
            .listStyle(.bordered(alternatesRowBackgrounds: true))
            .overlay {
                if model.snapshot.feeds.isEmpty {
                    Text("Add a feed or website address above, or import an OPML file.")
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
                Button("Import…") { isImporting = true }
                    .help("Add the feeds of an OPML file exported from another reader")
                Button("Export…") { exportDocument = model.exportOPML() }
                    .help("Save your feeds as an OPML file")
                    .disabled(model.snapshot.feeds.isEmpty)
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
        .alert(transferMessage ?? "", isPresented: isPresented($transferMessage)) {
            Button("OK", role: .cancel) {}
        }
        .sheet(item: $feedChoice) { choice in
            FeedChoiceSheet(candidates: choice.candidates) { feed in
                feedChoice = nil
                addDiscoveredFeed(feed)
            } cancel: {
                feedChoice = nil
            }
        }
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [.opml, .xml], onCompletion: importOPML)
        .fileExporter(
            isPresented: isPresented($exportDocument),
            document: exportDocument,
            contentType: .opml,
            defaultFilename: "FeedBar Subscriptions"
        ) { result in
            if case .failure(let error) = result { transferMessage = error.localizedDescription }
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
                switch try await model.addFeed(input) {
                case .added:
                    address = ""
                case .choose(let candidates):
                    feedChoice = FeedChoice(candidates: candidates)
                }
            } catch {
                addError = error.localizedDescription
            }
            isAdding = false
        }
    }

    private func addDiscoveredFeed(_ feed: DiscoveredFeed) {
        isAdding = true
        addError = nil
        Task {
            do {
                try await model.addFeed(url: feed.url, discoversFeeds: false)
                address = ""
            } catch {
                addError = error.localizedDescription
            }
            isAdding = false
        }
    }

    private func importOPML(_ result: Result<URL, any Error>) {
        let url: URL
        switch result {
        case .success(let picked): url = picked
        case .failure(let error):
            transferMessage = error.localizedDescription
            return
        }
        Task {
            do {
                let isScoped = url.startAccessingSecurityScopedResource()
                defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
                let (added, listed) = try await model.importOPML(Data(contentsOf: url))
                transferMessage = if listed == 0 {
                    "The file doesn't list any feeds."
                } else if added == 0 {
                    "No new feeds: you're already subscribed to all \(listed)."
                } else if added == listed {
                    "Imported \(added) \(added == 1 ? "feed" : "feeds")."
                } else {
                    "Imported \(added) of \(listed) feeds. You were already subscribed to the others."
                }
            } catch {
                transferMessage = error.localizedDescription
            }
        }
    }

    private func isPresented<Value>(_ item: Binding<Value?>) -> Binding<Bool> {
        Binding(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })
    }
}

/// The feeds a web page links, offered after adding its address.
private struct FeedChoice: Identifiable {
    let id = UUID()
    let candidates: [DiscoveredFeed]
}

private struct FeedChoiceSheet: View {
    let candidates: [DiscoveredFeed]
    let choose: (DiscoveredFeed) -> Void
    let cancel: () -> Void
    @State private var selection: DiscoveredFeed.ID?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("This page links several feeds")
                .font(.headline)
            Text("Choose the one to add.")
                .foregroundStyle(.secondary)
            List(candidates, selection: $selection) { candidate in
                VStack(alignment: .leading, spacing: 2) {
                    Text(candidate.title ?? candidate.url.host() ?? candidate.url.absoluteString)
                    Text(candidate.url.absoluteString)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .tag(candidate.id)
            }
            .listStyle(.bordered(alternatesRowBackgrounds: true))
            .frame(minHeight: 140)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: cancel)
                    .keyboardShortcut(.cancelAction)
                Button("Add Feed") {
                    if let chosen = candidates.first(where: { $0.id == selection }) { choose(chosen) }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(selection == nil)
            }
        }
        .padding(20)
        .frame(width: 440)
        .onAppear {
            selection = candidates.first?.id
        }
    }
}

private struct FeedRow: View {
    let feed: Feed
    let icon: NSImage?

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            FeedIcon(image: icon, size: 16)
                .padding(.top, 1)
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
