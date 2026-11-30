import Foundation

/// Can the bundled Node run a release, going by its `engines.node`?
public enum NodeGate {
    /// False only for a plain `>=X[.Y[.Z]]` above `node`. Any other range, or none, passes on
    /// to the self-test, which is the real check.
    public static func allows(_ range: String?, node: SemVer) -> Bool {
        guard let range, let match = range.wholeMatch(of: /\s*>=\s*v?(\d+)(?:\.(\d+))?(?:\.(\d+))?\s*/) else { return true }
        let minimum = SemVer(Int(match.1) ?? 0, match.2.flatMap { Int($0) } ?? 0, match.3.flatMap { Int($0) } ?? 0)
        return node >= minimum
    }
}

/// What the self-test found: the features the staged engine's `/health` reported, or why it
/// failed.
public enum SelfTestResult: Equatable, Sendable {
    case passed(features: [String])
    case failed(String)
}

public enum InstallOutcome: Equatable, Sendable {
    case installed(EngineCandidate)
    /// Nothing changed (npm failed, offline, no space): Try Again may work.
    case failed(tail: String)
    /// This version does not run here; it is recorded and not offered again.
    case rejected(reason: String)
    /// The release asks for a newer Node than this app carries.
    case needsNewerApp
}

/// Installs one torlnk version with the bundled npm into `engine-updates/`, from the Update
/// button only: stage, npm install the exact version, check what landed, self-test, promote.
public struct UpdateInstaller: Sendable {
    /// Runs the staged engine (`node`, the engine folder, the expected version).
    public typealias SelfTest = @Sendable (_ node: URL, _ engine: URL, _ version: SemVer) async -> SelfTestResult

    public static let registry = "https://registry.npmjs.org/"
    public static let requiredSpace: Int64 = 300_000_000

    let node: URL
    let npm: URL
    let store: EngineStore
    let cache: URL
    let home: URL
    /// The bundled engine's manifest: the Node, npm and archs every update runs with.
    let base: EngineManifest
    let selfTest: SelfTest
    let timeout: Duration

    public init(node: URL, npm: URL, store: EngineStore, cache: URL, home: URL, base: EngineManifest,
                selfTest: @escaping SelfTest, timeout: Duration = .seconds(300)) {
        self.node = node
        self.npm = npm
        self.store = store
        self.cache = cache
        self.home = home
        self.base = base
        self.selfTest = selfTest
        self.timeout = timeout
    }

    /// npm with no user or global config (npm refuses /dev/null for both, so the global one
    /// is a path that never exists), the public registry and an app-owned cache.
    func arguments(_ version: SemVer, prefix: URL) -> [String] {
        [npm.appendingPathComponent("bin/npm-cli.js").path, "install", "torlnk@\(version)", "--prefix", prefix.path,
         "--save-exact", "--ignore-scripts", "--omit=dev", "--no-audit", "--no-fund", "--no-update-notifier",
         "--userconfig", "/dev/null", "--globalconfig", prefix.appendingPathComponent(".no-globalconfig").path,
         "--registry", Self.registry, "--cache", cache.path]
    }

    var environment: [String: String] {
        let process = ProcessInfo.processInfo.environment
        var env = ["PATH": node.deletingLastPathComponent().path + ":/usr/bin:/bin", "HOME": home.path,
                   "TMPDIR": process["TMPDIR"] ?? NSTemporaryDirectory()]
        if let lang = process["LANG"] { env["LANG"] = lang }
        return env
    }

    public func install(_ version: SemVer, nodeRange: String?) async -> InstallOutcome {
        guard version >= EngineResolver.minimumTorlnk else {
            return .rejected(reason: "torlink \(version) is older than this app supports.")
        }
        if let bundledNode = SemVer(parsing: base.node), !NodeGate.allows(nodeRange, node: bundledNode) { return .needsNewerApp }
        do {
            try FileManager.default.createDirectory(at: store.root, withIntermediateDirectories: true)
        } catch {
            return .failed(tail: error.localizedDescription)
        }
        if let free = try? store.root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage, free < Self.requiredSpace {
            return .failed(tail: "There isn't enough free space to update torlink (it needs about 300 MB).")
        }
        guard let staging = try? store.makeStaging() else { return .failed(tail: "Couldn't create a folder for the update.") }
        let outcome = await install(version, into: staging)
        if case .installed = outcome {} else { try? FileManager.default.removeItem(at: staging) }
        try? FileManager.default.removeItem(at: cache)
        return outcome
    }

    private func install(_ version: SemVer, into staging: URL) async -> InstallOutcome {
        let result: ProcessResult
        do {
            result = try await ProcessRunner.run(node, arguments(version, prefix: staging), environment: environment,
                                                 currentDirectory: staging, timeout: timeout)
        } catch is CancellationError {
            return .failed(tail: "The update was cancelled.")
        } catch {
            return .failed(tail: "npm could not be started: \(error.localizedDescription)")
        }
        if result.timedOut { return .failed(tail: "npm took longer than five minutes.\n" + result.outputTail) }
        guard result.exitCode == 0 else { return .failed(tail: result.outputTail) }

        guard let landed = EngineStore.packageVersion(staging) else { return .failed(tail: "npm finished without installing torlnk.") }
        guard landed == version else { return .failed(tail: "npm installed torlnk \(landed) instead of \(version).") }

        let check = await selfTest(node, staging, version)
        // A Cancel during the check makes it fail; that says nothing about the version.
        if Task.isCancelled { return .failed(tail: "The update was cancelled.") }
        let features: [String]
        switch check {
        case .failed(let reason):
            try? store.reject(version, reason: reason)
            return .rejected(reason: reason)
        case .passed(let found):
            features = found
        }
        let missing = (base.features ?? []).filter { !features.contains($0) }
        if !missing.isEmpty {
            let reason = Self.missingFeatures(missing, version: version, kept: base.torlnk)
            try? store.reject(version, reason: reason)
            return .rejected(reason: reason)
        }
        do {
            try EngineManifest(torlnk: version.description, node: base.node, npm: base.npm, archs: base.archs,
                               features: features.isEmpty ? nil : features).write(to: staging)
            return .installed(try store.promote(staging, version: version))
        } catch {
            return .failed(tail: error.localizedDescription)
        }
    }
}

extension UpdateInstaller {
    /// Why a release that lacks a bundled engine's feature is held back.
    static func missingFeatures(_ missing: [String], version: SemVer, kept: String) -> String {
        let what = missing == [EngineFeature.fileSelection] ? "file picking" : missing.joined(separator: ", ")
        return "torlink \(version) doesn't include \(what) yet, so \(AppInfo.name) kept \(kept). A \(AppInfo.name) update will bring it."
    }
}

/// The real self-test: `--version` prints the version, then `serve` reaches /health in a
/// throwaway state folder (its features are the result) and stops. No torrent is added, so
/// nothing touches the network.
public enum EngineSelfTest {
    public static func run(node: URL, engine: URL, version: SemVer, home: URL) async -> SelfTestResult {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("downlink-selftest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let cli = EngineLayout.cli(in: engine)
        let env = Tools.childEnvironment(node: node, home: home, stateDir: dir.appendingPathComponent("state", isDirectory: true))
        guard let printed = await EngineProbe.torlnkVersion(node: node, cli: cli, environment: env) else {
            return .failed("--version did not answer")
        }
        guard printed == version else { return .failed("--version printed \(printed), not \(version)") }
        let engine = EngineProcess(config: EngineConfig(
            node: node, cli: cli, environment: env,
            downloadDir: dir.appendingPathComponent("downloads", isDirectory: true),
            pidFile: dir.appendingPathComponent("engine.pid")))
        let features: [String]
        do {
            let endpoint = try await engine.start()
            guard let health = try? await DownlinkAPI(endpoint: endpoint).health() else {
                _ = await engine.stop()
                return .failed("serve did not answer /health")
            }
            features = health.features ?? []
        } catch {
            return .failed("serve did not become healthy")
        }
        _ = await engine.stop()
        return .passed(features: features)
    }
}
