import Foundation

/// `engine.json`: what an engine folder carries. The build writes it into the bundle; the
/// updater writes it last into an install, so a folder without one is half-written.
public struct EngineManifest: Codable, Equatable, Sendable {
    public var torlnk: String
    public var node: String
    public var npm: String
    public var archs: [String]

    public init(torlnk: String, node: String, npm: String, archs: [String]) {
        self.torlnk = torlnk
        self.node = node
        self.npm = npm
        self.archs = archs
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
