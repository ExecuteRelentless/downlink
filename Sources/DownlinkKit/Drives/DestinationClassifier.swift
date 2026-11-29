import Foundation

/// Where a destination folder lives, in the order the classifier tries them.
public enum DestinationKind: String, Codable, Sendable, CaseIterable {
    case `internal`, external, network, iCloud, online

    /// Online drives are downloaded on this Mac first, then moved.
    public var isOnline: Bool { self == .iCloud || self == .online }
}

/// Which volume an item is on, stable across mounts. `volumeIdentifier` is per session, so
/// it is never stored.
public struct VolumeIdentity: Codable, Equatable, Hashable, Sendable {
    public var uuid: String?
    public var remountURL: String?
    public var name: String
    /// Where it was mounted when last seen ("/Volumes/Elements").
    public var mountPath: String

    public init(uuid: String?, remountURL: String?, name: String, mountPath: String) {
        (self.uuid, self.remountURL, self.name, self.mountPath) = (uuid, remountURL, name, mountPath)
    }

    /// UUID, else the network share's remount URL, else the name.
    public var key: String { uuid ?? remountURL ?? name }
}

public struct DestinationInfo: Equatable, Sendable {
    /// The folder, symlinks resolved.
    public var path: String
    public var kind: DestinationKind
    /// Finder's name for the drive: "Elements", "Google Drive", "iCloud Drive", "Macintosh HD".
    public var driveName: String
    public var volume: VolumeIdentity
    /// The folder below the drive: below the mount, the online drive's own folder, or home.
    public var subpath: String
    /// `~/Library/CloudStorage` itself: no provider owns it, so nothing may go there.
    public var isOnlineRoot: Bool
    public var facts: VolumeFacts

    /// Downloaded on this Mac, then moved: online drives (a sync client would upload every
    /// partial write), and exFAT and FAT drives, which can't leave holes in a file, so torrent
    /// pieces written out of order make the drive zero-fill everything before them (owner's
    /// exFAT USB drive sat at "100%" with almost nothing written, 2026-11-29).
    public var isStaged: Bool { kind.isOnline || facts.cannotHoldHoles }

    public init(path: String, kind: DestinationKind, driveName: String, volume: VolumeIdentity, subpath: String,
                isOnlineRoot: Bool, facts: VolumeFacts) {
        (self.path, self.kind, self.driveName, self.volume) = (path, kind, driveName, volume)
        (self.subpath, self.isOnlineRoot, self.facts) = (subpath, isOnlineRoot, facts)
    }
}

public enum DestinationClassifier {
    /// Online (CloudStorage, iCloud), then network, then external, then internal.
    public static func classify(path: String, home: URL, facts: VolumeFacts) -> DestinationInfo {
        let resolved = facts.resolvedPath.isEmpty ? path : facts.resolvedPath
        let homePath = home.standardizedFileURL.path
        let volumeName = facts.volumeName ?? facts.mountPath.map { ($0 as NSString).lastPathComponent } ?? "Macintosh HD"
        let volume = VolumeIdentity(
            uuid: facts.uuid, remountURL: facts.remountURL,
            name: volumeName.isEmpty ? "Macintosh HD" : volumeName, mountPath: facts.mountPath ?? "/")
        func info(_ kind: DestinationKind, _ name: String, _ subpath: String, root: Bool = false) -> DestinationInfo {
            DestinationInfo(path: resolved, kind: kind, driveName: name, volume: volume, subpath: subpath,
                            isOnlineRoot: root, facts: facts)
        }

        if let rest = below(resolved, homePath + "/Library/CloudStorage") {
            guard let domain = rest.first else { return info(.online, "CloudStorage", "", root: true) }
            return info(.online, onlineName(domain), rest.dropFirst().joined(separator: "/"))
        }
        if let rest = below(resolved, homePath + "/Library/Mobile Documents") {
            return info(.iCloud, "iCloud Drive", rest.dropFirst().joined(separator: "/"))
        }
        if facts.isUbiquitous == true {
            return info(.iCloud, "iCloud Drive", below(resolved, homePath)?.joined(separator: "/") ?? resolved)
        }
        let underMount = facts.mountPath.flatMap { below(resolved, $0) }?.joined(separator: "/") ?? resolved
        if facts.isLocal == false { return info(.network, volume.name, underMount) }
        if facts.isInternal == false || facts.isRemovable == true || facts.isEjectable == true {
            return info(.external, volume.name, underMount)
        }
        return info(.internal, volume.name, below(resolved, homePath)?.joined(separator: "/") ?? underMount)
    }

    /// The provider's name from its CloudStorage folder ("GoogleDrive-me@x.com").
    static func onlineName(_ folder: String) -> String {
        switch folder.split(separator: "-", maxSplits: 1).first.map(String.init) {
        case "GoogleDrive": "Google Drive"
        case "OneDrive": "OneDrive"
        case "Dropbox": "Dropbox"
        case "Box": "Box"
        default: folder
        }
    }

    /// The components of `path` below `root`, or nil when it is not inside (or is) `root`.
    /// Matches on whole components, so "/Volumes/X 1" is not inside "/Volumes/X".
    static func below(_ path: String, _ root: String) -> [String]? {
        let root = root.hasSuffix("/") && root != "/" ? String(root.dropLast()) : root
        if path == root { return [] }
        let prefix = root == "/" ? "/" : root + "/"
        guard path.hasPrefix(prefix) else { return nil }
        return path.dropFirst(prefix.count).split(separator: "/").map(String.init)
    }
}
