import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        TabView(selection: $model.settingsTab) {
            FeedsSettingsView()
                .tabItem { Label("Feeds", systemImage: "list.bullet") }
                .tag(SettingsTab.feeds)
            GeneralSettingsView()
                .tabItem { Label("General", systemImage: "gearshape") }
                .tag(SettingsTab.general)
        }
        .frame(width: 560, height: 440)
    }
}
