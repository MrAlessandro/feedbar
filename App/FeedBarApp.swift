import SwiftUI

@main
struct FeedBarApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra("FeedBar", systemImage: "dot.radiowaves.up.forward") {
            VStack(spacing: 12) {
                Text("FeedBar")
                    .font(.headline)
                Text(AppGroup.containerURL == nil ? "App Group unavailable" : "App Group ready")
                    .foregroundStyle(.secondary)
                Button("Quit FeedBar") { NSApp.terminate(nil) }
            }
            .frame(width: 360, height: 520)
        }
        .menuBarExtraStyle(.window)

        Settings {
            Text("Settings")
                .frame(width: 400, height: 200)
        }
    }
}
