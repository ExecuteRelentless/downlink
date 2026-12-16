import Foundation
import Testing
import DownlinkKit

/// The engine the engine tests run: the payload `scripts/make-engine.sh` staged, laid out as
/// in the app bundle. Engine tests skip themselves when it has not been built.
enum StagedPayload {
    /// `${DOWNLINK_BUILD_CACHE:-~/Library/Caches/Downlink/build}/engine/current`.
    static var root: URL {
        let cache = ProcessInfo.processInfo.environment["DOWNLINK_BUILD_CACHE"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches/Downlink/build", isDirectory: true)
        return cache.appendingPathComponent("engine/current", isDirectory: true)
    }

    static var node: URL { root.appendingPathComponent("Helpers/node") }
    static var engine: URL { root.appendingPathComponent("Resources/engine", isDirectory: true) }
    static var npm: URL { root.appendingPathComponent("Resources/npm", isDirectory: true) }
    static var cli: URL { EngineLayout.cli(in: engine) }

    static var built: Bool {
        FileManager.default.isExecutableFile(atPath: node.path) && FileManager.default.fileExists(atPath: cli.path)
    }
}

/// The music tools staged by `scripts/make-music-tools.sh`.
enum StagedMusicTools {
    static var root: URL {
        let cache = ProcessInfo.processInfo.environment["DOWNLINK_BUILD_CACHE"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches/Downlink/build", isDirectory: true)
        return cache.appendingPathComponent("music-tools/current", isDirectory: true)
    }

    static var ytDlpOverride: URL? {
        overrideURL(in: ProcessInfo.processInfo.environment)
    }

    static func resolvedYtDlp(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        overrideURL(in: environment) ?? root.appendingPathComponent("Helpers/yt-dlp")
    }

    private static func overrideURL(in environment: [String: String]) -> URL? {
        guard let raw = environment["DOWNLINK_YTDLP"], !raw.isEmpty else { return nil }
        return URL(fileURLWithPath: raw).resolvingSymlinksInPath()
    }

    static var ytDlp: URL { resolvedYtDlp() }
    static var ffmpeg: URL { root.appendingPathComponent("Helpers/ffmpeg") }
    static var musicDir: URL { root.appendingPathComponent("Resources/music", isDirectory: true) }
    static var licensesDir: URL { root.appendingPathComponent("Resources/licenses", isDirectory: true) }

    static var built: Bool {
        FileManager.default.isExecutableFile(atPath: ytDlp.path) && FileManager.default.isExecutableFile(atPath: ffmpeg.path)
    }
}

enum InstalledTools {
    /// `DOWNLINK_TEST_TORLNK=<path>` runs the engine tests against that torlnk (say, the
    /// newest npm release installed into a temp prefix, as upstream-watch.sh does) instead of
    /// the staged one. Its node is `DOWNLINK_NODE`, else the staged node, else PATH's.
    static var testOverride: URL? {
        ProcessInfo.processInfo.environment["DOWNLINK_TEST_TORLNK"].map { URL(fileURLWithPath: $0).resolvingSymlinksInPath() }
    }

    static var node: URL? {
        if let explicit = ProcessInfo.processInfo.environment["DOWNLINK_NODE"] { return URL(fileURLWithPath: explicit) }
        if StagedPayload.built { return StagedPayload.node }
        let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
        return path.split(separator: ":").map { URL(fileURLWithPath: String($0)).appendingPathComponent("node") }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    static var cli: URL? { testOverride ?? (StagedPayload.built ? StagedPayload.cli : nil) }

    /// The engine folder holding that cli: `<engine>/node_modules/torlnk/dist/cli.cjs`.
    static var engine: URL? {
        cli.map { $0.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent() }
    }

    /// Cheap synchronous check for the suite trait; the tests resolve the real Tools async.
    static var available: Bool { cli != nil && node != nil }

    static func tools() async throws -> Tools {
        guard let node, let cli,
              let tools = await EngineProbe.tools(node: node, cli: cli, home: FileManager.default.homeDirectoryForCurrentUser,
                                                  stateDir: FileManager.default.temporaryDirectory)
        else { throw ToolsUnavailable() }
        return tools
    }

    struct ToolsUnavailable: Error {}
}

/// A sandbox for one engine: temp state and download dirs, never the user's.
struct EngineSandbox {
    let dir: TempDir
    let tools: Tools

    static func make() async throws -> EngineSandbox {
        EngineSandbox(dir: try TempDir(), tools: try await InstalledTools.tools())
    }

    var stateDir: URL { dir.path("state/engine") }
    var downloads: URL { dir.path("downloads") }
    var pidFile: URL { dir.path("state/engine.pid") }

    func config(downloadDir: URL? = nil) -> EngineConfig {
        EngineConfig(
            node: tools.node,
            cli: tools.cli,
            environment: tools.childEnvironment(home: FileManager.default.homeDirectoryForCurrentUser, stateDir: stateDir),
            downloadDir: downloadDir ?? downloads,
            pidFile: pidFile)
    }

    func engine(portPicker: @escaping @Sendable () throws -> UInt16 = FreePort.pick) -> EngineProcess {
        EngineProcess(config: config(), portPicker: portPicker)
    }
}

func isAlive(_ pid: pid_t) -> Bool { kill(pid, 0) == 0 }

func waitUntil(timeout: Duration = .seconds(10), _ condition: () async -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(50))
    }
    return await condition()
}
