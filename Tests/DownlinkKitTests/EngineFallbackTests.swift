import Foundation
import Testing
import DownlinkKit

/// What a fake engine does when started.
enum FakeBehaviour: Sendable {
    case healthy
    case unhealthy
    /// Becomes healthy, then exits at once (a crash on first use).
    case exitsAfterStart
    /// Healthy only when `data/queue.json` reads "old" (an older engine on newer state).
    case healthyOnOldState(URL)
}

/// Stands in for `EngineProcess` at the AppModel seam. Never spawns anything.
final class FakeEngine: EngineHandle, @unchecked Sendable {
    let events: AsyncStream<EngineEvent>
    private let sink: AsyncStream<EngineEvent>.Continuation
    let behaviour: FakeBehaviour

    init(_ behaviour: FakeBehaviour) {
        self.behaviour = behaviour
        (events, sink) = AsyncStream.makeStream(of: EngineEvent.self)
    }

    var stderrTail: String { get async { "fake engine log" } }

    func start() async throws -> Endpoint {
        switch behaviour {
        case .healthy: break
        case .unhealthy: throw EngineError.failedToStart(stderrTail: "boom")
        case .exitsAfterStart:
            Task { [sink] in
                try? await Task.sleep(for: .milliseconds(50))
                sink.yield(.exited(code: 1, stderrTail: "crashed"))
            }
        case .healthyOnOldState(let file):
            guard (try? String(contentsOf: file, encoding: .utf8)) == "old" else {
                throw EngineError.failedToStart(stderrTail: "cannot read newer state")
            }
        }
        return Endpoint(port: 9, token: "fake")
    }

    func stop() async -> StopOutcome { .exited(code: 0) }
}

/// The launch order's fallback, through AppModel, with engines that only pretend.
@MainActor
@Suite(.serialized) struct EngineFallbackTests {
    let dir: TempDir
    let defaults: UserDefaults
    var env: AppEnvironment {
        AppEnvironment(home: dir.url, stateRoot: dir.path("state"), defaultDownloadDir: dir.path("downloads"),
                       node: dir.path("Helpers/node"), bundledEngine: dir.path("Resources/engine"))
    }
    var store: EngineStore { EngineStore(root: env.engineUpdates) }
    var queueFile: URL { env.engineStateDir.appendingPathComponent("data/queue.json") }

    init() throws {
        dir = try TempDir()
        // An absolute path as the suite name keeps the plist inside the temp dir, never ~/Library/Preferences.
        defaults = UserDefaults(suiteName: dir.path("defaults").path)!
        try engineFolder("Resources/engine", "1.11.1")
    }


    func engineFolder(_ path: String, _ version: String, features: [String]? = nil) throws {
        try dir.file("\(path)/node_modules/torlnk/dist/cli.cjs", "")
        try EngineManifest(torlnk: version, node: "24.22.3", npm: "11.19.1", archs: ["arm64"], features: features)
            .write(to: dir.path(path))
    }

    func update(_ version: String) throws { try engineFolder("state/engine-updates/\(version)", version) }

    /// An AppModel whose engines behave per version, with the version probe reading the folder.
    func model(_ behaviours: [String: FakeBehaviour], probeFails: Set<String> = []) -> (AppModel, Starts) {
        let model = AppModel(environment: env, defaults: defaults)
        model.registryFetch = { throw URLError(.cancelled) }
        let starts = Starts()
        model.runner = EngineRunner(
            probe: { node, cli, _, _ in
                // <engine>/node_modules/torlnk/dist/cli.cjs
                let engine = cli.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                guard let version = EngineStore.candidate(at: engine, origin: .bundled)?.version,
                      !probeFails.contains(version.description) else { return nil }
                return Tools(node: node, cli: cli, torlnkVersion: version, nodeVersion: SemVer(24, 22, 3))
            },
            make: { config in
                let version = config.cli.pathComponents.first { SemVer(parsing: $0)?.description == $0 } ?? "1.11.1"
                starts.append(version)
                return FakeEngine(behaviours[version] ?? .healthy)
            })
        return (model, starts)
    }

    func finish(_ model: AppModel) async {
        await model.shutdown()
    }

    /// A patched bundle is never offered npm's torlink (it would be refused for lacking file
    /// picking); the new version is only named as coming with the next Downlink update.
    @Test(.timeLimit(.minutes(1)), arguments: [true, false])
    func aPatchedBundleWaitsForTheNextAppUpdate(patched: Bool) async throws {
        try engineFolder("Resources/engine", "1.12.0", features: patched ? [EngineFeature.fileSelection] : nil)
        let (model, _) = model([:])
        model.registryFetch = { Data(#"{"name":"torlnk","version":"1.13.0"}"#.utf8) }
        await model.locateTools()
        await model.checkForUpdate(force: true)
        #expect(model.availableUpdate == (patched ? nil : SemVer(1, 13, 0)))
        #expect(model.upcomingTorlnk == (patched ? SemVer(1, 13, 0) : nil))
        await finish(model)
    }

    @Test(.timeLimit(.minutes(1)))
    func anUpdateThatCannotStartIsRejectedOnceTheBundledEngineRuns() async throws {
        try update("1.12.0")
        let (model, starts) = model(["1.12.0": .unhealthy])
        await model.locateTools()
        #expect(starts.all == ["1.12.0", "1.11.1"])
        #expect(model.enginePhase == .running)
        guard case .ready(let tools) = model.toolPhase else { Issue.record("not ready"); return }
        #expect(tools.torlnkVersion == SemVer(1, 11, 1))
        #expect(store.rejected().keys.contains(SemVer(1, 12, 0)))
        #expect(store.installed().isEmpty, "the rejected install is deleted")
        #expect(model.fallbackNotice == "torlink 1.12.0 didn't start, so the app is using 1.11.1.")
        await finish(model)
    }

    @Test(.timeLimit(.minutes(1)))
    func whenTheFallbackFailsTooNothingIsRejectedAndTheFailedStateShows() async throws {
        try update("1.12.0")
        let (model, starts) = model(["1.12.0": .unhealthy, "1.11.1": .unhealthy])
        await model.locateTools()
        #expect(starts.all == ["1.12.0", "1.11.1"])
        guard case .failed = model.enginePhase else { Issue.record("expected failed, got \(model.enginePhase)"); return }
        #expect(store.rejected().isEmpty)
        #expect(store.installed().count == 1)
        #expect(model.fallbackNotice == nil)
        await finish(model)
    }

    @Test(.timeLimit(.minutes(1)))
    func aBundledEngineThatFailsShowsTheFailedState() async throws {
        let (model, _) = model(["1.11.1": .unhealthy])
        await model.locateTools()
        #expect(model.enginePhase == .failed(message: "The download engine didn't start.", stderrTail: "fake engine log"))
        await finish(model)
    }

    @Test(.timeLimit(.minutes(1)))
    func anUpdateThatExitsRightAfterItsFirstStartFallsBack() async throws {
        try update("1.12.0")
        let (model, starts) = model(["1.12.0": .exitsAfterStart])
        await model.locateTools()
        #expect(await waitFor(.seconds(5)) { starts.all == ["1.12.0", "1.11.1"] && model.enginePhase == .running })
        #expect(await waitFor(.seconds(5)) { store.rejected().keys.contains(SemVer(1, 12, 0)) })
        await finish(model)
    }

    @Test(.timeLimit(.minutes(1)))
    func aNewerEnginesFirstStartBacksUpStateThatTheFallbackCanRestore() async throws {
        try dir.file("state/engine/data/queue.json", "old")
        // The bundled engine ran last time; now 1.12.0 is about to start for the first time.
        let (first, _) = model([:])
        await first.locateTools()
        await first.shutdown()
        try update("1.12.0")
        let (second, _) = model([:])
        await second.locateTools()
        #expect(try String(contentsOf: env.engineBackups.appendingPathComponent("1.11.1/queue.json"), encoding: .utf8) == "old")
        await second.shutdown()

        // 1.12.0 rewrote the state, then broke. 1.11.1 cannot read the new state; the backup lets it start.
        try "new".write(to: queueFile, atomically: true, encoding: .utf8)
        let (third, starts) = model(["1.12.0": .unhealthy, "1.11.1": .healthyOnOldState(queueFile)])
        await third.locateTools()
        #expect(starts.all == ["1.12.0", "1.11.1", "1.11.1"])
        #expect(third.enginePhase == .running)
        #expect(try String(contentsOf: queueFile, encoding: .utf8) == "old")
        await finish(third)
    }
}

extension EngineFallbackTests {
    // Review findings.

    @Test(.timeLimit(.minutes(1)))
    func overlappingLaunchesNeverRejectAHealthyUpdate() async throws {
        try update("1.12.0")
        let (model, _) = model([:])
        async let first: Void = model.locateTools()
        async let second: Void = model.locateTools()
        _ = await (first, second)
        #expect(model.enginePhase == .running)
        #expect(model.activeEngine?.version == SemVer(1, 12, 0))
        #expect(store.rejected().isEmpty)
        #expect(store.installed().count == 1)
        await finish(model)
    }

    @Test(.timeLimit(.minutes(1)))
    func unfinishedInstallsAreSweptOnlyAtLaunchNeverUnderARunningUpdate() async throws {
        try dir.file("state/engine-updates/.staging-old/x", "x")
        let (model, _) = model([:])
        await model.locateTools()
        #expect(!FileManager.default.fileExists(atPath: dir.path("state/engine-updates/.staging-old").path))
        try dir.file("state/engine-updates/.staging-live/x", "x")
        await model.restartEngine()
        #expect(FileManager.default.fileExists(atPath: dir.path("state/engine-updates/.staging-live").path))
        await finish(model)
    }

    @Test(.timeLimit(.minutes(1)))
    func theBackupIsRestoredOnlyWhenANewerEngineRanOnTheState() async throws {
        // The bundled engine ran last; an old backup is lying around.
        let (first, _) = model([:])
        await first.locateTools()
        await first.shutdown()
        try dir.file("state/engine-backups/1.11.1/queue.json", "old")
        try dir.file("state/engine/data/queue.json", "new")
        // 1.12.0 cannot even print its version, so nothing newer ever wrote the state.
        try update("1.12.0")
        let (second, _) = model(["1.11.1": .healthyOnOldState(queueFile)], probeFails: ["1.12.0"])
        await second.locateTools()
        #expect(try String(contentsOf: queueFile, encoding: .utf8) == "new", "months-old state must not replace today's")
        await finish(second)
    }

    @Test(.timeLimit(.minutes(1)))
    func anUpdateThatRanBeforeIsNotRejectedForOneEarlyExit() async throws {
        try update("1.12.0")
        let (first, _) = model([:])
        await first.locateTools()
        #expect(first.activeEngine?.version == SemVer(1, 12, 0))
        await first.shutdown()

        let (second, starts) = model(["1.12.0": .exitsAfterStart])
        await second.locateTools()
        try await Task.sleep(for: .milliseconds(500))
        #expect(!starts.all.contains("1.11.1"), "not its first start: the usual restart, no fallback")
        #expect(store.rejected().isEmpty)
        await finish(second)
    }
}

final class Starts: @unchecked Sendable {
    private let lock = NSLock()
    private var versions: [String] = []
    func append(_ v: String) { lock.withLock { versions.append(v) } }
    var all: [String] { lock.withLock { versions } }
}
