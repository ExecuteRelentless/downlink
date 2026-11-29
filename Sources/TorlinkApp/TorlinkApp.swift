import SwiftUI
import TorlinkKit

@main
struct TorlinkApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window(AppInfo.name, id: "main") {
            RootView()
                .environment(delegate.model)
                .frame(minWidth: 860, minHeight: 560)
                .tint(.torlink)
                .task { await delegate.model.locateTools() }
        }
        .windowToolbarStyle(.unified)

        Settings {
            SettingsView()
                .environment(delegate.model)
                .tint(.torlink)
        }
    }
}
