import Foundation

public enum MusicStage: String, Codable, Equatable, Sendable, CaseIterable {
    case queued
    case searching
    case downloading
    case tagging
    case finished
    case noMatch
    case cancelled
    case failed
    case missing

    public var isActive: Bool {
        switch self {
        case .queued, .searching, .downloading, .tagging: true
        case .finished, .noMatch, .cancelled, .failed, .missing: false
        }
    }

    public var isRunning: Bool {
        switch self {
        case .searching, .downloading, .tagging: true
        default: false
        }
    }
}

public struct MusicItem: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var track: SpotifyTrack
    public var format: MusicFormat
    public var destinationRoot: String
    public var placement: MusicPlacement
    public var stage: MusicStage
    public var progress: Double
    public var error: String?
    public var outputPath: String?
    public var youtubeURL: String?
    public var youtubeTitle: String?
    public var fileSizeBytes: Int64?
    public var addedAt: Date
    public var completedAt: Date?

    public init(
        id: String,
        track: SpotifyTrack,
        format: MusicFormat,
        destinationRoot: String,
        placement: MusicPlacement = .singleTrack,
        stage: MusicStage = .queued,
        progress: Double = 0,
        error: String? = nil,
        outputPath: String? = nil,
        youtubeURL: String? = nil,
        youtubeTitle: String? = nil,
        fileSizeBytes: Int64? = nil,
        addedAt: Date = Date(),
        completedAt: Date? = nil
    ) {
        self.id = id
        self.track = track
        self.format = format
        self.destinationRoot = destinationRoot
        self.placement = placement
        self.stage = stage
        self.progress = progress
        self.error = error
        self.outputPath = outputPath
        self.youtubeURL = youtubeURL
        self.youtubeTitle = youtubeTitle
        self.fileSizeBytes = fileSizeBytes
        self.addedAt = addedAt
        self.completedAt = completedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        track = try c.decode(SpotifyTrack.self, forKey: .track)
        format = try c.decode(MusicFormat.self, forKey: .format)
        destinationRoot = try c.decode(String.self, forKey: .destinationRoot)
        placement = try c.decodeIfPresent(MusicPlacement.self, forKey: .placement) ?? .singleTrack
        stage = try c.decode(MusicStage.self, forKey: .stage)
        progress = try c.decode(Double.self, forKey: .progress)
        error = try c.decodeIfPresent(String.self, forKey: .error)
        outputPath = try c.decodeIfPresent(String.self, forKey: .outputPath)
        youtubeURL = try c.decodeIfPresent(String.self, forKey: .youtubeURL)
        youtubeTitle = try c.decodeIfPresent(String.self, forKey: .youtubeTitle)
        fileSizeBytes = try c.decodeIfPresent(Int64.self, forKey: .fileSizeBytes)
        addedAt = try c.decode(Date.self, forKey: .addedAt)
        completedAt = try c.decodeIfPresent(Date.self, forKey: .completedAt)
    }

    public static func makeID(trackID: String, format: MusicFormat) -> String {
        "music:\(trackID):\(format.rawValue)"
    }

    public func transferRow(missing: Bool) -> TransferRow {
        let effectiveStage: MusicStage = (stage == .finished && missing) ? .missing : stage
        let state: TransferState = switch effectiveStage {
        case .queued: .queued
        case .searching, .downloading, .tagging: .downloading
        case .finished: .finished
        case .noMatch, .failed: .failed
        case .cancelled: .paused
        case .missing: .missing
        }
        let wholePercent = effectiveStage == .finished || effectiveStage == .missing
            ? 100
            : min(100, max(0, Int((progress * 100).rounded())))

        let meta = MusicRowMeta(
            artist: track.artistDisplay,
            primaryArtist: track.primaryArtist,
            album: track.album,
            trackNumber: track.trackNumber,
            year: track.year,
            format: format,
            stage: effectiveStage,
            outputPath: outputPath,
            youtubeURL: youtubeURL,
            youtubeTitle: youtubeTitle,
            coverArtURL: track.coverArtURL,
            destinationRoot: destinationRoot
        )
        return TransferRow(
            id: id,
            name: track.title,
            state: state,
            progress: wholePercent,
            totalBytes: fileSizeBytes,
            error: effectiveStage == .noMatch ? "No match found" : error,
            dir: outputPath.map { URL(fileURLWithPath: $0).deletingLastPathComponent().path } ?? destinationRoot,
            addedAt: addedAt,
            completedAt: completedAt,
            kind: .music(meta)
        )
    }
}

public enum MusicQueueStore {
    public static func load(from url: URL) -> [MusicItem] {
        guard let data = try? Data(contentsOf: url),
              let items = try? JSONDecoder().decode([MusicItem].self, from: data) else {
            return []
        }
        return items.map { item in
            var copy = item
            if copy.stage.isRunning {
                copy.stage = .queued
                copy.progress = 0
            }
            return copy
        }
    }

    public static func save(_ items: [MusicItem], to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(items).write(to: url, options: .atomic)
    }
}
