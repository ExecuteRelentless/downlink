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
}

public enum APIError: Error, Equatable {
    case unauthorized
    case badRequest(String)
    case notFound(String)
    case http(status: Int, message: String)
}

/// Client for `torlnk serve`'s local HTTP API (src/daemon/serve.ts).
public struct TorlinkAPI: Sendable {
    public let endpoint: Endpoint
    private let session: URLSession

    public init(endpoint: Endpoint, session: URLSession = TorlinkAPI.localSession) {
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

    func send(
        _ method: String, _ path: String, json: [String: Any]? = nil, authorized: Bool = true, timeout: TimeInterval = 10
    ) async throws -> Data {
        var request = URLRequest(url: endpoint.baseURL.appendingPathComponent(String(path.dropFirst())))
        request.httpMethod = method
        request.timeoutInterval = timeout
        if authorized { request.setValue("Bearer \(endpoint.token)", forHTTPHeaderField: "Authorization") }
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
