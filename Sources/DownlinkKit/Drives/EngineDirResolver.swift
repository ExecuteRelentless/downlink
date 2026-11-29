import Foundation

public struct EngineDirChoice: Equatable, Sendable {
    public var dir: URL
    /// The default folder's drive isn't connected, so the built-in folder is used: say so.
    public var defaultUnavailable: Bool

    public init(dir: URL, defaultUnavailable: Bool) {
        (self.dir, self.defaultUnavailable) = (dir, defaultUnavailable)
    }
}

/// Picks the engine's `--to` before every spawn. The engine keeps its folder until an add
/// needs another, so the last one wins while its drive is there.
public enum EngineDirResolver {
    public static func resolve(last: URL?, default chosen: URL, fallback: URL, mounted: [String]) -> EngineDirChoice {
        if let last, isReachable(last.path, mounted: mounted) { return EngineDirChoice(dir: last, defaultUnavailable: false) }
        if isReachable(chosen.path, mounted: mounted) { return EngineDirChoice(dir: chosen, defaultUnavailable: false) }
        return EngineDirChoice(dir: fallback, defaultUnavailable: true)
    }

    /// A path under /Volumes needs its mount; anything else is on the boot disk. (A share
    /// mounted on a folder of its own outside /Volumes is not detected here.)
    public static func isReachable(_ path: String, mounted: [String]) -> Bool {
        guard path == "/Volumes" || path.hasPrefix("/Volumes/") else { return true }
        return mounted.contains { $0 != "/" && DestinationClassifier.below(path, $0) != nil }
    }
}
