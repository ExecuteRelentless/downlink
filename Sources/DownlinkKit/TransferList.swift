import Foundation

/// Where a transfer is, as the main window shows it.
public enum TransferState: String, Sendable, Equatable, CaseIterable {
    case downloading, queued, paused, failed, seeding, finished, missing, unknown
}

/// Music-specific display & inspection metadata carried on a `TransferRow`.
public struct MusicRowMeta: Equatable, Sendable {
    public var artist: String
    public var primaryArtist: String
    public var album: String?
    public var trackNumber: Int?
    public var year: Int?
    public var format: MusicFormat
    public var stage: MusicStage
    public var outputPath: String?
    public var youtubeURL: String?
    public var youtubeTitle: String?
    public var coverArtURL: URL?
    public var destinationRoot: String

    public init(
        artist: String,
        primaryArtist: String,
        album: String? = nil,
        trackNumber: Int? = nil,
        year: Int? = nil,
        format: MusicFormat,
        stage: MusicStage,
        outputPath: String? = nil,
        youtubeURL: String? = nil,
        youtubeTitle: String? = nil,
        coverArtURL: URL? = nil,
        destinationRoot: String
    ) {
        self.artist = artist
        self.primaryArtist = primaryArtist
        self.album = album
        self.trackNumber = trackNumber
        self.year = year
        self.format = format
        self.stage = stage
        self.outputPath = outputPath
        self.youtubeURL = youtubeURL
        self.youtubeTitle = youtubeTitle
        self.coverArtURL = coverArtURL
        self.destinationRoot = destinationRoot
    }
}

public enum TransferKind: Equatable, Sendable {
    case torrent
    case music(MusicRowMeta)
}

/// One line of the main window: an in-progress download or a finished item, so a
/// download that completes keeps its id and place and only changes state.
public struct TransferRow: Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var state: TransferState
    /// Whole percent, 0...100.
    public var progress: Int
    public var totalBytes: Int64?
    /// Bytes per second.
    public var downSpeed: Double
    public var upSpeed: Double
    public var peers: Int
    public var eta: Double?
    /// Sent this serve session.
    public var uploaded: Int64
    public var error: String?
    public var magnet: String?
    public var dir: String?
    public var addedAt: Date?
    public var completedAt: Date?
    /// The drive it is on and what the app is doing about it (`PlacementDecorator`).
    public var placement: Placement?
    /// How much of a staged item has reached its drive while it moves (0...1), measured by the app.
    public var moveFraction: Double?
    /// The engine restarted under it and is re-checking the data already on disk.
    public var verifying = false
    /// The files picked; nil means every file, empty means none chosen yet.
    public var selectedFiles: [Int]?
    /// From the torrent's metadata once the app has read it: how many files, and all their bytes.
    public var fileCount: Int?
    public var allBytes: Int64?
    public var kind: TransferKind

    public init(
        id: String, name: String, state: TransferState, progress: Int = 0, totalBytes: Int64? = nil,
        downSpeed: Double = 0, upSpeed: Double = 0, peers: Int = 0, eta: Double? = nil, uploaded: Int64 = 0,
        error: String? = nil, magnet: String? = nil, dir: String? = nil, addedAt: Date? = nil, completedAt: Date? = nil,
        placement: Placement? = nil, kind: TransferKind = .torrent
    ) {
        (self.id, self.name, self.state, self.progress, self.totalBytes) = (id, name, state, progress, totalBytes)
        (self.downSpeed, self.upSpeed, self.peers, self.eta, self.uploaded) = (downSpeed, upSpeed, peers, eta, uploaded)
        (self.error, self.magnet, self.dir, self.addedAt, self.completedAt) = (error, magnet, dir, addedAt, completedAt)
        self.placement = placement
        self.kind = kind
    }

    public var music: MusicRowMeta? {
        if case .music(let meta) = kind { meta } else { nil }
    }

    public var isMusic: Bool { music != nil }

    public var fraction: Double { Double(progress) / 100 }

    /// Bytes per second either way. A paused row can carry the last speed serve saw, so it counts as still.
    public var movingRate: Double { state == .paused ? 0 : downSpeed + upSpeed }
}

public struct TransferTotals: Equatable, Sendable {
    /// Bytes per second.
    public var download: Double
    public var upload: Double

    public init(download: Double, upload: Double) {
        self.download = download
        self.upload = upload
    }

    public static let zero = TransferTotals(download: 0, upload: 0)
}

public enum TransferList {
    /// Queue order: downloads in engine order, then finished items in history order.
    /// `missing` holds finished ids whose files are no longer on disk.
    public static func unify(downloads: [DownloadRow], finished: [FinishedRow], missing: Set<String>) -> [TransferRow] {
        downloads.map(row) + finished.map { row($0, missing: missing.contains($0.id)) }
    }

    /// Paused rows can carry the last speed serve saw, so they are left out.
    public static func totals(_ rows: [TransferRow], uploadRate: Double) -> TransferTotals {
        TransferTotals(download: rows.filter { $0.state != .paused }.reduce(0) { $0 + $1.downSpeed }, upload: uploadRate)
    }

    private static func row(_ d: DownloadRow) -> TransferRow {
        let state: TransferState = switch d.status {
        case .downloading: .downloading
        case .queued: .queued
        case .paused: .paused
        case .failed: .failed
        case .completed: .finished
        case .unknown: .unknown
        }
        var row = TransferRow(
            id: d.id, name: d.name, state: state, progress: state == .finished ? 100 : d.progress,
            totalBytes: d.totalBytes, downSpeed: d.speed, peers: d.peers, eta: d.eta, error: d.error,
            magnet: d.magnet, dir: d.dir, addedAt: d.addedAt)
        row.selectedFiles = d.selectedFiles
        return row
    }

    private static func row(_ f: FinishedRow, missing: Bool) -> TransferRow {
        var row = TransferRow(
            id: f.id, name: f.name, state: missing ? .missing : .finished, progress: 100, totalBytes: f.sizeBytes,
            magnet: f.magnet, dir: f.dir, completedAt: f.completedAt)
        row.selectedFiles = f.selectedFiles
        switch f.sharing {
        case .sharing(let peers, let uploaded, let rate):
            (row.state, row.peers, row.uploaded, row.upSpeed) = (.seeding, peers, uploaded, rate)
        case .missing:
            row.state = .missing
        case .notSharing:
            break
        }
        return row
    }
}

extension TransferRow {
    /// Still downloading, waiting, paused or failed: its files can change.
    public var isUnfinished: Bool { [.downloading, .queued, .paused, .failed, .unknown].contains(state) }
    /// Only some of its files are downloading (or were downloaded).
    public var isPartial: Bool { selectedFiles != nil }
    /// Added with Choose Files… and nothing picked yet.
    public var awaitingChoice: Bool { selectedFiles?.isEmpty == true && isUnfinished }
}

extension TransferRow {
    /// Every byte is in (torlink's whole-percent progress reads 100), though torlink may still be
    /// running its last check and write before the item counts as finished.
    public var hasAllBytes: Bool { progress >= 100 }
}

/// Downloads that just finished, for the completion sound: they were downloading (or waiting)
/// on the last poll and are finished or sharing now.
public enum Completion {
    /// A staged item counts once it has landed on its drive, not when the download ends.
    public static func newlyFinished(previous: [TransferRow], current: [TransferRow]) -> [String] {
        let wasActive = Set(previous.filter { $0.state == .downloading || $0.state == .queued }.map(\.id))
        let before = Dictionary(previous.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return current.filter { row in
            if row.placement?.staged == true {
                guard let old = before[row.id] else { return false }
                return row.hasLanded && !old.hasLanded
            }
            return wasActive.contains(row.id) && (row.state == .finished || row.state == .seeding)
        }.map(\.id)
    }
}

extension TransferRow {
    /// A staged item that finished downloading and is on its way to its drive.
    public var isMoving: Bool {
        guard let p = placement, p.staged, state == .finished || state == .seeding else { return false }
        switch p.relocation {
        case .moved?, .failed?: return false
        default: return true
        }
    }

    /// A staged item whose move to its drive is done.
    public var hasLanded: Bool {
        if case .moved? = placement?.relocation { return true }
        return false
    }

    /// The bar: the move while moving; seeding, finished and missing items fill it.
    public var barFraction: Double {
        if isMoving { return moveFraction ?? 0 }
        return [.seeding, .finished, .missing].contains(state) ? 1 : fraction
    }
}

/// Bytes at a path, for a file or a whole folder; 0 when nothing is there yet.
public enum MoveProgress {
    public static func bytes(at url: URL) -> Int64 {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }
        if !isDir.boolValue { return (try? fm.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0 }
        guard let walk = fm.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in walk {
            if let v = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), v.isRegularFile == true { total += Int64(v.fileSize ?? 0) }
        }
        return total
    }
}

/// The .torrent copy saved beside a download (owner 2026-11-29), named after the torrent and
/// safe on any drive (FAT and exFAT refuse : ? * " < > | and a slash is a folder anywhere).
public enum TorrentCopy {
    public static func destination(name: String, folder: URL) -> URL {
        var base = name.map { "/\\:?*\"<>|".contains($0) ? "-" : String($0) }.joined()
        base = base.trimmingCharacters(in: .whitespacesAndNewlines)
        return folder.appendingPathComponent((base.isEmpty ? "download" : base) + ".torrent")
    }
}

/// What Finder or a browser handed the app: a magnet link or a .torrent file.
public enum ExternalOpen: Equatable, Sendable {
    case magnet(String)
    case torrentFile(URL)

    public static func classify(_ url: URL) -> ExternalOpen? {
        if url.scheme?.lowercased() == "magnet" { return .magnet(url.absoluteString) }
        if url.isFileURL, url.pathExtension.lowercased() == "torrent" { return .torrentFile(url) }
        return nil
    }
}
