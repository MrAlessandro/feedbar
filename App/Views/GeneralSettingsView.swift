import FeedKit
import ServiceManagement
import SwiftUI

struct GeneralSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Form {
            Picker("Refresh feeds every", selection: $model.refreshIntervalMinutes) {
                ForEach(WidgetState.allowedRefreshIntervals, id: \.self) { minutes in
                    Text("\(minutes) minutes").tag(minutes)
                }
            }

            Section {
                Toggle("Launch at login", isOn: Binding(
                    get: { [.enabled, .requiresApproval].contains(model.launchAtLoginStatus) },
                    set: { model.setLaunchAtLogin($0) }
                ))
                if model.launchAtLoginStatus == .requiresApproval {
                    HStack {
                        Text("Allow FeedBar in Login Items to finish.")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Open Login Items…") {
                            SMAppService.openSystemSettingsLoginItems()
                        }
                    }
                }
                if let error = model.launchAtLoginError {
                    Text(error)
                        .foregroundStyle(.red)
                }
            }

            Section {
                Toggle("Mark articles as read when opened", isOn: $model.markReadOnOpen)
                Toggle("Show unread count in the menu bar", isOn: $model.showUnreadCount)
            }
        }
        .formStyle(.grouped)
        .onAppear {
            model.updateLaunchAtLoginStatus()
        }
    }
}
