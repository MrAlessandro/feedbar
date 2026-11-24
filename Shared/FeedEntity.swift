import AppIntents
import FeedKit

/// A subscribed feed, as offered in the widget's configuration.
struct FeedEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Feed"
    static let defaultQuery = FeedEntityQuery()

    let id: UUID
    let title: String
    let icon: Data?

    init(feed: Feed, icon: Data? = nil) {
        id = feed.id
        title = feed.displayTitle
        self.icon = icon
    }

    /// Stands in for a feed that was removed, so a widget configured for it can say so instead of
    /// quietly falling back to all feeds.
    init(removedFeedID id: UUID) {
        self.id = id
        title = "Removed Feed"
        icon = nil
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)", image: icon.map { DisplayRepresentation.Image(data: $0) })
    }
}

struct FeedEntityQuery: EntityQuery {
    func entities(for identifiers: [FeedEntity.ID]) async throws -> [FeedEntity] {
        let entities = try allFeeds()
        return identifiers.map { id in
            entities.first { $0.id == id } ?? FeedEntity(removedFeedID: id)
        }
    }

    func suggestedEntities() async throws -> [FeedEntity] {
        try allFeeds()
    }

    private func allFeeds() throws -> [FeedEntity] {
        let store = try AppGroup.store()
        let favicons = FaviconStore(nextTo: store)
        return try store.load().feeds.map { FeedEntity(feed: $0, icon: favicons.iconData(for: $0.id)) }
    }
}
