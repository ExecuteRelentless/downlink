import Foundation

/// An engine folder the app could run: the bundled one or an installed update.
public struct EngineCandidate: Equatable, Sendable {
    public enum Origin: Equatable, Sendable { case bundled, update }

    public var version: SemVer
    public var dir: URL
    public var origin: Origin

    public init(version: SemVer, dir: URL, origin: Origin) {
        self.version = version
        self.dir = dir
        self.origin = origin
    }

    public var cli: URL { EngineLayout.cli(in: dir) }
}

public struct EngineResolution: Equatable, Sendable {
    /// Try these in order; empty means the bundle is damaged.
    public var order: [EngineCandidate]
    /// Updates to delete: stale, below the minimum, rejected, or older than the one kept.
    public var delete: [EngineCandidate]
}

/// Picks the launch order. Pure: no process is spawned and nothing is read.
public enum EngineResolver {
    /// The torlnk version this app was verified against; the build refuses to bundle less.
    public static let minimumTorlnk = SemVer(1, 11, 1)
    /// A newer major than the app was verified against: still run it, but say so.
    public static func isUntested(_ version: SemVer) -> Bool { version.major > minimumTorlnk.major }

    /// Newest update, one previous update, then the bundled engine.
    public static func resolve(bundled: EngineCandidate?, updates: [EngineCandidate], rejected: Set<SemVer>,
                               minimum: SemVer = minimumTorlnk) -> EngineResolution {
        let usable: (EngineCandidate) -> Bool = { update in
            update.version >= minimum && !rejected.contains(update.version)
                && bundled.map { update.version > $0.version } ?? true
        }
        let sorted = updates.sorted { $0.version > $1.version }
        let kept = Array(sorted.filter(usable).prefix(2))
        let delete = sorted.filter { !kept.contains($0) }
        return EngineResolution(order: kept + (bundled.map { [$0] } ?? []), delete: delete)
    }
}
