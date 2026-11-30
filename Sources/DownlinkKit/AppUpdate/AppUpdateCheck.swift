import Foundation

/// What a verified manifest means for this copy of Downlink. Pure.
public enum AppUpdateCheck {
    public enum Outcome: Equatable, Sendable {
        case upToDate
        case offer(UpdateManifest)
        case needsNewerMacOS(UpdateManifest)
        /// Signed, but not something this app will act on.
        case invalid
    }

    public static let minimumSize: Int64 = 1_000_000
    public static let maximumSize: Int64 = 1_000_000_000

    /// The plan's checks 3 to 5 in order. Equal is up to date; lower is ignored, so a replayed
    /// old manifest never downgrades.
    public static func evaluate(_ manifest: UpdateManifest, running: SemVer, macOS: SemVer) -> Outcome {
        guard let version = strictVersion(manifest.version) else { return .invalid }
        guard version > running else { return .upToDate }
        guard manifest.dmg.name == "Downlink-\(manifest.version).dmg",
              (minimumSize...maximumSize).contains(manifest.dmg.size),
              let minOS = osVersion(manifest.minOS) else { return .invalid }
        guard minOS <= macOS else { return .needsNewerMacOS(manifest) }
        return .offer(manifest)
    }

    /// "1.2.1" and nothing else.
    public static func strictVersion(_ text: String) -> SemVer? {
        SemVer(parsing: text).flatMap { $0.description == text ? $0 : nil }
    }

    /// "16", "15.4" or "15.4.1".
    public static func osVersion(_ text: String) -> SemVer? {
        guard let match = text.wholeMatch(of: /(\d+)(?:\.(\d+))?(?:\.(\d+))?/), let major = Int(match.1) else { return nil }
        return SemVer(major, match.2.flatMap { Int($0) } ?? 0, match.3.flatMap { Int($0) } ?? 0)
    }

    public static var currentMacOS: SemVer {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return SemVer(v.majorVersion, v.minorVersion, v.patchVersion)
    }

    /// At most once every 24 hours while the toggle is on. A last check in the future (the
    /// clock was set back) counts as due.
    public static func isDue(lastCheck: Date?, autoCheck: Bool, now: Date = Date()) -> Bool {
        guard autoCheck else { return false }
        guard let lastCheck else { return true }
        let elapsed = now.timeIntervalSince(lastCheck)
        return elapsed < 0 || elapsed >= 24 * 3600
    }
}

/// Where `update.json` and the disk image come from. The DMG URL is built here, never read
/// from the manifest.
public struct AppUpdateFeed: Equatable, Sendable {
    public static let releases = URL(string: "https://github.com/ExecuteRelentless/downlink/releases")!

    /// `DOWNLINK_UPDATE_BASE`, for a rehearsal; the signature check still applies.
    public var base: URL?

    public init(base: URL?) { self.base = base }

    /// An https or file URL, else nil.
    public static func base(from text: String?) -> URL? {
        guard let text, let url = URL(string: text), ["https", "file"].contains(url.scheme?.lowercased()) else { return nil }
        return url
    }

    public var manifestURL: URL {
        base.map { $0.appendingPathComponent("update.json") }
            ?? Self.releases.appendingPathComponent("latest/download/update.json")
    }

    public func dmgURL(_ manifest: UpdateManifest) -> URL {
        base.map { $0.appendingPathComponent(manifest.dmg.name) }
            ?? Self.releases.appendingPathComponent("download/v\(manifest.version)/\(manifest.dmg.name)")
    }

    public func releasePage(_ version: String) -> URL {
        Self.releases.appendingPathComponent("tag/v\(version)")
    }
}
