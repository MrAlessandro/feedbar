import Foundation
import FeedKit

/// Periodically asks the app to refresh feeds that are due, using `NSBackgroundActivityScheduler`
/// so the system can coalesce the work with other activity and defer it under load.
///
/// The activity runs every `checkInterval` (5 minutes ± 20%), not every refresh interval: the
/// system fires repeating activities anywhere within the tolerance window around the nominal
/// date, so an activity scheduled at exactly the refresh interval would often run moments before
/// feeds become due, skip them, and stretch the real polling interval to ~1.5×. Each feed's own
/// `nextFetchAt` (never sooner than the configured refresh interval) decides what gets fetched.
@MainActor
final class RefreshScheduler {
    static let checkInterval: TimeInterval = 5 * 60

    private let activity: NSBackgroundActivityScheduler
    private let action: @MainActor @Sendable () async -> Void

    init(action: @escaping @MainActor @Sendable () async -> Void) {
        self.action = action
        activity = NSBackgroundActivityScheduler(identifier: "\(Log.subsystem).refresh")
        activity.repeats = true
        activity.interval = Self.checkInterval
        activity.tolerance = Self.checkInterval * 0.2
        activity.qualityOfService = .utility
    }

    func start() {
        let action = self.action
        activity.schedule { completion in
            Task { @MainActor in
                await action()
                completion(.finished)
            }
        }
    }

    func stop() {
        activity.invalidate()
    }
}
