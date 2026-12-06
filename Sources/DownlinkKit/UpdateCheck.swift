import Foundation

/// The registry's newest torlnk and the Node range it asks for.
public struct LatestRelease: Equatable, Sendable {
    public var version: SemVer
    /// `engines.node`, when the release declares one.
    public var nodeRange: String?

    public init(version: SemVer, nodeRange: String?) {
        self.version = version
        self.nodeRange = nodeRange
    }
}

/// The outcome of `UpdateCheck.offer`.
public enum TorlnkOffer: Equatable, Sendable {
    /// Nothing newer, or a newer one already turned down.
    case nothing
    /// Offer the Update button.
    case install(SemVer)
    /// Out on npm, but it arrives with the next Downlink update.
    case withNextApp(SemVer)
}

/// Is a newer torlnk on npm? Search sources are compiled into the CLI, so updating torlnk is
/// how new sources reach the app.
public enum UpdateCheck {
    public static let registryURL = URL(string: "https://registry.npmjs.org/torlnk/latest")!

    public static func isNewer(_ latest: String, than installed: SemVer) -> Bool {
        SemVer(parsing: latest).map { $0 > installed } ?? false
    }

    /// What to do with the newest torlnk the registry named. A bundled engine with features of
    /// its own (the file picking patch) is newer than any npm release can be, so new torlink
    /// reaches it only with a Downlink update; offering npm's would only end in a refusal.
    public static func offer(latestKnown: SemVer?, installed: SemVer, rejected: Set<SemVer>, bundledFeatures: [String]) -> TorlnkOffer {
        guard let latest = latestKnown, latest > installed else { return .nothing }
        if !bundledFeatures.isEmpty { return .withNextApp(latest) }
        return rejected.contains(latest) ? .nothing : .install(latest)
    }

    /// At most once every 24 hours.
    public static func isDue(lastCheck: Date?, now: Date = Date()) -> Bool {
        guard let lastCheck else { return true }
        return now.timeIntervalSince(lastCheck) >= 24 * 3600
    }

    /// The registry's latest release when it is newer than `installed`, else nil (also on any
    /// network or parse failure: the check is a courtesy, never an error).
    public static func latest(installed: SemVer, fetch: @Sendable () async throws -> Data = fetchRegistry) async -> LatestRelease? {
        guard let data = try? await fetch(),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let version = object["version"] as? String,
              isNewer(version, than: installed),
              let semver = SemVer(parsing: version) else { return nil }
        let range = (object["engines"] as? [String: Any])?["node"] as? String
        return LatestRelease(version: semver, nodeRange: range)
    }

    @Sendable public static func fetchRegistry() async throws -> Data {
        var request = URLRequest(url: registryURL, timeoutInterval: 15)
        request.setValue("Downlink-mac", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return data
    }
}
