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

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)")
    }
}

struct FeedEntityQuery: EntityQuery {
    func entities(for identifiers: [FeedEntity.ID]) async throws -> [FeedEntity] {
        let feeds = try AppGroup.store().load().feeds
        return identifiers.compactMap { id in
            feeds.first { $0.id == id }.map(FeedEntity.init(feed:))
        }
    }

    func suggestedEntities() async throws -> [FeedEntity] {
        try AppGroup.store().load().feeds.map(FeedEntity.init(feed:))
    }
}
