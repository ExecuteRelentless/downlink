import Foundation

/// How a destination reads in Settings, the picker and the inspector.
public enum DestinationText {
    /// "Movies on “Elements”", "“Google Drive”", or for the home disk "Downloads/Downlink".
    public static func label(_ info: DestinationInfo) -> String {
        if info.kind == .internal { return info.subpath.isEmpty ? info.path : info.subpath }
        guard let folder = info.subpath.split(separator: "/").last else { return quoted(info.driveName) }
        return "\(folder) on \(quoted(info.driveName))"
    }

    /// "Elements ▸ Movies", relative to the drive, for the inspector's Where.
    public static func whereLine(_ info: DestinationInfo) -> String {
        let parts = info.subpath.split(separator: "/").map(String.init)
        return ([info.driveName] + parts).joined(separator: " ▸ ")
    }

    /// "412 GB free", or nil when the volume doesn't say.
    public static func free(_ info: DestinationInfo) -> String? {
        info.facts.freeBytes.map { "\(Format.size($0)) free" }
    }

    /// The SF Symbol for the kind of drive.
    public static func symbol(_ kind: DestinationKind) -> String {
        switch kind {
        case .internal: "internaldrive"
        case .external: "externaldrive"
        case .network: "network"
        case .iCloud: "icloud"
        case .online: "cloud"
        }
    }

    /// A caption under the picker: online note, then a speed hint, else free space.
    public static func caption(_ info: DestinationInfo) -> String? {
        if info.isOnlineRoot { return "Choose a folder inside one of your online drives." }
        if info.isStaged { return onlineNote(info) }
        let hint: String? = switch (info.kind, info.facts.typeName) {
        case (.network, _): "Network drives are slower for downloads."
        case (_, "msdos"), (_, "exfat"): "This drive may pause at the start of large files while it reserves space."
        default: nil
        }
        return [free(info), hint].compactMap { $0 }.joined(separator: " · ").nilIfEmpty
    }

    public static func onlineNote(_ info: DestinationInfo) -> String {
        "Downloads are kept on this Mac until they finish, then moved to \(info.driveName). They aren't shared afterwards."
    }

    /// The Finder name of the drive a path under /Volumes was on ("Elements"), for a drive
    /// that isn't there to ask.
    public static func driveName(ofPath path: String) -> String? {
        guard let rest = DestinationClassifier.below(path, "/Volumes"), let name = rest.first else { return nil }
        return name
    }

    /// "/Volumes/Elements" for a path on that drive.
    public static func mountPath(ofPath path: String) -> String? {
        driveName(ofPath: path).map { "/Volumes/\($0)" }
    }

    /// Settings' caption, and the launch notice, when the default folder's drive is away.
    public static func defaultNotConnected(_ dir: URL, fallback: URL, home: URL) -> String {
        let drive = driveName(ofPath: dir.path).map(quoted) ?? "The downloads folder's drive"
        return "\(drive) isn't connected. New downloads go to \(homeRelative(fallback.path, home: home)) until it's back."
    }

    /// Settings' caption under the downloads folder.
    public static func settingsCaption(_ info: DestinationInfo?, connected: Bool, dir: URL, fallback: URL, home: URL) -> String {
        if !connected { return defaultNotConnected(dir, fallback: fallback, home: home) }
        if let info, info.isStaged { return onlineNote(info) }
        return "New downloads go here unless you pick another place. Items already in your list stay where they are."
    }

    /// The home-relative form of a path ("Downloads/Downlink"), or the path itself.
    public static func homeRelative(_ path: String, home: URL) -> String {
        DestinationClassifier.below(path, home.standardizedFileURL.path).map { $0.joined(separator: "/") }.flatMap(\.nilIfEmpty) ?? path
    }

    public static func quoted(_ name: String) -> String { "\u{201C}\(name)\u{201D}" }

    /// After "Pause Downloads on <drive>": what was paused, or what is still finishing and must
    /// be left to finish before the drive is ejected.
    private static func downloads(_ n: Int) -> String { n == 1 ? "1 download" : "\(n) downloads" }

    public static func ejectNotice(paused: Int, finishing: Int, moving: Int = 0, stoppedSharing: Bool, drive: String) -> String {
        let on = "on \(quoted(drive))"
        var parts: [String] = []
        if paused > 0 { parts.append("Paused \(downloads(paused)) \(on).") } else if stoppedSharing { parts.append("Stopped sharing \(on).") }
        if finishing > 0 {
            let place = parts.isEmpty ? on : "there"
            parts.append(finishing == 1 ? "1 download \(place) is finishing." : "\(finishing) downloads \(place) are finishing.")
        }
        if moving > 0 {
            parts.append(moving == 1 ? "A file is still moving to \(quoted(drive))." : "\(moving) files are still moving to \(quoted(drive)).")
        }
        if finishing + moving > 0 {
            let wait = finishing + moving > 1 ? "Eject it once they're done." : moving == 1 ? "Eject it once that shows In \(quoted(drive))." : "Eject it once that shows Finished."
            return (parts + [wait]).joined(separator: " ")
        }
        return (parts.isEmpty ? ["Nothing to pause \(on)."] : parts).joined(separator: " ") + " You can eject it now."
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
