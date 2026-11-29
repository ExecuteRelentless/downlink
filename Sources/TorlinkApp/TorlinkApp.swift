import SwiftUI
import TorlinkKit

@main
struct TorlinkApp: App {
    @State private var model = AppModel(environment: .live(bundleID: Bundle.main.bundleIdentifier))

    var body: some Scene {
        Window(AppInfo.name, id: "main") {
            RootView()
                .environment(model)
                .frame(minWidth: 860, minHeight: 560)
                .tint(.torlink)
                .task { await model.locateTools() }
        }
        .windowToolbarStyle(.unified)
    }
}
