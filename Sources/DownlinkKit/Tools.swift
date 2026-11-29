import Foundation

/// One runnable engine: the node binary and the torlnk `cli.cjs` it runs.
public struct Tools: Equatable, Sendable {
    public var node: URL
    public var cli: URL
    public var torlnkVersion: SemVer
    public var nodeVersion: SemVer

    public init(node: URL, cli: URL, torlnkVersion: SemVer, nodeVersion: SemVer) {
        self.node = node
        self.cli = cli
        self.torlnkVersion = torlnkVersion
        self.nodeVersion = nodeVersion
    }
}

extension Tools {
    /// The environment every torlnk child gets, the version probe included: node's folder on
    /// PATH, app-owned state, no update check, and no WebRTC (node-datachannel burns a core
    /// while idle, upstream #119).
    public static func childEnvironment(node: URL, home: URL, stateDir: URL) -> [String: String] {
        let process = ProcessInfo.processInfo.environment
        var env: [String: String] = [
            "PATH": [node.deletingLastPathComponent().path, "/usr/bin", "/bin"].joined(separator: ":"),
            "HOME": home.path,
            "TMPDIR": process["TMPDIR"] ?? NSTemporaryDirectory(),
            "TORLINK_STATE_DIR": stateDir.path,
            "TORLINK_NO_UPDATE_CHECK": "1",
            "TORLINK_NO_WEBRTC": "1",
        ]
        if let lang = process["LANG"] { env["LANG"] = lang }
        return env
    }

    public func childEnvironment(home: URL, stateDir: URL) -> [String: String] {
        Self.childEnvironment(node: node, home: home, stateDir: stateDir)
    }
}

public enum EngineLayout {
    /// Where an engine folder (bundled, updated or a developer's) keeps the cli.
    public static func cli(in engine: URL) -> URL {
        engine.appendingPathComponent("node_modules/torlnk/dist/cli.cjs")
    }
}

/// Asks an engine what it is, by running it.
public enum EngineProbe {
    /// Both versions, or nil when node or the cli cannot answer.
    public static func tools(node: URL, cli: URL, home: URL, stateDir: URL) async -> Tools? {
        guard let nodeVersion = await nodeVersion(node) else { return nil }
        let env = Tools.childEnvironment(node: node, home: home, stateDir: stateDir)
        guard let torlnkVersion = await torlnkVersion(node: node, cli: cli, environment: env) else { return nil }
        return Tools(node: node, cli: cli, torlnkVersion: torlnkVersion, nodeVersion: nodeVersion)
    }

    public static func nodeVersion(_ node: URL) async -> SemVer? {
        await version(node, ["--version"], environment: ["PATH": "/usr/bin:/bin"])
    }

    /// `node <cli> --version`, which loads torlnk's whole module graph.
    public static func torlnkVersion(node: URL, cli: URL, environment: [String: String]) async -> SemVer? {
        await version(node, [cli.path, "--version"], environment: environment)
    }

    private static func version(_ executable: URL, _ arguments: [String], environment: [String: String]) async -> SemVer? {
        guard FileManager.default.isExecutableFile(atPath: executable.path),
              // Generous: the first run of a downloaded app waits for macOS to scan node.
              let result = try? await ProcessRunner.run(executable, arguments, environment: environment, timeout: .seconds(60)),
              result.exitCode == 0 else { return nil }
        return SemVer(parsing: result.stdoutText)
    }
}
