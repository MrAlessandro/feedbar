import Foundation

/// Small PNG icons of the feeds' sites, kept in a `Favicons` folder next to the store, so the
/// widget can read them synchronously while it builds its timeline.
///
/// Only the app writes here; the widget only reads. Modification dates record when an icon was
/// last checked.
public struct FaviconStore: Sendable {
    /// A site's icon is checked again after this long.
    public static let refreshAge: TimeInterval = 7 * 24 * 60 * 60
    /// A site without a usable icon is asked again after this long.
    public static let retryAge: TimeInterval = 24 * 60 * 60

    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    /// The icons that go with `store`.
    public init(nextTo store: FeedStore) {
        self.init(directory: store.fileURL.deletingLastPathComponent().appending(path: "Favicons", directoryHint: .isDirectory))
    }

    public func iconData(for feedID: Feed.ID) -> Data? {
        try? Data(contentsOf: iconURL(for: feedID))
    }

    /// Saves `png` as the feed's icon. Returns whether it differs from the previous one.
    @discardableResult
    public func save(_ png: Data, for feedID: Feed.ID, now: Date = Date()) throws -> Bool {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let changed = iconData(for: feedID) != png
        let url = iconURL(for: feedID)
        try png.write(to: url, options: .atomic)
        setModificationDate(now, of: url)
        try? FileManager.default.removeItem(at: missingMarkerURL(for: feedID))
        return changed
    }

    /// Records a check that found no usable icon. An existing icon is kept and checked again after
    /// `refreshAge`; a site that never had one is asked again after `retryAge`.
    public func markChecked(_ feedID: Feed.ID, now: Date = Date()) {
        let icon = iconURL(for: feedID)
        if FileManager.default.fileExists(atPath: icon.path(percentEncoded: false)) {
            setModificationDate(now, of: icon)
            return
        }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let marker = missingMarkerURL(for: feedID)
        try? Data().write(to: marker, options: .atomic)
        setModificationDate(now, of: marker)
    }

    public func needsUpdate(_ feedID: Feed.ID, now: Date = Date()) -> Bool {
        if let checked = modificationDate(of: iconURL(for: feedID)) {
            return now.timeIntervalSince(checked) >= Self.refreshAge
        }
        if let attempted = modificationDate(of: missingMarkerURL(for: feedID)) {
            return now.timeIntervalSince(attempted) >= Self.retryAge
        }
        return true
    }

    public func removeIcon(for feedID: Feed.ID) {
        try? FileManager.default.removeItem(at: iconURL(for: feedID))
        try? FileManager.default.removeItem(at: missingMarkerURL(for: feedID))
    }

    func iconURL(for feedID: Feed.ID) -> URL {
        directory.appending(path: "\(feedID.uuidString).png", directoryHint: .notDirectory)
    }

    private func missingMarkerURL(for feedID: Feed.ID) -> URL {
        directory.appending(path: "\(feedID.uuidString).missing", directoryHint: .notDirectory)
    }

    private func modificationDate(of url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false)))?[.modificationDate] as? Date
    }

    private func setModificationDate(_ date: Date, of url: URL) {
        try? FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path(percentEncoded: false))
    }
}
