import SwiftUI
import DownlinkKit

extension AppModel {
    /// The app's one model. Created on first use on the main thread.
    @MainActor static let shared = AppModel(environment: .live(bundleID: Bundle.main.bundleIdentifier, bundleURL: Bundle.main.bundleURL))
}

// Why not the type-keyed `@Environment(<ObservableType>.self)` lookup: it traps ("No
// Observable object of type AppModel found") in any separately hosted view graph that missed
// `.environment(model)`, and AppKit builds such graphs on its own schedule (Table cells,
// toolbar items, popovers, menus) when an accessibility client walks the window. There is
// exactly one AppModel and one main window per process, so these entries default to the
// shared instances: a host that misses the injection still gets the right object. The scene
// roots inject them anyway. SwiftUI reads the environment on the main thread, which is what
// `assumeIsolated` asserts.
extension EnvironmentValues {
    var appModel: AppModel {
        get { self[AppModelKey.self] }
        set { self[AppModelKey.self] = newValue }
    }

    var windowState: MainWindowState {
        get { self[WindowStateKey.self] }
        set { self[WindowStateKey.self] = newValue }
    }
}

// Written out rather than with `@Entry`, whose check warns about class-typed defaults; these
// return the same long-lived instance every time, never a new one.
private struct AppModelKey: EnvironmentKey {
    static var defaultValue: AppModel { MainActor.assumeIsolated { AppModel.shared } }
}

private struct WindowStateKey: EnvironmentKey {
    static var defaultValue: MainWindowState { MainActor.assumeIsolated { MainWindowState.shared } }
}
