import AppKit
import FeedKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            Log.app.info("Received URL \(url.absoluteString, privacy: .public)")
        }
    }
}
