import Foundation

public struct Tools: Equatable, Sendable {
    public var torlnk: URL
    public var node: URL
    public var torlnkVersion: SemVer
    public var nodeVersion: SemVer

    public init(torlnk: URL, node: URL, torlnkVersion: SemVer, nodeVersion: SemVer) {
        self.torlnk = torlnk
        self.node = node
        self.torlnkVersion = torlnkVersion
        self.nodeVersion = nodeVersion
    }

    /// npm installed beside node.
    public var npm: URL { node.deletingLastPathComponent().appendingPathComponent("npm") }

    /// PATH for anything that runs torlnk: its shebang is `#!/usr/bin/env node`.
    public var searchPath: String { Self.searchPath(torlnk: torlnk, node: node) }

    static func searchPath(torlnk: URL, node: URL) -> String {
        var dirs: [String] = []
        for dir in [torlnk.deletingLastPathComponent().path, node.deletingLastPathComponent().path, "/usr/bin", "/bin"]
        where !dirs.contains(dir) { dirs.append(dir) }
        return dirs.joined(separator: ":")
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
        var node = torlnk.flatMap { executable($0.deletingLastPathComponent().appendingPathComponent("node")) }
            ?? dirs.lazy.compactMap { executable($0.appendingPathComponent("node")) }.first

        if torlnk == nil || node == nil, let shellProbe {
            let probed = await shellProbe()
            torlnk = torlnk ?? probed.torlnk.map(URL.init(fileURLWithPath:)).flatMap(executable)
            node = node
                ?? torlnk.flatMap { executable($0.deletingLastPathComponent().appendingPathComponent("node")) }
                ?? probed.node.map(URL.init(fileURLWithPath:)).flatMap(executable)
        }

        guard let node else { return .nodeMissing }
        guard let nodeVersion = await version(of: node, path: nil) else { return .nodeMissing }
        guard nodeVersion >= minimumNode else { return .nodeTooOld(found: nodeVersion.description) }
        guard let torlnk else { return .torlnkMissing }
        guard let torlnkVersion = await version(of: torlnk, path: Tools.searchPath(torlnk: torlnk, node: node)) else { return .torlnkMissing }
        guard torlnkVersion >= minimumTorlnk else { return .torlnkTooOld(found: torlnkVersion.description) }
        return .ready(Tools(torlnk: torlnk, node: node, torlnkVersion: torlnkVersion, nodeVersion: nodeVersion))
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

    static func executable(_ url: URL) -> URL? {
        FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
    }

    static func version(of tool: URL, path: String?) async -> SemVer? {
        var env = ProcessInfo.processInfo.environment
        if let path { env["PATH"] = path }
        env["TORLINK_NO_UPDATE_CHECK"] = "1"
        guard let result = try? await ProcessRunner.run(tool, ["--version"], environment: env, timeout: .seconds(10)),
              result.exitCode == 0 else { return nil }
        return SemVer(parsing: result.stdoutText)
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
    /// The environment every torlnk child gets: a PATH that finds node, app-owned state,
    /// no update check, and no WebRTC (node-datachannel burns a core while idle, upstream #119).
    public func childEnvironment(home: URL, stateDir: URL) -> [String: String] {
        let process = ProcessInfo.processInfo.environment
        var env: [String: String] = [
            "PATH": searchPath,
            "HOME": home.path,
            "TMPDIR": process["TMPDIR"] ?? NSTemporaryDirectory(),
            "TORLINK_STATE_DIR": stateDir.path,
            "TORLINK_NO_UPDATE_CHECK": "1",
            "TORLINK_NO_WEBRTC": "1",
        ]
        if let lang = process["LANG"] { env["LANG"] = lang }
        return env
    }
}
