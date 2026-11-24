import Foundation
import FeedKit

/// The App Group shared by the menu bar app and the widget extension.
///
/// The identifier comes from the `AppGroupIdentifier` Info.plist key, which project.yml sets to
/// `$(TeamIdentifierPrefix)$(BUNDLE_ID_PREFIX).feedbar` for both targets.
enum AppGroup {
    static let identifier: String = {
        guard let value = Bundle.main.object(forInfoDictionaryKey: "AppGroupIdentifier") as? String,
              !value.isEmpty else {
            Log.store.fault("AppGroupIdentifier is missing from Info.plist")
            return ""
        }
        return value
    }()

    /// The shared store; throws when the App Group container isn't available (e.g. unsigned builds,
    /// or a `DEVELOPMENT_TEAM` that doesn't match the entitlement).
    static func store() throws -> FeedStore {
        try FeedStore(appGroupIdentifier: identifier)
    }

    /// Shared settings and widget paging state in the App Group's defaults suite.
    static var widgetState: WidgetState {
        WidgetState(suiteName: identifier.isEmpty ? nil : identifier)
    }
}

/// The `kind` of FeedBar's widget, used to configure it and to reload its timelines.
enum WidgetKind {
    static let feeds = "FeedBarWidget"
}
