import Foundation

/// One entry of `<state>/data/queue.json` (QueueItem in src/download/types.ts). Internal and
/// unversioned, so everything but the id is optional.
public struct QueueFileItem: Decodable, Sendable, Equatable {
    public var id: String
    public var name: String?
    public var magnet: String?
    public var dir: String?
    public var status: String?
    public var totalBytes: Int64?
    public var error: String?
    /// Milliseconds since 1970.
    public var addedAt: Double?
    /// File indices being downloaded; nil means every file, empty means none chosen yet.
    public var selectedFiles: [Int]?

    enum CodingKeys: String, CodingKey { case id, name, magnet, dir, status, totalBytes, error, addedAt, selectedFiles }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = c.string(.name)
        magnet = c.string(.magnet)
        dir = c.string(.dir)
        status = c.string(.status)
        totalBytes = c.int64(.totalBytes)
        error = c.string(.error)
        addedAt = c.number(.addedAt)
        selectedFiles = c.indices(.selectedFiles)
    }
}

/// One entry of `<state>/data/history.json` (HistoryItem in src/download/history.ts).
public struct HistoryFileItem: Decodable, Sendable, Equatable {
    public var id: String
    public var name: String?
    public var sizeBytes: Int64?
    public var magnet: String?
    public var dir: String?
    /// Milliseconds since 1970.
    public var completedAt: Double?
    /// The files that were downloaded when not all of them.
    public var selectedFiles: [Int]?

    public init(id: String, name: String? = nil, sizeBytes: Int64? = nil, magnet: String? = nil, dir: String? = nil,
                completedAt: Double? = nil, selectedFiles: [Int]? = nil) {
        (self.id, self.name, self.sizeBytes, self.magnet, self.dir, self.completedAt) = (id, name, sizeBytes, magnet, dir, completedAt)
        self.selectedFiles = selectedFiles
    }

    enum CodingKeys: String, CodingKey { case id, name, sizeBytes, magnet, dir, completedAt, selectedFiles }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = c.string(.name)
        sizeBytes = c.int64(.sizeBytes)
        magnet = c.string(.magnet)
        dir = c.string(.dir)
        completedAt = c.number(.completedAt)
        selectedFiles = c.indices(.selectedFiles)
    }
}

public enum StateFiles {
    public static func decodeQueue(_ data: Data) -> [QueueFileItem] {
        (try? JSONDecoder().decode(LossyArray<QueueFileItem>.self, from: data).elements) ?? []
    }

    public static func decodeHistory(_ data: Data) -> [HistoryFileItem] {
        (try? JSONDecoder().decode(LossyArray<HistoryFileItem>.self, from: data).elements) ?? []
    }
}

/// Reads the engine's queue.json and history.json, re-parsing only when a file changed.
/// torlink replaces them by atomic rename, so the check is on modification date and inode.
public final class StateFileReader: @unchecked Sendable {
    private let dataDir: URL
    private let lock = NSLock()
    private var cachedQueue: (Stamp, [QueueFileItem])?
    private var cachedHistory: (Stamp, [HistoryFileItem])?

    private struct Stamp: Equatable { var modified: Date?; var inode: Int? }

    /// `stateDir` is the folder given to torlnk as TORLINK_STATE_DIR.
    public init(stateDir: URL) {
        dataDir = stateDir.appendingPathComponent("data", isDirectory: true)
    }

    public func queue() -> [QueueFileItem] {
        lock.withLock { read("queue.json", cache: &cachedQueue, decode: StateFiles.decodeQueue) }
    }

    public func history() -> [HistoryFileItem] {
        lock.withLock { read("history.json", cache: &cachedHistory, decode: StateFiles.decodeHistory) }
    }

    private func read<T>(_ name: String, cache: inout (Stamp, [T])?, decode: (Data) -> [T]) -> [T] {
        let url = dataDir.appendingPathComponent(name)
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else {
            cache = nil
            return []
        }
        let stamp = Stamp(
            modified: attributes[.modificationDate] as? Date,
            inode: (attributes[.systemFileNumber] as? NSNumber)?.intValue)
        if let cache, cache.0 == stamp { return cache.1 }
        let items = (try? Data(contentsOf: url)).map(decode) ?? []
        cache = (stamp, items)
        return items
    }
}
