import SwiftUI
import TorlinkKit

@main
struct TorlinkApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window(AppInfo.name, id: "main") {
            RootView()
                .environment(delegate.model)
                .modifier(ReopenHook(delegate: delegate))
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

/// Hands the delegate a way to reopen the main window, used when a quit is cancelled.
private struct ReopenHook: ViewModifier {
    let delegate: AppDelegate
    @Environment(\.openWindow) private var openWindow

    func body(content: Content) -> some View {
        content.onAppear { [openWindow] in delegate.reopenWindow = { openWindow(id: "main") } }
    }
}
