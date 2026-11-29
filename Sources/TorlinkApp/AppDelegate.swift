import AppKit
import TorlinkKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel(environment: .live(bundleID: Bundle.main.bundleIdentifier))

    /// Closing the window quits: no hidden seeding with nothing on screen.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Poll slower while no window can be seen (minimised, hidden, covered).
        NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.model.windowVisible = NSApp.windows.contains { $0.isVisible && $0.occlusionState.contains(.visible) }
            }
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Task {
            await model.shutdown()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
