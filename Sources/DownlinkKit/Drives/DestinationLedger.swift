import Foundation

/// Why the app paused an item itself (as opposed to the user pausing it).
public enum Hold: Equatable, Sendable {
    case disconnected
    case ejecting
    case noSpace(need: Int64, free: Int64)
    case fileTooLarge(name: String?, size: Int64, limit: Int64)
}

/// Where an online-drive item is on its way from the staging folder to the chosen one.
public enum Relocation: Equatable, Sendable {
    case pending
    case moving(target: String)
    case moved(path: String)
    case failed(message: String)
}

/// What the app knows about one item's destination, beyond what torlink keeps.
public struct LedgerEntry: Equatable, Sendable {
    /// The folder the user chose.
    public var requestedDir: String
    /// The folder the engine wrote into (the staging folder for online drives).
    public var engineDir: String
    public var kind: DestinationKind
    public var driveName: String
    public var volume: VolumeIdentity
    public var hold: Hold?
    /// Sharing when a disconnect paused it, so a remount starts sharing again.
    public var wasSharing: Bool
    public var relocation: Relocation?
    /// The post-metadata check has run.
    public var checked: Bool

    public init(requestedDir: String, engineDir: String, kind: DestinationKind, driveName: String, volume: VolumeIdentity,
                hold: Hold? = nil, wasSharing: Bool = false, relocation: Relocation? = nil, checked: Bool = false) {
        (self.requestedDir, self.engineDir, self.kind, self.driveName, self.volume) = (requestedDir, engineDir, kind, driveName, volume)
        (self.hold, self.wasSharing, self.relocation, self.checked) = (hold, wasSharing, relocation, checked)
    }
}

/// `<stateRoot>/destinations.json`, keyed by info hash. Entries go only with the app's own
/// Remove and Delete; items without one were added before drives and are written directly.
public struct DestinationLedger: Equatable, Sendable, Codable {
    public var entries: [String: LedgerEntry] = [:]

    public init() {}

    public subscript(id: String) -> LedgerEntry? {
        get { entries[id.lowercased()] }
        set { entries[id.lowercased()] = newValue }
    }

    public var isEmpty: Bool { entries.isEmpty }

    /// A missing or unreadable file is an empty ledger.
    public static func load(from url: URL) -> DestinationLedger {
        guard let data = try? Data(contentsOf: url) else { return DestinationLedger() }
        return (try? JSONDecoder().decode(DestinationLedger.self, from: data)) ?? DestinationLedger()
    }

    public func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: url, options: .atomic)
    }

    enum CodingKeys: String, CodingKey { case entries }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        entries = (try? c.decode([String: Lenient<LedgerEntry>].self, forKey: .entries))?.compactMapValues(\.value) ?? [:]
    }
}

/// Decodes to nil instead of failing the whole ledger.
private struct Lenient<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}

extension LedgerEntry: Codable {
    enum CodingKeys: String, CodingKey { case requestedDir, engineDir, kind, driveName, volume, hold, wasSharing, relocation, checked }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        requestedDir = try c.decode(String.self, forKey: .requestedDir)
        engineDir = (try? c.decode(String.self, forKey: .engineDir)) ?? requestedDir
        kind = (try? c.decode(DestinationKind.self, forKey: .kind)) ?? .internal
        driveName = (try? c.decode(String.self, forKey: .driveName)) ?? ""
        volume = (try? c.decode(VolumeIdentity.self, forKey: .volume))
            ?? VolumeIdentity(uuid: nil, remountURL: nil, name: driveName, mountPath: "/")
        hold = try? c.decode(Hold.self, forKey: .hold)
        wasSharing = (try? c.decode(Bool.self, forKey: .wasSharing)) ?? false
        relocation = try? c.decode(Relocation.self, forKey: .relocation)
        checked = (try? c.decode(Bool.self, forKey: .checked)) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(requestedDir, forKey: .requestedDir)
        try c.encode(engineDir, forKey: .engineDir)
        try c.encode(kind, forKey: .kind)
        try c.encode(driveName, forKey: .driveName)
        try c.encode(volume, forKey: .volume)
        try c.encodeIfPresent(hold, forKey: .hold)
        try c.encode(wasSharing, forKey: .wasSharing)
        try c.encodeIfPresent(relocation, forKey: .relocation)
        try c.encode(checked, forKey: .checked)
    }
}

/// `{"kind": "...", ...fields}`: readable in the file and tolerant of new kinds.
private struct Tagged: CodingKey {
    var stringValue: String
    init(_ s: String) { stringValue = s }
    init?(stringValue: String) { self.stringValue = stringValue }
    var intValue: Int? { nil }
    init?(intValue: Int) { nil }
}

extension Hold: Codable {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Tagged.self)
        switch try c.decode(String.self, forKey: Tagged("kind")) {
        case "disconnected": self = .disconnected
        case "ejecting": self = .ejecting
        case "noSpace": self = .noSpace(need: try c.decode(Int64.self, forKey: Tagged("need")), free: try c.decode(Int64.self, forKey: Tagged("free")))
        case "fileTooLarge":
            self = .fileTooLarge(name: try c.decodeIfPresent(String.self, forKey: Tagged("name")), size: try c.decode(Int64.self, forKey: Tagged("size")),
                                 limit: try c.decode(Int64.self, forKey: Tagged("limit")))
        case let other: throw DecodingError.dataCorruptedError(forKey: Tagged("kind"), in: c, debugDescription: "unknown hold \(other)")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Tagged.self)
        switch self {
        case .disconnected: try c.encode("disconnected", forKey: Tagged("kind"))
        case .ejecting: try c.encode("ejecting", forKey: Tagged("kind"))
        case .noSpace(let need, let free):
            try c.encode("noSpace", forKey: Tagged("kind"))
            try c.encode(need, forKey: Tagged("need"))
            try c.encode(free, forKey: Tagged("free"))
        case .fileTooLarge(let name, let size, let limit):
            try c.encode("fileTooLarge", forKey: Tagged("kind"))
            try c.encodeIfPresent(name, forKey: Tagged("name"))
            try c.encode(size, forKey: Tagged("size"))
            try c.encode(limit, forKey: Tagged("limit"))
        }
    }
}

extension Relocation: Codable {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Tagged.self)
        switch try c.decode(String.self, forKey: Tagged("kind")) {
        case "pending": self = .pending
        case "moving": self = .moving(target: try c.decode(String.self, forKey: Tagged("target")))
        case "moved": self = .moved(path: try c.decode(String.self, forKey: Tagged("path")))
        case "failed": self = .failed(message: try c.decode(String.self, forKey: Tagged("message")))
        case let other: throw DecodingError.dataCorruptedError(forKey: Tagged("kind"), in: c, debugDescription: "unknown relocation \(other)")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Tagged.self)
        switch self {
        case .pending: try c.encode("pending", forKey: Tagged("kind"))
        case .moving(let target):
            try c.encode("moving", forKey: Tagged("kind"))
            try c.encode(target, forKey: Tagged("target"))
        case .moved(let path):
            try c.encode("moved", forKey: Tagged("kind"))
            try c.encode(path, forKey: Tagged("path"))
        case .failed(let message):
            try c.encode("failed", forKey: Tagged("kind"))
            try c.encode(message, forKey: Tagged("message"))
        }
    }
}

extension LedgerEntry {
    /// The engine writes somewhere else (the staging folder) and the app moves the item later.
    public var isStaged: Bool {
        URL(fileURLWithPath: engineDir).standardizedFileURL.path != URL(fileURLWithPath: requestedDir).standardizedFileURL.path
    }
}
