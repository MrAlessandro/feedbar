import AppIntents
import FeedKit

/// A subscribed feed, as offered in the widget's configuration.
struct FeedEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Feed"
    static let defaultQuery = FeedEntityQuery()

    let id: UUID
    let title: String

    init(feed: Feed) {
        id = feed.id
        title = feed.displayTitle
    }

    /// Stands in for a feed that was removed, so a widget configured for it can say so instead of
    /// quietly falling back to all feeds.
    init(removedFeedID id: UUID) {
        self.id = id
        title = "Removed Feed"
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)")
    }
}

struct FeedEntityQuery: EntityQuery {
    func entities(for identifiers: [FeedEntity.ID]) async throws -> [FeedEntity] {
        let feeds = try AppGroup.store().load().feeds
        return identifiers.map { id in
            feeds.first { $0.id == id }.map(FeedEntity.init(feed:)) ?? FeedEntity(removedFeedID: id)
        }
    }

    func suggestedEntities() async throws -> [FeedEntity] {
        try AppGroup.store().load().feeds.map(FeedEntity.init(feed:))
    }
}
