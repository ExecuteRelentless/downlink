import Foundation

/// `engine.json`: what an engine folder carries. The build writes it into the bundle; the
/// updater writes it last into an install, so a folder without one is half-written.
public struct EngineManifest: Codable, Equatable, Sendable {
    public var torlnk: String
    public var node: String
    public var npm: String
    public var archs: [String]
    /// What the engine's `serve` API can do beyond the basics (`/health` `features`), such as
    /// "file-selection". Absent in folders written before engines advertised any.
    public var features: [String]?

    public init(torlnk: String, node: String, npm: String, archs: [String], features: [String]? = nil) {
        self.torlnk = torlnk
        self.node = node
        self.npm = npm
        self.archs = archs
        self.features = features
    }

    public static let fileName = "engine.json"

    public static func read(_ engine: URL) throws -> EngineManifest {
        try JSONDecoder().decode(EngineManifest.self, from: Data(contentsOf: engine.appendingPathComponent(fileName)))
    }

    public func write(to engine: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(self).write(to: engine.appendingPathComponent(Self.fileName), options: .atomic)
    }
}

/// Names an engine advertises in `/health` `features` and `engine.json`.
public enum EngineFeature {
    /// `files` on /add, GET /files/<id> and the select-files control action.
    public static let fileSelection = "file-selection"
}
