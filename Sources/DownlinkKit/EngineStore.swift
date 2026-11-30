import Foundation

/// `engine-updates/`: one folder per verified install, named by its torlnk version, plus
/// `rejected.json` and `.staging-<uuid>` folders for installs in flight.
public struct EngineStore: Sendable {
    public let root: URL

    public init(root: URL) { self.root = root }

    var rejectedFile: URL { root.appendingPathComponent("rejected.json") }

    /// Finished installs only: a folder without `engine.json` is half-written and ignored.
    public func installed() -> [EngineCandidate] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return names.sorted().compactMap { name in
            guard let version = SemVer(parsing: name), version.description == name else { return nil }
            let dir = root.appendingPathComponent(name, isDirectory: true)
            guard let manifest = try? EngineManifest.read(dir), manifest.torlnk == name,
                  FileManager.default.fileExists(atPath: EngineLayout.cli(in: dir).path) else { return nil }
            return EngineCandidate(version: version, dir: dir, origin: .update, features: manifest.features ?? [])
        }
    }

    /// An engine folder's version: its `engine.json`, else `node_modules/torlnk/package.json`
    /// (a developer's npm prefix has no manifest).
    public static func candidate(at dir: URL, origin: EngineCandidate.Origin) -> EngineCandidate? {
        let manifest = try? EngineManifest.read(dir)
        let version = manifest.flatMap { SemVer(parsing: $0.torlnk) } ?? packageVersion(dir)
        return version.map { EngineCandidate(version: $0, dir: dir, origin: origin, features: manifest?.features ?? []) }
    }

    /// `node_modules/torlnk/package.json`'s version.
    public static func packageVersion(_ dir: URL) -> SemVer? {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("node_modules/torlnk/package.json")),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let version = json["version"] as? String else { return nil }
        return SemVer(parsing: version)
    }

    /// Removes installs that never finished, at launch.
    public func sweepStaging() {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        for name in names where name.hasPrefix(".staging-") {
            try? FileManager.default.removeItem(at: root.appendingPathComponent(name))
        }
    }

    public func makeStaging() throws -> URL {
        let dir = root.appendingPathComponent(".staging-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Renames a verified staging folder into place, replacing an earlier copy of the version.
    @discardableResult
    public func promote(_ staging: URL, version: SemVer) throws -> EngineCandidate {
        let target = root.appendingPathComponent(version.description, isDirectory: true)
        if FileManager.default.fileExists(atPath: target.path) {
            _ = try FileManager.default.replaceItemAt(target, withItemAt: staging)
        } else {
            try FileManager.default.moveItem(at: staging, to: target)
        }
        let features = (try? EngineManifest.read(target))?.features ?? []
        return EngineCandidate(version: version, dir: target, origin: .update, features: features)
    }

    public func remove(_ version: SemVer) {
        try? FileManager.default.removeItem(at: root.appendingPathComponent(version.description))
    }

    /// Versions that failed their self-test or their first start, with the reason.
    public func rejected() -> [SemVer: String] {
        guard let data = try? Data(contentsOf: rejectedFile),
              let map = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        return Dictionary(map.compactMap { key, reason in SemVer(parsing: key).map { ($0, reason) } }) { first, _ in first }
    }

    public func reject(_ version: SemVer, reason: String) throws {
        var map = Dictionary(uniqueKeysWithValues: rejected().map { ($0.key.description, $0.value) })
        map[version.description] = reason
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(map).write(to: rejectedFile, options: .atomic)
    }
}
