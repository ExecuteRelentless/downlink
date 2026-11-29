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

    /// Set by the window so a cancelled quit can bring it back after the close.
    var reopenWindow: (() -> Void)?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if model.activeDownloadCount > 0 {
            let alert = NSAlert()
            alert.messageText = "Quit Torlink?"
            alert.informativeText = "Downloads pause and pick up next time. Sharing stops while Torlink is closed."
            alert.addButton(withTitle: "Quit")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else {
                if !NSApp.windows.contains(where: { $0.isVisible && $0.canBecomeMain }) { reopenWindow?() }
                return .terminateCancel
            }
        }
        Task {
            await model.shutdown()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
