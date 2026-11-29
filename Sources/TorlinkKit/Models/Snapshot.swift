import Foundation

/// GET /downloads from `torlnk serve` (statusPayload in src/daemon/serve.ts).
public struct Snapshot: Decodable, Sendable, Equatable {
    public var downloads: [DownloadDTO]
    public var seeds: [SeedDTO]
    public var network: NetworkDTO?

    public init(downloads: [DownloadDTO] = [], seeds: [SeedDTO] = [], network: NetworkDTO? = nil) {
        self.downloads = downloads
        self.seeds = seeds
        self.network = network
    }

    public static func decode(_ data: Data) throws -> Snapshot {
        try JSONDecoder().decode(Snapshot.self, from: data)
    }

    enum CodingKeys: String, CodingKey { case downloads, seeds, network }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        downloads = (try? c.decode(LossyArray<DownloadDTO>.self, forKey: .downloads).elements) ?? []
        seeds = (try? c.decode(LossyArray<SeedDTO>.self, forKey: .seeds).elements) ?? []
        network = try? c.decodeIfPresent(NetworkDTO.self, forKey: .network)
    }
}

public enum DownloadStatus: String, Sendable, Equatable {
    case downloading, queued, paused, completed, failed, unknown

    /// Running now or about to: the states that keep polling fast and make quitting ask.
    public var isActive: Bool { self == .downloading || self == .queued }
}

public enum SeedStatus: String, Sendable, Equatable {
    case seeding, paused, missing, unknown
}

public struct DownloadDTO: Decodable, Sendable, Equatable {
    public var id: String
    public var name: String
    public var status: DownloadStatus
    /// Whole percent, 0...100.
    public var progress: Int
    public var peers: Int
    /// Bytes per second.
    public var speed: Double

    public init(id: String, name: String, status: DownloadStatus, progress: Int, peers: Int = 0, speed: Double = 0) {
        (self.id, self.name, self.status, self.progress, self.peers, self.speed) = (id, name, status, progress, peers, speed)
    }

    enum CodingKeys: String, CodingKey { case id, name, status, progress, peers, speed }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = c.string(.name) ?? id
        status = c.string(.status).flatMap(DownloadStatus.init(rawValue:)) ?? .unknown
        progress = min(100, max(0, Int(c.number(.progress) ?? 0)))
        peers = max(0, Int(c.number(.peers) ?? 0))
        speed = max(0, c.number(.speed) ?? 0)
    }
}

public struct SeedDTO: Decodable, Sendable, Equatable {
    public var id: String
    public var name: String
    public var status: SeedStatus
    public var peers: Int
    /// Bytes sent since serve started; resets on restart.
    public var uploaded: Int64

    public init(id: String, name: String, status: SeedStatus, peers: Int = 0, uploaded: Int64 = 0) {
        (self.id, self.name, self.status, self.peers, self.uploaded) = (id, name, status, peers, uploaded)
    }

    enum CodingKeys: String, CodingKey { case id, name, status, peers, uploaded }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = c.string(.name) ?? id
        status = c.string(.status).flatMap(SeedStatus.init(rawValue:)) ?? .unknown
        peers = max(0, Int(c.number(.peers) ?? 0))
        uploaded = max(0, c.int64(.uploaded) ?? 0)
    }
}

public struct NetworkDTO: Decodable, Sendable, Equatable {
    public var online: Bool?
    public var peerPort: Int?
    public var incoming: Int?
    public var error: String?
}
