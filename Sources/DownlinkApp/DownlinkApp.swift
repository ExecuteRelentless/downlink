import SwiftUI
import DownlinkKit

@main
struct DownlinkApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    private let ui = MainWindowState.shared

    var body: some Scene {
        Window(AppInfo.name, id: "main") {
            RootView()
                .modifier(SceneRoot(model: delegate.model, ui: ui))
                .modifier(ReopenHook(delegate: delegate))
                .background(WindowAccessor { [delegate] in delegate.adoptMainWindow($0) })
                .frame(minWidth: 520, minHeight: 320)
                .task { if InstallCheck.proceed() { await delegate.model.locateTools() } }
        }
        .defaultSize(width: 640, height: 480)
        .windowToolbarStyle(.unified)
        .commands { TransferCommands(model: delegate.model, ui: ui) }

        Window("Find Torrents", id: "search") {
            SearchView()
                .modifier(SceneRoot(model: delegate.model, ui: ui))
                .frame(minWidth: 760, minHeight: 460)
        }
        .defaultSize(width: 860, height: 560)

        UtilityWindow("Transfer Inspector", id: "inspector") {
            InspectorView()
                .modifier(SceneRoot(model: delegate.model, ui: ui))
        }
        // The View menu's own Show/Hide Inspector item (⌥⌘I) toggles it instead.
        .commandsRemoved()
        .windowResizability(.contentSize)

        Settings {
            SettingsView()
                .modifier(SceneRoot(model: delegate.model, ui: ui))
        }

        MenuBarExtra {
            MenuBarMenu()
                .modifier(SceneRoot(model: delegate.model, ui: ui))
        } label: {
            MenuBarLabel()
                .modifier(SceneRoot(model: delegate.model, ui: ui))
        }
    }
}

/// What every scene's root injects. The environment entries already default to the same
/// shared objects (see Environment.swift); injecting keeps the dependency visible.
private struct SceneRoot: ViewModifier {
    let model: AppModel
    let ui: MainWindowState

    func body(content: Content) -> some View {
        content
            .environment(\.appModel, model)
            .environment(\.windowState, ui)
            .tint(.downlink)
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
