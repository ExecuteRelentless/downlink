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

public enum ToolStatus: Equatable, Sendable {
    case ready(Tools)
    case nodeMissing
    case nodeTooOld(found: String)
    case torlnkMissing
    case torlnkTooOld(found: String)
}

/// The login-shell fallback: absolute paths for torlnk and node, or nil when not found.
public typealias ShellProbe = @Sendable () async -> (torlnk: String?, node: String?)

public enum ToolLocator {
    public static let minimumNode = SemVer(22, 0, 0)
    /// The torlnk version this app was verified against.
    public static let minimumTorlnk = SemVer(1, 11, 1)
    /// A newer major than the app was verified against: still run it, but say so.
    public static func isUntested(_ version: SemVer) -> Bool { version.major > minimumTorlnk.major }

    public static let defaultSystemDirs = [URL(fileURLWithPath: "/opt/homebrew/bin"), URL(fileURLWithPath: "/usr/local/bin")]

    public static func locate(
        home: URL,
        systemDirs: [URL] = defaultSystemDirs,
        override: URL? = nil,
        shellProbe: ShellProbe? = loginShellProbe
    ) async -> ToolStatus {
        let dirs = systemDirs + homeDirs(home)
        var torlnk = override.flatMap(executable) ?? dirs.lazy.compactMap { executable($0.appendingPathComponent("torlnk")) }.first
        var node = torlnk.flatMap(nodeBeside) ?? dirs.lazy.compactMap { executable($0.appendingPathComponent("node")) }.first

        if torlnk == nil || node == nil, let shellProbe {
            let probed = await shellProbe()
            torlnk = torlnk ?? probed.torlnk.map(URL.init(fileURLWithPath:)).flatMap(executable)
            node = node ?? torlnk.flatMap(nodeBeside) ?? probed.node.map(URL.init(fileURLWithPath:)).flatMap(executable)
        }

        guard let node else { return .nodeMissing }
        guard let nodeVersion = await EngineProbe.nodeVersion(node) else { return .nodeMissing }
        guard nodeVersion >= minimumNode else { return .nodeTooOld(found: nodeVersion.description) }
        guard let torlnk else { return .torlnkMissing }
        let cli = torlnk.resolvingSymlinksInPath()
        let env = Tools.childEnvironment(node: node, home: home, stateDir: FileManager.default.temporaryDirectory)
        guard let torlnkVersion = await EngineProbe.torlnkVersion(node: node, cli: cli, environment: env) else { return .torlnkMissing }
        guard torlnkVersion >= minimumTorlnk else { return .torlnkTooOld(found: torlnkVersion.description) }
        return .ready(Tools(node: node, cli: cli, torlnkVersion: torlnkVersion, nodeVersion: nodeVersion))
    }

    /// Version-manager and per-user install dirs, in search order.
    static func homeDirs(_ home: URL) -> [URL] {
        func sub(_ p: String) -> URL { home.appendingPathComponent(p, isDirectory: true) }
        return [sub(".volta/bin"), sub(".npm-global/bin"), sub(".local/bin")]
            + versionDirs(sub(".nvm/versions/node"), inner: "bin")
            + versionDirs(sub("Library/Application Support/fnm/node-versions"), inner: "installation/bin")
            + [sub(".asdf/shims"), sub(".local/share/mise/shims"), sub(".nix-profile/bin")]
    }

    /// `<parent>/<version>/<inner>` for every version folder, newest first.
    static func versionDirs(_ parent: URL, inner: String) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: parent.path)) ?? []
        return names
            .compactMap { name in SemVer(parsing: name).map { (name, $0) } }
            .sorted { $0.1 > $1.1 }
            .map { parent.appendingPathComponent($0.0).appendingPathComponent(inner) }
    }

    static func nodeBeside(_ torlnk: URL) -> URL? {
        executable(torlnk.deletingLastPathComponent().appendingPathComponent("node"))
    }

    static func executable(_ url: URL) -> URL? {
        FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
    }

    public static let loginShellProbe: ShellProbe = {
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        let script = #"echo "torlnk=$(command -v torlnk)"; echo "node=$(command -v node)""#
        guard let result = try? await ProcessRunner.run(
            URL(fileURLWithPath: shell), ["-l", "-c", script], timeout: .seconds(3)) else { return (nil, nil) }
        func value(_ key: String) -> String? {
            result.stdoutText.split(separator: "\n")
                .first { $0.hasPrefix("\(key)=/") }
                .map { String($0.dropFirst(key.count + 1)) }
        }
        return (value("torlnk"), value("node"))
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
              let result = try? await ProcessRunner.run(executable, arguments, environment: environment, timeout: .seconds(15)),
              result.exitCode == 0 else { return nil }
        return SemVer(parsing: result.stdoutText)
    }
}
