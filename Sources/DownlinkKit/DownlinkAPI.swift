import Foundation

public struct Endpoint: Sendable, Equatable {
    public var port: UInt16
    public var token: String

    public init(port: UInt16, token: String) {
        self.port = port
        self.token = token
    }

    public var baseURL: URL { URL(string: "http://127.0.0.1:\(port)")! }
}

public struct Health: Decodable, Sendable {
    public var ok: Bool
    public var version: String
    /// Capabilities beyond the basics, such as "file-selection"; nil from an engine that
    /// advertises none.
    public var features: [String]?
}

/// One file of a torrent the engine has metadata for (`GET /files/<id>`).
public struct EngineFile: Decodable, Equatable, Sendable {
    public var index: Int
    public var path: String
    public var length: Int64
    public var downloaded: Int64
    public var selected: Bool

    public init(index: Int, path: String, length: Int64, downloaded: Int64, selected: Bool) {
        (self.index, self.path, self.length, self.downloaded, self.selected) = (index, path, length, downloaded, selected)
    }
}

public enum EngineFiles {
    /// The list, or nil while the engine has none (paused, or still fetching metadata).
    public static func decode(_ data: Data) -> [EngineFile]? {
        struct Payload: Decodable { var files: LossyArray<EngineFile>? }
        return (try? JSONDecoder().decode(Payload.self, from: data))?.files?.elements
    }
}

public enum AddOutcome: String, Sendable, Equatable {
    case added, duplicate
}

/// What `/add` said: added or already there, and for a .torrent the info hash serve read.
public struct AddResult: Equatable, Sendable {
    public var outcome: AddOutcome
    /// Lowercase.
    public var infoHash: String?

    public init(outcome: AddOutcome, infoHash: String?) {
        (self.outcome, self.infoHash) = (outcome, infoHash)
    }

    public static func decode(_ data: Data) -> AddResult {
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        return AddResult(
            outcome: (object?["outcome"] as? String).flatMap(AddOutcome.init(rawValue:)) ?? .added,
            infoHash: (object?["infoHash"] as? String)?.lowercased())
    }
}

public enum ControlAction: String, Sendable {
    case pause, resume, remove, delete
    case startSeed = "start-seed"
    case stopSeed = "stop-seed"
}

/// A per-torrent seed limit for `control seed-time`.
public enum SeedLimit: Sendable, Equatable {
    /// A duration in torlink's grammar, e.g. "1s".
    case after(String)
    /// Never stop seeding this one (`seedTime: 0`).
    case never
    /// Drop the torrent's own limit (`seedTime: ""`).
    case clear

    var json: Any {
        switch self {
        case .after(let duration): duration
        case .never: 0
        case .clear: ""
        }
    }
}

public enum APIError: Error, Equatable {
    case unauthorized
    case badRequest(String)
    case notFound(String)
    case http(status: Int, message: String)
}

/// Client for `torlnk serve`'s local HTTP API (src/daemon/serve.ts).
public struct DownlinkAPI: Sendable {
    public let endpoint: Endpoint
    private let session: URLSession

    public init(endpoint: Endpoint, session: URLSession = DownlinkAPI.localSession) {
        self.endpoint = endpoint
        self.session = session
    }

    /// No proxies, no cache, short timeouts: everything is on 127.0.0.1.
    public static let localSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        config.timeoutIntervalForRequest = 10
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()

    public func health(timeout: TimeInterval = 10) async throws -> Health {
        try JSONDecoder().decode(Health.self, from: try await send("GET", "/health", timeout: timeout))
    }

    public func downloads() async throws -> Snapshot {
        try Snapshot.decode(try await send("GET", "/downloads"))
    }

    /// `seedTime` is a duration ("1s") for this torrent's own seed limit, or nil to inherit.
    /// `files` picks file indices (an engine with "file-selection"); nil downloads everything.
    @discardableResult
    public func add(magnet: String, seedTime: String?, files: [Int]? = nil) async throws -> AddResult {
        try await add(["magnet": magnet], seedTime: seedTime, files: files)
    }

    /// Posts the .torrent's bytes as base64; serve never reads local paths from a caller.
    @discardableResult
    public func add(torrent: Data, seedTime: String?, files: [Int]? = nil) async throws -> AddResult {
        try await add(["torrent": torrent.base64EncodedString()], seedTime: seedTime, files: files)
    }

    private func add(_ body: [String: Any], seedTime: String?, files: [Int]?) async throws -> AddResult {
        var body = body
        if let seedTime { body["seedTime"] = seedTime }
        if let files { body["files"] = files }
        return AddResult.decode(try await send("POST", "/add", json: body))
    }

    /// A torrent's files, or nil while the engine has none to list.
    public func files(id: String) async throws -> [EngineFile]? {
        EngineFiles.decode(try await send("GET", "/files/\(id)"))
    }

    /// Changes an unfinished download's files; nil downloads every file.
    public func selectFiles(id: String, _ files: [Int]?) async throws {
        _ = try await send("POST", "/control", json: ["id": id, "action": "select-files", "files": files ?? NSNull()])
    }

    public func control(id: String, action: ControlAction) async throws {
        _ = try await send("POST", "/control", json: ["id": id, "action": action.rawValue])
    }

    public func setSeedTime(id: String, _ limit: SeedLimit) async throws {
        _ = try await send("POST", "/control", json: ["id": id, "action": "seed-time", "seedTime": limit.json])
    }

    func send(
        _ method: String, _ path: String, json: [String: Any]? = nil, timeout: TimeInterval = 10
    ) async throws -> Data {
        var request = URLRequest(url: endpoint.baseURL.appendingPathComponent(String(path.dropFirst())))
        request.httpMethod = method
        request.timeoutInterval = timeout
        request.setValue("Bearer \(endpoint.token)", forHTTPHeaderField: "Authorization")
        if let json {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: json)
        }
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status != 200 else { return data }
        let message = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String ?? ""
        switch status {
        case 401: throw APIError.unauthorized
        case 400: throw APIError.badRequest(message)
        case 404: throw APIError.notFound(message)
        default: throw APIError.http(status: status, message: message)
        }
    }
}
