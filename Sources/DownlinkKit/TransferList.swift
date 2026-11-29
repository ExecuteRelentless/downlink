import Foundation

/// Where a transfer is, as the main window shows it.
public enum TransferState: String, Sendable, Equatable, CaseIterable {
    case downloading, queued, paused, failed, seeding, finished, missing, unknown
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
    /// The engine restarted under it and is re-checking the data already on disk.
    public var verifying = false

    public init(
        id: String, name: String, state: TransferState, progress: Int = 0, totalBytes: Int64? = nil,
        downSpeed: Double = 0, upSpeed: Double = 0, peers: Int = 0, eta: Double? = nil, uploaded: Int64 = 0,
        error: String? = nil, magnet: String? = nil, dir: String? = nil, addedAt: Date? = nil, completedAt: Date? = nil,
        placement: Placement? = nil
    ) {
        (self.id, self.name, self.state, self.progress, self.totalBytes) = (id, name, state, progress, totalBytes)
        (self.downSpeed, self.upSpeed, self.peers, self.eta, self.uploaded) = (downSpeed, upSpeed, peers, eta, uploaded)
        (self.error, self.magnet, self.dir, self.addedAt, self.completedAt) = (error, magnet, dir, addedAt, completedAt)
        self.placement = placement
    }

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
        return TransferRow(
            id: d.id, name: d.name, state: state, progress: state == .finished ? 100 : d.progress,
            totalBytes: d.totalBytes, downSpeed: d.speed, peers: d.peers, eta: d.eta, error: d.error,
            magnet: d.magnet, dir: d.dir, addedAt: d.addedAt)
    }

    private static func row(_ f: FinishedRow, missing: Bool) -> TransferRow {
        var row = TransferRow(
            id: f.id, name: f.name, state: missing ? .missing : .finished, progress: 100, totalBytes: f.sizeBytes,
            magnet: f.magnet, dir: f.dir, completedAt: f.completedAt)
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
    /// Every byte is in (torlink's whole-percent progress reads 100), though torlink may still be
    /// running its last check and write before the item counts as finished.
    public var hasAllBytes: Bool { progress >= 100 }
}

/// Downloads that just finished, for the completion sound: they were downloading (or waiting)
/// on the last poll and are finished or sharing now.
public enum Completion {
    public static func newlyFinished(previous: [TransferRow], current: [TransferRow]) -> [String] {
        let wasActive = Set(previous.filter { $0.state == .downloading || $0.state == .queued }.map(\.id))
        return current.filter { wasActive.contains($0.id) && ($0.state == .finished || $0.state == .seeding) }.map(\.id)
    }
}
