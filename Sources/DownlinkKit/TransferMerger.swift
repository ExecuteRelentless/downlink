import Foundation

public struct DownloadRow: Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var status: DownloadStatus
    /// Whole percent, 0...100, as serve reports it.
    public var progress: Int
    public var totalBytes: Int64?
    public var speed: Double
    public var peers: Int
    public var eta: Double?
    public var error: String?
    public var magnet: String?
    /// The folder it downloads into (queue.json).
    public var dir: String?
    public var addedAt: Date?
    /// The files picked (queue.json); nil means every file, empty means none chosen yet.
    public var selectedFiles: [Int]?

    public init(id: String, name: String, status: DownloadStatus, progress: Int, totalBytes: Int64?, speed: Double,
                peers: Int, eta: Double?, error: String?, magnet: String?, dir: String? = nil, addedAt: Date? = nil) {
        (self.id, self.name, self.status, self.progress, self.totalBytes, self.speed) = (id, name, status, progress, totalBytes, speed)
        (self.peers, self.eta, self.error, self.magnet, self.dir, self.addedAt) = (peers, eta, error, magnet, dir, addedAt)
    }

    public var fraction: Double { Double(progress) / 100 }
    public var isActive: Bool { status.isActive }

    /// "42% of 1.20 GB · 3.1 MB/s · 11 peers · 4m left", or the state it is waiting in.
    /// No view reads this since the unified list (TransferText replaced it); kept with its tests for now.
    public var detail: String {
        switch status {
        case .queued: return "Waiting"
        case .completed: return "Done"
        case .failed: return error ?? "Download failed"
        case .paused: return "Paused · " + amount
        case .downloading where progress == 0 && peers == 0: return "Finding peers…"
        default:
            var parts = [amount]
            if speed > 0 { parts.append(Format.speed(speed)) }
            parts.append(Format.peers(peers))
            if let eta { parts.append("\(Format.eta(eta)) left") }
            return parts.joined(separator: " · ")
        }
    }

    private var amount: String {
        guard let totalBytes, totalBytes > 0 else { return "\(progress)%" }
        return "\(progress)% of \(Format.bytes(totalBytes))"
    }
}

public enum Sharing: Equatable, Sendable {
    /// `uploaded` counts this serve session only; `rate` is bytes per second.
    case sharing(peers: Int, uploaded: Int64, rate: Double)
    case notSharing
    /// torlink stopped seeding because the files are gone.
    case missing
}

public struct FinishedRow: Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var sizeBytes: Int64?
    public var dir: String?
    public var completedAt: Date?
    public var magnet: String?
    public var sharing: Sharing
    /// The files that were downloaded, when not all of them (history.json).
    public var selectedFiles: [Int]?

    public init(id: String, name: String, sizeBytes: Int64?, dir: String?, completedAt: Date?, magnet: String?, sharing: Sharing) {
        (self.id, self.name, self.sizeBytes, self.dir, self.completedAt, self.magnet, self.sharing) = (id, name, sizeBytes, dir, completedAt, magnet, sharing)
    }

    public var isSharing: Bool { if case .sharing = sharing { true } else { false } }
}

public struct MergeInput: Sendable {
    public var snapshot: Snapshot
    public var queue: [QueueFileItem]
    public var history: [HistoryFileItem]
    /// Sizes remembered from search results, by lowercase info hash.
    public var knownSizes: [String: Int64]
    /// Each seed's `uploaded` at the previous poll.
    public var previousUploaded: [String: Int64]
    /// Seconds since the previous poll.
    public var elapsed: Double

    public init(snapshot: Snapshot, queue: [QueueFileItem], history: [HistoryFileItem],
                knownSizes: [String: Int64] = [:], previousUploaded: [String: Int64] = [:], elapsed: Double = 0) {
        self.snapshot = snapshot
        self.queue = queue
        self.history = history
        self.knownSizes = knownSizes
        self.previousUploaded = previousUploaded
        self.elapsed = elapsed
    }
}

public struct MergeResult: Equatable, Sendable {
    public var downloads: [DownloadRow]
    public var finished: [FinishedRow]
    /// Feed back as `previousUploaded` on the next poll.
    public var uploaded: [String: Int64]
    public var sharingCount: Int
    public var uploadRate: Double
}

/// Joins serve's live snapshot with what only the state files know (size, failure text,
/// magnet, folder) and derives what neither has (ETA, upload rate).
public enum TransferMerger {
    public static func merge(_ input: MergeInput) -> MergeResult {
        let queue = Dictionary(input.queue.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let downloads = input.snapshot.downloads.filter { $0.status != .completed }.map { dto in
            let saved = queue[dto.id]
            let total = (saved?.totalBytes).flatMap { $0 > 0 ? $0 : nil } ?? input.knownSizes[dto.id.lowercased()]
            var eta: Double?
            if let total, total > 0, dto.speed > 0, dto.progress > 0, dto.progress < 100 {
                eta = Double(100 - dto.progress) / 100 * Double(total) / dto.speed
            }
            return DownloadRow(
                id: dto.id, name: dto.name, status: dto.status, progress: dto.progress, totalBytes: total,
                speed: dto.speed, peers: dto.peers, eta: eta, error: saved?.error, magnet: saved?.magnet,
                dir: saved?.dir, addedAt: saved?.addedAt.map { Date(timeIntervalSince1970: $0 / 1000) })
            .with(\.selectedFiles, saved?.selectedFiles)
        }

        let seeds = Dictionary(input.snapshot.seeds.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let inFlight = Set(downloads.map(\.id))
        var uploaded: [String: Int64] = [:]
        var sharingCount = 0
        var uploadRate = 0.0
        // A download that just became a seed can show up a poll before history.json is
        // rewritten; it is listed first, where history puts its newest entry. The stale
        // queue.json entry, if still there, supplies what the seed doesn't report.
        let inHistory = Set(input.history.map(\.id))
        let fresh = input.snapshot.seeds.filter { !inHistory.contains($0.id) && !inFlight.contains($0.id) }.map { seed in
            let saved = queue[seed.id]
            return HistoryFileItem(
                id: seed.id, name: seed.name,
                sizeBytes: (saved?.totalBytes).flatMap { $0 > 0 ? $0 : nil } ?? input.knownSizes[seed.id.lowercased()],
                magnet: saved?.magnet, dir: saved?.dir, selectedFiles: saved?.selectedFiles)
        }
        let finished = (fresh + input.history.filter { !inFlight.contains($0.id) }).map { item in
            var sharing = Sharing.notSharing
            if let seed = seeds[item.id] {
                switch seed.status {
                case .seeding:
                    uploaded[item.id] = seed.uploaded
                    var rate = 0.0
                    if let before = input.previousUploaded[item.id], seed.uploaded >= before, input.elapsed > 0 {
                        rate = Double(seed.uploaded - before) / input.elapsed
                    }
                    sharing = .sharing(peers: seed.peers, uploaded: seed.uploaded, rate: rate)
                    sharingCount += 1
                    uploadRate += rate
                case .missing:
                    sharing = .missing
                case .paused, .unknown:
                    break
                }
            }
            return FinishedRow(
                id: item.id, name: item.name ?? item.id, sizeBytes: item.sizeBytes, dir: item.dir,
                completedAt: item.completedAt.map { Date(timeIntervalSince1970: $0 / 1000) },
                magnet: item.magnet, sharing: sharing)
            .with(\.selectedFiles, item.selectedFiles)
        }
        return MergeResult(downloads: downloads, finished: finished, uploaded: uploaded,
                           sharingCount: sharingCount, uploadRate: uploadRate)
    }
}

extension DownloadRow {
    func with<T>(_ key: WritableKeyPath<DownloadRow, T>, _ value: T) -> DownloadRow {
        var copy = self
        copy[keyPath: key] = value
        return copy
    }
}

extension FinishedRow {
    func with<T>(_ key: WritableKeyPath<FinishedRow, T>, _ value: T) -> FinishedRow {
        var copy = self
        copy[keyPath: key] = value
        return copy
    }
}
