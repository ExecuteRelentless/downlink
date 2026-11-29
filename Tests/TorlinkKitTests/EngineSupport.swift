import Foundation
import Testing
import TorlinkKit

/// The installed torlnk, found the way the app finds it (no login-shell probe). Engine tests
/// skip themselves when it is not there.
enum InstalledTools {
    /// `TORLINK_MAC_TEST_TORLNK=<path>` runs the engine tests against that torlnk (say, the
    /// newest npm release installed into a temp prefix) instead of the one ToolLocator finds.
    static var testOverride: URL? {
        ProcessInfo.processInfo.environment["TORLINK_MAC_TEST_TORLNK"].map(URL.init(fileURLWithPath:))
    }

    /// Cheap synchronous check for the suite trait; the tests resolve the real Tools async.
    static var available: Bool {
        let candidates = testOverride.map { [$0] }
            ?? ToolLocator.defaultSystemDirs.map { $0.appendingPathComponent("torlnk") }
        return candidates.contains { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    static func tools() async throws -> Tools {
        let status = await ToolLocator.locate(
            home: FileManager.default.homeDirectoryForCurrentUser, override: testOverride, shellProbe: nil)
        guard case .ready(let tools) = status else { throw ToolsUnavailable(status: status) }
        return tools
    }

    struct ToolsUnavailable: Error { let status: ToolStatus }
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
