import Foundation

/// Where the app is running from, before the engine starts. The app never moves itself or
/// writes into its bundle, so running from either bad place still works; the alert says so.
public enum InstallLocation: Equatable, Sendable {
    /// macOS copied the quarantined app to a random read-only path (App Translocation).
    case translocated
    /// Straight from the mounted DMG.
    case diskImage
    case fine

    /// What to do about a bad place, in the words of the launch alert and the update refusal.
    public var advice: String? {
        switch self {
        case .diskImage:
            "\(AppInfo.name) is running from its disk image. Quit, drag \(AppInfo.name) onto the Applications folder in the disk image window, then open it from Applications."
        case .translocated:
            "macOS is running a temporary copy of \(AppInfo.name) because it was opened from where it was downloaded. Quit, drag \(AppInfo.name) into your Applications folder in Finder, then open it from there."
        case .fine:
            nil
        }
    }

    public static func classify(bundlePath: String, volumeReadOnly: Bool) -> InstallLocation {
        if bundlePath.contains("/AppTranslocation/") { return .translocated }
        if volumeReadOnly && bundlePath.hasPrefix("/Volumes/") { return .diskImage }
        return .fine
    }
}
