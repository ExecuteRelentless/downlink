import Foundation

/// What macOS says about the volume a folder is on. Every value is optional: network and
/// File Provider volumes leave many of them out, and a missing value counts as "internal".
public struct VolumeFacts: Equatable, Sendable {
    /// The folder with symlinks resolved (a `~/Dropbox` link lands in CloudStorage).
    public var resolvedPath: String
    /// Finder's name for the volume.
    public var volumeName: String?
    public var mountPath: String?
    public var uuid: String?
    public var remountURL: String?
    public var isInternal: Bool?
    public var isRemovable: Bool?
    public var isEjectable: Bool?
    public var isLocal: Bool?
    public var isReadOnly: Bool?
    /// "apfs", "hfs", "msdos", "exfat", "ntfs", "smbfs", ...
    public var typeName: String?
    public var availableForImportantUsage: Int64?
    public var available: Int64?
    public var maxFileSize: Int64?
    public var isUbiquitous: Bool?

    public init(
        resolvedPath: String, volumeName: String? = nil, mountPath: String? = nil, uuid: String? = nil,
        remountURL: String? = nil, isInternal: Bool? = nil, isRemovable: Bool? = nil, isEjectable: Bool? = nil,
        isLocal: Bool? = nil, isReadOnly: Bool? = nil, typeName: String? = nil, availableForImportantUsage: Int64? = nil,
        available: Int64? = nil, maxFileSize: Int64? = nil, isUbiquitous: Bool? = nil
    ) {
        (self.resolvedPath, self.volumeName, self.mountPath, self.uuid, self.remountURL) = (resolvedPath, volumeName, mountPath, uuid, remountURL)
        (self.isInternal, self.isRemovable, self.isEjectable, self.isLocal, self.isReadOnly) = (isInternal, isRemovable, isEjectable, isLocal, isReadOnly)
        (self.typeName, self.availableForImportantUsage, self.available, self.maxFileSize, self.isUbiquitous) = (typeName, availableForImportantUsage, available, maxFileSize, isUbiquitous)
    }

    /// Free bytes: important-usage capacity when the volume reports one, else plain
    /// capacity, else unknown.
    public var freeBytes: Int64? {
        if let important = availableForImportantUsage, important > 0 { return important }
        return available
    }

    static let keys: Set<URLResourceKey> = [
        .volumeLocalizedNameKey, .volumeURLKey, .volumeUUIDStringKey, .volumeURLForRemountingKey,
        .volumeIsInternalKey, .volumeIsRemovableKey, .volumeIsEjectableKey, .volumeIsLocalKey,
        .volumeIsReadOnlyKey, .volumeTypeNameKey, .volumeAvailableCapacityForImportantUsageKey,
        .volumeAvailableCapacityKey, .volumeMaximumFileSizeKey, .isUbiquitousItemKey,
    ]

    /// Reads the nearest existing ancestor of `url` (a folder not made yet is on the volume
    /// of its parent). Touches nothing; can block on a hung network mount, so call it off
    /// the main actor.
    public static func read(_ url: URL) -> VolumeFacts {
        var existing = url.standardizedFileURL
        var rest: [String] = []
        while !FileManager.default.fileExists(atPath: existing.path), existing.path != "/" {
            rest.insert(existing.lastPathComponent, at: 0)
            existing = existing.deletingLastPathComponent()
        }
        let resolved = rest.reduce(existing.resolvingSymlinksInPath()) { $0.appendingPathComponent($1) }
        guard let v = try? existing.resourceValues(forKeys: keys) else {
            return VolumeFacts(resolvedPath: resolved.path)
        }
        return VolumeFacts(
            resolvedPath: resolved.path, volumeName: v.volumeLocalizedName, mountPath: v.volume?.path,
            uuid: v.volumeUUIDString, remountURL: v.volumeURLForRemounting?.absoluteString,
            isInternal: v.volumeIsInternal, isRemovable: v.volumeIsRemovable, isEjectable: v.volumeIsEjectable,
            isLocal: v.volumeIsLocal, isReadOnly: v.volumeIsReadOnly, typeName: v.volumeTypeName,
            availableForImportantUsage: v.volumeAvailableCapacityForImportantUsage,
            available: v.volumeAvailableCapacity.map(Int64.init), maxFileSize: v.volumeMaximumFileSize.map(Int64.init),
            isUbiquitous: v.isUbiquitousItem)
    }
}

extension VolumeFacts {
    /// exFAT, FAT and HFS+ can't keep sparse files: out-of-order writes make the drive
    /// zero-fill, and a skipped file's stub can take its full size.
    public var cannotHoldHoles: Bool { ["exfat", "msdos", "hfs"].contains(typeName?.lowercased() ?? "") }
}
