import Foundation

/// How a destination reads in Settings, the picker and the inspector.
public enum DestinationText {
    /// "Movies on “Elements”", "“Google Drive”", or for the home disk "Downloads/torlink".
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

    /// The home-relative form of a path ("Downloads/torlink"), or the path itself.
    public static func homeRelative(_ path: String, home: URL) -> String {
        DestinationClassifier.below(path, home.standardizedFileURL.path).map { $0.joined(separator: "/") }.flatMap(\.nilIfEmpty) ?? path
    }

    public static func quoted(_ name: String) -> String { "\u{201C}\(name)\u{201D}" }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

extension Format {
    /// "412 GB", "12.4 GB", "800 MB": one decimal under 100, for space and size sentences.
    public static func size(_ value: Int64) -> String {
        guard value > 0 else { return "0 bytes" }
        let units = ["bytes", "KB", "MB", "GB", "TB"]
        var n = Double(value), i = 0
        while n >= 1024 && i < units.count - 1 { n /= 1024; i += 1 }
        if i == 0 { return "\(value) bytes" }
        let text = n < 100 ? String(format: "%.1f", n) : String(format: "%.0f", n)
        return (text.hasSuffix(".0") ? String(text.dropLast(2)) : text) + " " + units[i]
    }
}
