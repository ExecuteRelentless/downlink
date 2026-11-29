import Foundation

/// A question or refusal about a destination, shown by the app as an alert. The model waits
/// for `AppModel.answer(_:)`.
public struct DriveAlert: Identifiable, Equatable, Sendable {
    public let id: UUID
    public var title: String
    public var message: String
    /// The first is the default button.
    public var buttons: [DriveAlertButton]

    public init(title: String, message: String = "", buttons: [DriveAlertButton]) {
        (self.id, self.title, self.message, self.buttons) = (UUID(), title, message, buttons)
    }
}

public enum DriveAlertButton: String, Sendable, CaseIterable {
    case ok = "OK"
    case downloadAnyway = "Download Anyway"
    case resumeAnyway = "Resume Anyway"
    case elsewhere = "Download Somewhere Else…"
    case openPrivacy = "Open Privacy Settings"
    case cancel = "Cancel"
}

public enum DrivePrompts {
    public static let privacySettingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders")!

    public static func blocked(appName: String) -> String {
        "macOS is blocking \(appName) from this folder. Allow it in System Settings > Privacy & Security > Files and Folders."
    }

    public static func blockedAlert(appName: String) -> DriveAlert {
        DriveAlert(title: "macOS is blocking \(appName) from this folder.",
                   message: "Allow it in System Settings > Privacy & Security > Files and Folders.", buttons: [.openPrivacy, .cancel])
    }
}
