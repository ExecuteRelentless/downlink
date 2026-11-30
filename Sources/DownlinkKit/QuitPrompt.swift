import Foundation

/// The question before a quit or a restart, shared by the quit alert and Restart to Update.
public struct QuitPrompt: Equatable, Sendable {
    public var title: String
    public var message: String
    public var confirm: String

    public init(title: String, message: String, confirm: String) {
        self.title = title
        self.message = message
        self.confirm = confirm
    }

    /// nil when nothing is downloading: quit without asking.
    public static func quit(activeDownloads: Int) -> QuitPrompt? {
        activeDownloads > 0 ? QuitPrompt(title: "Quit Downlink?",
                                         message: "Downloads pause and pick up next time. Sharing stops while Downlink is closed.",
                                         confirm: "Quit") : nil
    }

    public static func restart(activeDownloads: Int) -> QuitPrompt? {
        activeDownloads > 0 ? QuitPrompt(title: "Restart Downlink to update?",
                                         message: "Downloads pause and pick up when Downlink reopens.",
                                         confirm: "Restart") : nil
    }
}
