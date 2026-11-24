import AppKit
import SwiftUI

/// The status item: an icon, optionally followed by the unread count.
///
/// Being the only view that is always alive, it also opens Settings when the model asks
/// (`feedbar://app`, first launch).
struct MenuBarLabel: View {
    let model: AppModel
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        label
            // `initial: true` also catches a request made before the label first rendered (a
            // `feedbar://app` URL that launched the app).
            .onChange(of: model.isSettingsRequested, initial: true) {
                guard model.isSettingsRequested else { return }
                model.isSettingsRequested = false
                NSApp.activate()
                openSettings()
            }
    }

    @ViewBuilder
    private var label: some View {
        if model.showUnreadCount, model.unreadCount > 0 {
            HStack(spacing: 3) {
                Image(systemName: "dot.radiowaves.up.forward")
                Text(model.unreadCount > 999 ? "999+" : "\(model.unreadCount)")
            }
            .accessibilityLabel("FeedBar, \(model.unreadCount) unread")
        } else {
            Image(systemName: "dot.radiowaves.up.forward")
                .accessibilityLabel("FeedBar")
        }
    }
}
