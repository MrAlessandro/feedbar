import AppKit
import FeedKit
import Network
import os

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()
    private var wakeObserver: (any NSObjectProtocol)?
    private var pathMonitor: NWPathMonitor?

    func applicationDidFinishLaunching(_ notification: Notification) {
        model.start()
        observeWake()
        observeNetwork()
    }

    func applicationWillTerminate(_ notification: Notification) {
        pathMonitor?.cancel()
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        model.stop()
    }

    /// `feedbar://open?item=<id>` and `feedbar://app`, sent by the widgets.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            guard let link = DeepLink(url: url) else {
                Log.app.error("Ignoring unsupported URL \(url.absoluteString, privacy: .public)")
                continue
            }
            Log.app.info("Handling \(url.absoluteString, privacy: .public)")
            switch link {
            case .openItem(let id):
                Task { await model.openItem(id: id) }
            case .app:
                model.showUI()
            }
        }
    }

    private func observeWake() {
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.model.refreshSoon(reason: "wake") }
        }
    }

    /// Tracks connectivity, and refreshes due feeds when it comes back (unsatisfied → satisfied).
    private func observeNetwork() {
        let monitor = NWPathMonitor()
        let previousStatus = OSAllocatedUnfairLock<NWPath.Status?>(initialState: nil)
        monitor.pathUpdateHandler = { [weak self] path in
            let previous = previousStatus.withLock { status in
                defer { status = path.status }
                return status
            }
            let isAvailable = path.status == .satisfied
            let cameBack = isAvailable && previous != nil && previous != .satisfied
            Task { @MainActor in
                guard let model = self?.model else { return }
                model.isNetworkAvailable = isAvailable
                if cameBack { model.refreshSoon(reason: "network available") }
            }
        }
        monitor.start(queue: DispatchQueue(label: "FeedBar.network", qos: .utility))
        pathMonitor = monitor
    }
}
