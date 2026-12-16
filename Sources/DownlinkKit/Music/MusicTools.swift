import Foundation

/// `music-tools.json` bundled under `Contents/Resources/music/` (or staged by `make-music-tools.sh`).
public struct MusicToolsManifest: Codable, Equatable, Sendable {
    public var ytDlp: String
    public var ffmpeg: String
    public var lame: String
    public var archs: [String]

    public init(ytDlp: String, ffmpeg: String, lame: String, archs: [String]) {
        self.ytDlp = ytDlp
        self.ffmpeg = ffmpeg
        self.lame = lame
        self.archs = archs
    }

    public static let fileName = "music-tools.json"

    public static func read(_ musicDir: URL) throws -> MusicToolsManifest {
        try JSONDecoder().decode(
            MusicToolsManifest.self,
            from: Data(contentsOf: musicDir.appendingPathComponent(fileName))
        )
    }

    public func write(to musicDir: URL) throws {
        try FileManager.default.createDirectory(at: musicDir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(self).write(to: musicDir.appendingPathComponent(Self.fileName), options: .atomic)
    }
}

/// CalVer/dotted-number version comparison for `yt-dlp` releases (e.g. `2026.12.12` or `2026.12.12.1`).
public struct YtDlpVersion: Comparable, Hashable, Codable, Sendable, CustomStringConvertible {
    public var parts: [Int]
    public var description: String { parts.map(String.init).joined(separator: ".") }

    public init?(parsing text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let match = trimmed.firstMatch(of: /(\d{4}(?:\.\d+){2,3})/) else { return nil }
        let components = match.1.split(separator: ".").compactMap { Int($0) }
        guard components.count >= 3 else { return nil }
        self.parts = components
    }

    public init(_ parts: Int...) {
        self.parts = parts
    }

    public static func < (lhs: YtDlpVersion, rhs: YtDlpVersion) -> Bool {
        let count = max(lhs.parts.count, rhs.parts.count)
        for i in 0..<count {
            let a = i < lhs.parts.count ? lhs.parts[i] : 0
            let b = i < rhs.parts.count ? rhs.parts[i] : 0
            if a != b { return a < b }
        }
        return false
    }
}

/// Resolved executables needed by Music downloads.
public struct MusicTools: Equatable, Sendable {
    public var ytDlp: URL
    public var ffmpeg: URL
    public var node: URL?
    public var ytDlpVersion: YtDlpVersion?
    public var ffmpegVersion: String?

    public init(ytDlp: URL, ffmpeg: URL, node: URL? = nil, ytDlpVersion: YtDlpVersion? = nil, ffmpegVersion: String? = nil) {
        self.ytDlp = ytDlp
        self.ffmpeg = ffmpeg
        self.node = node
        self.ytDlpVersion = ytDlpVersion
        self.ffmpegVersion = ffmpegVersion
    }
}

public enum MusicToolProbe {
    public static func ytDlpVersion(_ executable: URL) async -> YtDlpVersion? {
        guard FileManager.default.isExecutableFile(atPath: executable.path),
              let result = try? await ProcessRunner.run(executable, ["--version"], environment: ["PATH": "/usr/bin:/bin"], timeout: .seconds(30)),
              result.exitCode == 0 else {
            return nil
        }
        return YtDlpVersion(parsing: result.stdoutText)
    }

    public static func ffmpegVersion(_ executable: URL) async -> String? {
        guard FileManager.default.isExecutableFile(atPath: executable.path),
              let result = try? await ProcessRunner.run(executable, ["-version"], environment: ["PATH": "/usr/bin:/bin"], timeout: .seconds(15)),
              result.exitCode == 0 else {
            return nil
        }
        let firstLine = result.stdoutText.split(separator: "\n").first.map(String.init) ?? ""
        if let match = firstLine.firstMatch(of: /ffmpeg version (\S+)/) {
            return String(match.1)
        }
        return firstLine.isEmpty ? nil : firstLine
    }
}
