import Foundation

/// One finding about adding a torrent to a destination. Refusals stop the add; the others
/// ask first ("Download Anyway").
public enum CheckResult: Equatable, Sendable {
    case readOnly(drive: String, ntfs: Bool)
    /// `free` is what is left once other downloads on the drive are counted.
    case noSpace(drive: String, need: Int64, free: Int64)
    case fileTooLarge(drive: String, name: String?, size: Int64, limit: Int64, fat32: Bool)
    case reservedNames(drive: String)
    case spaceUnknown(drive: String)

    public var isRefusal: Bool {
        switch self {
        case .readOnly, .noSpace, .fileTooLarge: true
        case .reservedNames, .spaceUnknown: false
        }
    }

    /// The hold a download gets when this turns up after its metadata arrives.
    public var hold: Hold? {
        switch self {
        case .noSpace(_, let need, let free): .noSpace(need: need, free: free)
        case .fileTooLarge(_, let name, let size, let limit, _): .fileTooLarge(name: name, size: size, limit: limit)
        default: nil
        }
    }

    public var alert: DriveAlert {
        let q = DestinationText.quoted
        return switch self {
        case .readOnly(let drive, let ntfs):
            DriveAlert(title: "\(q(drive)) is read-only.", message: ntfs ? "Macs can't write to Windows NTFS drives." : "", buttons: [.ok])
        case .noSpace(let drive, let need, let free):
            DriveAlert(title: "Not enough space on \(q(drive)).",
                       message: "This download needs \(Format.size(need)) and \(Format.size(free)) is free.", buttons: [.ok])
        case .fileTooLarge(let drive, _, _, let limit, let fat32):
            DriveAlert(title: "\(q(drive)) can't hold files larger than \(Format.size(limit + 1)).",
                       message: fat32 ? "It's formatted as MS-DOS (FAT32). Choose another drive, or reformat it as ExFAT in Disk Utility." : "Choose another drive.",
                       buttons: [.ok])
        case .reservedNames(let drive):
            DriveAlert(title: "Some file names may not work on \(q(drive)).",
                       message: "They contain characters like : or ?, which this drive's format can't store.", buttons: [.downloadAnyway, .cancel])
        case .spaceUnknown(let drive):
            DriveAlert(title: "Couldn't tell how much space is free on \(q(drive)).", buttons: [.downloadAnyway, .cancel])
        }
    }
}

public enum DestinationChecks {
    /// Kept free on every drive.
    public static let headroom: Int64 = 200 * 1024 * 1024
    /// FAT32's largest file when the volume doesn't report a maximum.
    public static let fat32Limit: Int64 = 4 * 1024 * 1024 * 1024 - 1

    /// Before `/add`. `reserved` is what other active downloads on the drive still need;
    /// `staging` is the staging folder's drive for an online destination.
    public static func preAdd(_ info: DestinationInfo, facts: TorrentFacts, reserved: Int64 = 0,
                              staging: DestinationInfo? = nil) -> [CheckResult] {
        if info.facts.isReadOnly == true { return [.readOnly(drive: info.driveName, ntfs: info.facts.typeName == "ntfs")] }
        var results: [CheckResult] = []
        var drives = [info]
        if let staging, staging.volume.key != info.volume.key { drives.append(staging) }
        if let total = facts.totalBytes {
            for drive in drives {
                guard let free = drive.facts.freeBytes else { results.append(.spaceUnknown(drive: drive.driveName)); continue }
                let left = max(0, free - reserved)
                if total > left - headroom { results.append(.noSpace(drive: drive.driveName, need: total, free: left)) }
            }
        }
        let type = info.facts.typeName
        if let limit = info.facts.maxFileSize ?? (type == "msdos" ? fat32Limit : nil),
           let largest = facts.files.max(by: { $0.length < $1.length }), largest.length > limit {
            results.append(.fileTooLarge(drive: info.driveName, name: largest.path, size: largest.length, limit: limit,
                                         fat32: type == "msdos"))
        }
        if type == "msdos" || type == "exfat" {
            let names = [facts.name ?? ""] + facts.files.map(\.path)
            if names.contains(where: { $0.contains(where: reserved(_:)) }) { results.append(.reservedNames(drive: info.driveName)) }
        }
        return results
    }

    /// Once the engine has the metadata: the findings that pause the item with a hold.
    public static func postMetadata(_ info: DestinationInfo, facts: TorrentFacts, reserved: Int64 = 0,
                                    staging: DestinationInfo? = nil) -> [CheckResult] {
        preAdd(info, facts: facts, reserved: reserved, staging: staging).filter { $0.hold != nil }
    }

    /// Characters FAT and exFAT can't store (the path separator aside).
    static func reserved(_ c: Character) -> Bool { "<>:\"\\|?*".contains(c) }
}

/// Node's error text from the engine, as the row says it.
public enum EngineErrorText {
    public static func plain(_ error: String, kind: DestinationKind, appName: String = AppInfo.name) -> String {
        func has(_ code: String) -> Bool {
            error.range(of: "\\b\(code)\\b", options: .regularExpression) != nil
        }
        if has("ENOSPC") { return "The drive is full" }
        if has("EFBIG") { return "A file is too large for this drive" }
        if has("EROFS") { return "The drive is read-only" }
        if has("EPERM") || has("EACCES") { return DrivePrompts.blocked(appName: appName) }
        if kind != .internal, has("ENOENT") || has("EIO") || has("ENXIO") { return "The drive stopped responding" }
        return error
    }
}
