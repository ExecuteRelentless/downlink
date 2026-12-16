import CryptoKit
import Foundation

public struct YtDlpCandidate: Equatable, Sendable {
    public enum Origin: Equatable, Sendable { case bundled, update }

    public var version: YtDlpVersion
    public var executable: URL
    public var origin: Origin

    public init(version: YtDlpVersion, executable: URL, origin: Origin) {
        self.version = version
        self.executable = executable
        self.origin = origin
    }
}

public struct YtDlpResolution: Equatable, Sendable {
    public var order: [YtDlpCandidate]
    public var delete: [YtDlpCandidate]
}

public enum YtDlpResolver {
    public static func resolve(
        bundled: YtDlpCandidate?,
        updates: [YtDlpCandidate],
        rejected: Set<YtDlpVersion>
    ) -> YtDlpResolution {
        let usable: (YtDlpCandidate) -> Bool = { update in
            !rejected.contains(update.version) && bundled.map { update.version > $0.version } ?? true
        }
        let sorted = updates.sorted { $0.version > $1.version }
        let kept = Array(sorted.filter(usable).prefix(2))
        let delete = sorted.filter { !kept.contains($0) }
        return YtDlpResolution(order: kept + (bundled.map { [$0] } ?? []), delete: delete)
    }
}

private struct YtDlpInstallManifest: Codable, Equatable {
    var version: String
}

/// Manages `yt-dlp-updates/<version>/yt-dlp` and `rejected.json`.
public struct YtDlpStore: Sendable {
    public let root: URL

    public init(root: URL) { self.root = root }

    var rejectedFile: URL { root.appendingPathComponent("rejected.json") }

    public func installed() -> [YtDlpCandidate] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return names.sorted().compactMap { name in
            guard let version = YtDlpVersion(parsing: name), version.description == name else { return nil }
            let dir = root.appendingPathComponent(name, isDirectory: true)
            let bin = dir.appendingPathComponent("yt-dlp")
            guard let data = try? Data(contentsOf: dir.appendingPathComponent("yt-dlp.json")),
                  let manifest = try? JSONDecoder().decode(YtDlpInstallManifest.self, from: data),
                  manifest.version == name,
                  FileManager.default.isExecutableFile(atPath: bin.path) else { return nil }
            return YtDlpCandidate(version: version, executable: bin, origin: .update)
        }
    }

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

    @discardableResult
    public func promote(_ staging: URL, version: YtDlpVersion) throws -> YtDlpCandidate {
        let bin = staging.appendingPathComponent("yt-dlp")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.path)
        let manifest = YtDlpInstallManifest(version: version.description)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(manifest).write(to: staging.appendingPathComponent("yt-dlp.json"), options: .atomic)

        let target = root.appendingPathComponent(version.description, isDirectory: true)
        if FileManager.default.fileExists(atPath: target.path) {
            _ = try FileManager.default.replaceItemAt(target, withItemAt: staging)
        } else {
            try FileManager.default.moveItem(at: staging, to: target)
        }
        return YtDlpCandidate(version: version, executable: target.appendingPathComponent("yt-dlp"), origin: .update)
    }

    public func remove(_ version: YtDlpVersion) {
        try? FileManager.default.removeItem(at: root.appendingPathComponent(version.description))
    }

    public func rejected() -> [YtDlpVersion: String] {
        guard let data = try? Data(contentsOf: rejectedFile),
              let map = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        return Dictionary(map.compactMap { key, reason in
            YtDlpVersion(parsing: key).map { ($0, reason) }
        }) { first, _ in first }
    }

    public func reject(_ version: YtDlpVersion, reason: String) throws {
        var map = Dictionary(uniqueKeysWithValues: rejected().map { ($0.key.description, $0.value) })
        map[version.description] = reason
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(map).write(to: rejectedFile, options: .atomic)
    }
}

public struct YtDlpLatestRelease: Equatable, Sendable {
    public var version: YtDlpVersion
    public var binaryURL: URL
    public var sumsURL: URL

    public init(version: YtDlpVersion, binaryURL: URL, sumsURL: URL) {
        self.version = version
        self.binaryURL = binaryURL
        self.sumsURL = sumsURL
    }
}

public enum YtDlpUpdateCheck {
    public static let releaseURL = URL(string: "https://api.github.com/repos/yt-dlp/yt-dlp/releases/latest")!

    public static func isDue(lastCheck: Date?, now: Date = Date()) -> Bool {
        guard let lastCheck else { return true }
        return now.timeIntervalSince(lastCheck) >= 24 * 3600
    }

    public static func parseRelease(_ data: Data) -> YtDlpLatestRelease? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = json["tag_name"] as? String,
              let version = YtDlpVersion(parsing: tag),
              let assets = json["assets"] as? [[String: Any]] else {
            return nil
        }
        var binaryURL: URL?
        var sumsURL: URL?
        for asset in assets {
            guard let name = asset["name"] as? String,
                  let raw = asset["browser_download_url"] as? String,
                  let url = URL(string: raw) else { continue }
            if name == "yt-dlp_macos" { binaryURL = url }
            if name == "SHA2-256SUMS" { sumsURL = url }
        }
        guard let binaryURL, let sumsURL else { return nil }
        return YtDlpLatestRelease(version: version, binaryURL: binaryURL, sumsURL: sumsURL)
    }

    public static func latest(
        installed: YtDlpVersion,
        fetch: @Sendable () async throws -> Data = fetchRelease
    ) async -> YtDlpLatestRelease? {
        guard let data = try? await fetch(),
              let release = parseRelease(data),
              release.version > installed else {
            return nil
        }
        return release
    }

    @Sendable public static func fetchRelease() async throws -> Data {
        var request = URLRequest(url: releaseURL, timeoutInterval: 15)
        request.setValue("Downlink-mac", forHTTPHeaderField: "User-Agent")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return data
    }
}

public enum YtDlpInstallOutcome: Equatable, Sendable {
    case installed(YtDlpCandidate)
    case failed(String)
    case rejected(reason: String)
}

public struct YtDlpUpdateInstaller: Sendable {
    public typealias Download = @Sendable (URL) async throws -> Data
    /// Returns nil when the executable passes self-test, or a failure reason string.
    public typealias SelfTest = @Sendable (_ executable: URL, _ expected: YtDlpVersion) async -> String?

    let store: YtDlpStore
    let download: Download
    let selfTest: SelfTest

    public init(
        store: YtDlpStore,
        download: @escaping Download = Self.defaultDownload,
        selfTest: @escaping SelfTest = Self.defaultSelfTest
    ) {
        self.store = store
        self.download = download
        self.selfTest = selfTest
    }

    public static func parseSHA256Sums(_ text: String, assetName: String = "yt-dlp_macos") -> String? {
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(whereSeparator: \.isWhitespace)
            guard parts.count >= 2 else { continue }
            let name = parts[1].hasPrefix("*") ? String(parts[1].dropFirst()) : String(parts[1])
            if name == assetName, parts[0].count == 64 {
                return String(parts[0]).lowercased()
            }
        }
        return nil
    }

    public func install(_ release: YtDlpLatestRelease) async -> YtDlpInstallOutcome {
        do {
            try FileManager.default.createDirectory(at: store.root, withIntermediateDirectories: true)
            let staging = try store.makeStaging()
            defer { try? FileManager.default.removeItem(at: staging) }

            let sumsData = try await download(release.sumsURL)
            try Task.checkCancellation()
            guard let expectedHash = Self.parseSHA256Sums(String(decoding: sumsData, as: UTF8.self)) else {
                return .failed("Release checksums didn't list yt-dlp_macos.")
            }

            let binaryData = try await download(release.binaryURL)
            try Task.checkCancellation()
            let actualHash = SHA256.hash(data: binaryData).map { String(format: "%02x", $0) }.joined()
            guard actualHash == expectedHash else {
                return .failed("Downloaded yt-dlp didn't match its SHA-256 checksum.")
            }

            let binURL = staging.appendingPathComponent("yt-dlp")
            try binaryData.write(to: binURL, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binURL.path)

            if let failure = await selfTest(binURL, release.version) {
                if Task.isCancelled { return .failed("The yt-dlp update was cancelled.") }
                try? store.reject(release.version, reason: failure)
                return .rejected(reason: failure)
            }
            if Task.isCancelled { return .failed("The yt-dlp update was cancelled.") }

            return .installed(try store.promote(staging, version: release.version))
        } catch is CancellationError {
            return .failed("The yt-dlp update was cancelled.")
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    @Sendable public static func defaultDownload(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url, timeoutInterval: 120)
        request.setValue("Downlink-mac", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return data
    }

    @Sendable public static func defaultSelfTest(_ executable: URL, _ expected: YtDlpVersion) async -> String? {
        guard let version = await MusicToolProbe.ytDlpVersion(executable) else {
            return "yt-dlp --version did not answer"
        }
        guard version == expected else {
            return "yt-dlp --version printed \(version), not \(expected)"
        }
        guard let help = try? await ProcessRunner.run(
            executable,
            ["--help"],
            environment: ["PATH": "/usr/bin:/bin"],
            timeout: .seconds(15)
        ), help.exitCode == 0 else {
            return "yt-dlp --help exited with an error"
        }
        return nil
    }
}
