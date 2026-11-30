import Foundation
import DownlinkKit

public enum ManifestError: Error, Equatable, CustomStringConvertible {
    case unreadable(String)
    case torlnkTooOld(found: String, minimum: String)

    public var description: String {
        switch self {
        case .unreadable(let path): "cannot read the version in \(path)"
        case .torlnkTooOld(let found, let minimum): "torlnk \(found) is below the app's minimum \(minimum)"
        }
    }
}

/// Writes the bundle's `engine.json` from what is really on disk.
public enum Manifest {
    @discardableResult
    public static func write(engine: URL, node: String, npm: URL, archs: [String], features: [String]? = nil) throws -> EngineManifest {
        let torlnkDir = engine.appendingPathComponent("node_modules/torlnk")
        guard let torlnk = PackageScan.read(torlnkDir)?.version else { throw ManifestError.unreadable(torlnkDir.path) }
        guard let npmVersion = PackageScan.read(npm)?.version else { throw ManifestError.unreadable(npm.path) }
        guard let version = SemVer(parsing: torlnk), version >= EngineResolver.minimumTorlnk else {
            throw ManifestError.torlnkTooOld(found: torlnk, minimum: EngineResolver.minimumTorlnk.description)
        }
        let manifest = EngineManifest(torlnk: torlnk, node: node, npm: npmVersion, archs: archs, features: features)
        try manifest.write(to: engine)
        return manifest
    }
}
