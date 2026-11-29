import SwiftUI
import TorlinkKit

@main
struct TorlinkApp: App {
    var body: some Scene {
        Window(AppInfo.name, id: "main") {
            Text(AppInfo.name)
                .frame(minWidth: 860, minHeight: 560)
        }
    }
}
