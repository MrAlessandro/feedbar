import Foundation

/// The JSON store shared by the app and the widget extension.
///
/// Both processes write (the widget marks items read and refreshes from its intents), so every
/// mutation is a read-modify-write inside a single coordinated write, and reads are coordinated
/// too. `NSFileCoordinator` serializes access across processes and across threads of one process.
/// All methods block while waiting for other writers; call them off the main thread when possible.
public struct FeedStore: Sendable {
    public static let fileName = "feedbar-store.json"

    public let fileURL: URL

    public init(directory: URL) {
        fileURL = directory.appending(path: Self.fileName, directoryHint: .notDirectory)
    }

    public enum StoreError: Error, LocalizedError {
        case appGroupUnavailable(String)

        public var errorDescription: String? {
            switch self {
            case .appGroupUnavailable(let identifier):
                "The App Group container \(identifier) isn't available. Check signing and entitlements."
            }
        }
    }

    /// The store in the App Group container.
    ///
    /// Throws when the container can't be used. `containerURL(forSecurityApplicationGroupIdentifier:)`
    /// returns a path even when the process isn't entitled to it (e.g. unsigned builds), so the
    /// directory must also exist or be creatable.
    public init(appGroupIdentifier: String) throws {
        guard !appGroupIdentifier.isEmpty,
              let directory = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier) else {
            throw StoreError.appGroupUnavailable(appGroupIdentifier)
        }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            throw StoreError.appGroupUnavailable(appGroupIdentifier)
        }
        self.init(directory: directory)
    }

    /// The current snapshot (empty if nothing was saved yet).
    ///
    /// A file that can't be decoded is moved aside as `.corrupt-<timestamp>.json` and an empty
    /// snapshot is returned.
    public func load() throws -> StoreSnapshot {
        let result: Result<StoreSnapshot, any Error> = try coordinate(writing: false) { url in
            Result { try read(url) }
        }
        switch result {
        case .success(let snapshot):
            return snapshot
        case .failure(let error) where Self.isDecodingFailure(error):
            // Re-check under a write lock: another process may have replaced the file meanwhile.
            return try mutate { _ in }
        case .failure(let error):
            throw error
        }
    }

    /// Applies `body` to the latest snapshot and saves the result atomically.
    ///
    /// The file is only rewritten when `body` changed something. If `body` throws, nothing is saved.
    @discardableResult
    public func mutate(_ body: (inout StoreSnapshot) throws -> Void) throws -> StoreSnapshot {
        let result: Result<StoreSnapshot, any Error> = try coordinate(writing: true) { url in
            Result {
                let original: StoreSnapshot
                do {
                    original = try read(url)
                } catch where Self.isDecodingFailure(error) {
                    try moveCorruptFileAside(url, error: error)
                    original = .empty
                }
                var snapshot = original
                try body(&snapshot)
                guard snapshot != original else { return original }
                snapshot.updatedAt = Date()
                try write(snapshot, to: url)
                return snapshot
            }
        }
        return try result.get()
    }

    // MARK: - Private

    private func coordinate<T>(writing: Bool, _ accessor: (URL) -> T) throws -> T {
        var coordinationError: NSError?
        var value: T?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        if writing {
            coordinator.coordinate(writingItemAt: fileURL, options: [], error: &coordinationError) { value = accessor($0) }
        } else {
            coordinator.coordinate(readingItemAt: fileURL, options: [], error: &coordinationError) { value = accessor($0) }
        }
        if let coordinationError {
            Log.store.error("File coordination failed: \(coordinationError.localizedDescription, privacy: .public)")
            throw coordinationError
        }
        guard let value else { throw CocoaError(.fileReadUnknown) }
        return value
    }

    private func read(_ url: URL) throws -> StoreSnapshot {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch CocoaError.fileReadNoSuchFile {
            return .empty
        }
        return try Self.decoder.decode(StoreSnapshot.self, from: data)
    }

    private func write(_ snapshot: StoreSnapshot, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try Self.encoder.encode(snapshot)
        try data.write(to: url, options: .atomic)
    }

    private func moveCorruptFileAside(_ url: URL, error: any Error) throws {
        let stamp = Date().formatted(Date.VerbatimFormatStyle(
            format: "\(year: .defaultDigits)\(month: .twoDigits)\(day: .twoDigits)-\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))\(minute: .twoDigits)\(second: .twoDigits)",
            timeZone: .gmt,
            calendar: Calendar(identifier: .gregorian)
        ))
        let backup = url.deletingPathExtension().appendingPathExtension("corrupt-\(stamp).json")
        try? FileManager.default.removeItem(at: backup)
        try FileManager.default.moveItem(at: url, to: backup)
        Log.store.error("Store could not be decoded (\(String(describing: error), privacy: .public)); moved to \(backup.lastPathComponent, privacy: .public) and starting empty")
    }

    private static func isDecodingFailure(_ error: any Error) -> Bool {
        error is DecodingError || error is StoreSnapshot.UnsupportedSchemaVersion
    }

    // Dates use the default strategy (seconds since 2001 as a Double), which round-trips exactly.
    private static var encoder: JSONEncoder { JSONEncoder() }
    private static var decoder: JSONDecoder { JSONDecoder() }
}
