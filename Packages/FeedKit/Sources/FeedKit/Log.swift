import Foundation
import os

/// Shared `os.Logger` instances.
///
/// The subsystem is the app's bundle id in both processes: the app and the widget extension
/// expose it through the `FeedBarLogSubsystem` Info.plist key, so Console.app can filter on a
/// single subsystem. Falls back to the current bundle id (or "FeedKit" under `swift test`).
public enum Log {
    public static let subsystem: String =
        Bundle.main.object(forInfoDictionaryKey: "FeedBarLogSubsystem") as? String
        ?? Bundle.main.bundleIdentifier
        ?? "FeedKit"

    public static let fetch = Logger(subsystem: subsystem, category: "fetch")
    public static let parse = Logger(subsystem: subsystem, category: "parse")
    public static let store = Logger(subsystem: subsystem, category: "store")
    public static let widget = Logger(subsystem: subsystem, category: "widget")
    public static let app = Logger(subsystem: subsystem, category: "app")
}
