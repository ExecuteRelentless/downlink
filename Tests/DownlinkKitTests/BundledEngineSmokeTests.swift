import Foundation
import Testing
import DownlinkKit

/// The staged payload, run the way the app runs it: catches a prune that removed something
/// torlnk loads, a missing native prebuild, or a node slice that cannot start.
@Suite(.serialized, .enabled(if: StagedPayload.built, "run scripts/make-engine.sh first"))
struct BundledEngineSmokeTests {
    let dir: TempDir
    init() throws { dir = try TempDir() }

    var home: URL { FileManager.default.homeDirectoryForCurrentUser }
    var env: [String: String] { Tools.childEnvironment(node: StagedPayload.node, home: home, stateDir: dir.path("state")) }

    /// The node slices this Mac can run: its own, plus x86_64 under Rosetta.
    static var runnableArchs: [String] {
        let archs = (try? lipoArchs(StagedPayload.node)) ?? []
        return archs.filter { arch in
            arch == "arm64" ? Self.hostIsArm : (try? run("/usr/bin/arch", ["-x86_64", "/usr/bin/true"]).exitCode) == 0
        }
    }

    static var hostIsArm: Bool {
        var size = 0
        sysctlbyname("hw.optional.arm64", nil, &size, nil, 0)
        var value: Int32 = 0
        sysctlbyname("hw.optional.arm64", &value, &size, nil, 0)
        return value == 1
    }

    static func lipoArchs(_ binary: URL) throws -> [String] {
        try run("/usr/bin/lipo", ["-archs", binary.path]).stdoutText.split(separator: " ")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    /// Blocking on purpose: the trait above needs an answer before any test runs.
    static func run(_ tool: String, _ args: [String]) throws -> (exitCode: Int32, stdoutText: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = args
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    @Test func versionMatchesTheManifestOnEverySlice() async throws {
        let manifest = try EngineManifest.read(StagedPayload.engine)
        #expect(!Self.runnableArchs.isEmpty)
        for arch in Self.runnableArchs {
            let result = try await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/arch"),
                                                     ["-\(arch)", StagedPayload.node.path, StagedPayload.cli.path, "--version"],
                                                     environment: env, timeout: .seconds(30))
            #expect(result.exitCode == 0, "\(arch): \(result.outputTail)")
            #expect(SemVer(parsing: result.stdoutText)?.description == manifest.torlnk, "\(arch)")
        }
    }

    @Test func nativePrebuildsLoadOnEverySlice() async throws {
        let modules = StagedPayload.engine.appendingPathComponent("node_modules")
        for arch in Self.runnableArchs {
            for module in ["utp-native", "bufferutil", "utf-8-validate", "fs-native-extensions"] {
                let result = try await ProcessRunner.run(
                    URL(fileURLWithPath: "/usr/bin/arch"),
                    ["-\(arch)", StagedPayload.node.path, "-e", "require(process.argv[1])", modules.appendingPathComponent(module).path],
                    environment: env, timeout: .seconds(30))
                #expect(result.exitCode == 0, "\(module) on \(arch): \(result.outputTail)")
            }
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func serveIsHealthyWithNodeDatachannelPruned() async throws {
        let modules = StagedPayload.engine.appendingPathComponent("node_modules")
        let found = FileManager.default.enumerator(atPath: modules.path)?.contains { ($0 as? String)?.hasSuffix("/node-datachannel") == true }
        #expect(!FileManager.default.fileExists(atPath: modules.appendingPathComponent("node-datachannel").path))
        #expect(found == false)

        let engine = EngineProcess(config: EngineConfig(
            node: StagedPayload.node, cli: StagedPayload.cli, environment: env,
            downloadDir: dir.path("downloads"), pidFile: dir.path("engine.pid")))
        let endpoint = try await engine.start()
        let pid = await engine.enginePid
        defer { if let pid { kill(pid, SIGKILL) } }
        #expect(try await DownlinkAPI(endpoint: endpoint).health().ok)
        #expect(await engine.stop() == .exited(code: 0))
    }

    /// The patched engine says what it can do, and `engine.json` says the same.
    @Test(.timeLimit(.minutes(1)))
    func healthFeaturesMatchTheManifest() async throws {
        let manifest = try EngineManifest.read(StagedPayload.engine)
        #expect(manifest.features == ["file-selection"])
        let engine = EngineProcess(config: EngineConfig(
            node: StagedPayload.node, cli: StagedPayload.cli, environment: env,
            downloadDir: dir.path("downloads"), pidFile: dir.path("engine.pid")))
        let endpoint = try await engine.start()
        let pid = await engine.enginePid
        defer { if let pid { kill(pid, SIGKILL) } }
        #expect(try await DownlinkAPI(endpoint: endpoint).health().features == manifest.features)
        #expect(await engine.stop() == .exited(code: 0))
    }

    /// The updater's real self-test, on an engine known to be good, and with a wrong version.
    @Test(.timeLimit(.minutes(1)))
    func theUpdaterSelfTestPassesTheStagedEngine() async throws {
        let manifest = try EngineManifest.read(StagedPayload.engine)
        let version = try #require(SemVer(parsing: manifest.torlnk))
        #expect(await EngineSelfTest.run(node: StagedPayload.node, engine: StagedPayload.engine, version: version, home: home)
            == .passed(features: manifest.features ?? []))
        #expect(await EngineSelfTest.run(node: StagedPayload.node, engine: StagedPayload.engine, version: SemVer(9, 9, 9), home: home)
            == .failed("--version printed \(version), not 9.9.9"))
    }
}
