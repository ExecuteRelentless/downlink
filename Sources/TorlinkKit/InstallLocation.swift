import Foundation

/// Where the app is running from, before the engine starts. The app never moves itself or
/// writes into its bundle, so running from either bad place still works; the alert says so.
public enum InstallLocation: Equatable, Sendable {
    /// macOS copied the quarantined app to a random read-only path (App Translocation).
    case translocated
    /// Straight from the mounted DMG.
    case diskImage
    case fine

    public static func classify(bundlePath: String, volumeReadOnly: Bool) -> InstallLocation {
        if bundlePath.contains("/AppTranslocation/") { return .translocated }
        if volumeReadOnly && bundlePath.hasPrefix("/Volumes/") { return .diskImage }
        return .fine
    }
}
