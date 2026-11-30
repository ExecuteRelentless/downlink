import AppKit
import DownlinkKit

/// Before the engine starts: a copy running from the disk image, or one macOS translocated,
/// asks to be moved to Applications. The app never writes into its bundle, so Continue
/// Anyway works too; there is no self-move.
@MainActor
enum InstallCheck {
    private static var asked = false

    /// False when the person chose Quit.
    static func proceed(bundle: URL = Bundle.main.bundleURL) -> Bool {
        guard !asked else { return true }
        asked = true
        let readOnly = (try? bundle.resourceValues(forKeys: [.volumeIsReadOnlyKey]).volumeIsReadOnly) ?? false
        let location = InstallLocation.classify(bundlePath: bundle.path, volumeReadOnly: readOnly)
        guard let detail = location.advice else { return true }

        let alert = NSAlert()
        alert.messageText = "Move \(AppInfo.name) to your Applications folder"
        alert.informativeText = detail
        alert.addButton(withTitle: "Quit")
        alert.addButton(withTitle: "Continue Anyway")
        guard alert.runModal() == .alertSecondButtonReturn else {
            NSApp.terminate(nil)
            return false
        }
        return true
    }
}
