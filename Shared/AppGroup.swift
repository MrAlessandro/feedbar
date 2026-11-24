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

    /// The shared container directory, or `nil` when the App Group isn't available
    /// (e.g. unsigned builds, or a `DEVELOPMENT_TEAM` that doesn't match the entitlement).
    static var containerURL: URL? {
        guard !identifier.isEmpty else { return nil }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier)
    }
}
