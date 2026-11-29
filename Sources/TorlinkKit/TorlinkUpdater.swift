import Foundation

/// Is a newer torlnk on npm? Search sources are compiled into the CLI, so updating torlnk is
/// how new sources reach the app.
public enum UpdateCheck {
    public static let registryURL = URL(string: "https://registry.npmjs.org/torlnk/latest")!

    public static func isNewer(_ latest: String, than installed: SemVer) -> Bool {
        SemVer(parsing: latest).map { $0 > installed } ?? false
    }

    /// At most once every 24 hours.
    public static func isDue(lastCheck: Date?, now: Date = Date()) -> Bool {
        guard let lastCheck else { return true }
        return now.timeIntervalSince(lastCheck) >= 24 * 3600
    }

    /// The registry's latest version when it is newer than `installed`, else nil (also on
    /// any network or parse failure: the check is a courtesy, never an error).
    public static func latest(installed: SemVer, fetch: @Sendable () async throws -> Data = fetchRegistry) async -> SemVer? {
        guard let data = try? await fetch(),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let version = object["version"] as? String,
              isNewer(version, than: installed) else { return nil }
        return SemVer(parsing: version)
    }

    @Sendable public static func fetchRegistry() async throws -> Data {
        var request = URLRequest(url: registryURL, timeoutInterval: 15)
        request.setValue("Torlink-mac", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return data
    }
}

public enum UpdateOutcome: Equatable, Sendable {
    case updated
    case failed(stderrTail: String)
    /// The global prefix isn't writable (root-owned /usr/local): show this to copy instead.
    case manual(command: String)
    /// torlnk came from Nix, which npm must not touch.
    case managedByNix
}

/// Updates torlnk with the npm beside its node. `--ignore-scripts` because a plain
/// `npm i -g` fails on a dependency's `npx only-allow pnpm` preinstall; node-datachannel's
/// binary is then rebuilt best effort (the app runs with TORLINK_NO_WEBRTC anyway).
public struct TorlinkUpdater: Sendable {
    public static let installArguments = ["install", "-g", "torlnk@latest", "--ignore-scripts"]
    public static var manualCommand: String { (["npm"] + installArguments).joined(separator: " ") }
    /// For a prefix the user can't write without admin rights; they run it themselves.
    public static var adminCommand: String { "sudo " + manualCommand }

    let tools: Tools
    let extraEnvironment: [String: String]

    public init(tools: Tools, extraEnvironment: [String: String] = [:]) {
        self.tools = tools
        self.extraEnvironment = extraEnvironment
    }

    public func update() async -> UpdateOutcome {
        guard let prefix = try? await npm(["prefix", "-g"]), prefix.exitCode == 0 else {
            return .manual(command: Self.manualCommand)
        }
        let prefixPath = prefix.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
        if prefixPath.hasPrefix("/nix/") || tools.cli.path.hasPrefix("/nix/") {
            return .managedByNix
        }
        let modules = URL(fileURLWithPath: prefixPath).appendingPathComponent("lib/node_modules")
        guard FileManager.default.isWritableFile(atPath: modules.path) else {
            return .manual(command: Self.adminCommand)
        }

        guard let install = try? await npm(Self.installArguments, timeout: .seconds(300)) else {
            return .failed(stderrTail: "npm could not be started.")
        }
        guard install.exitCode == 0 else {
            return .failed(stderrTail: install.outputTail)
        }

        if let root = try? await npm(["root", "-g"]), root.exitCode == 0 {
            let package = URL(fileURLWithPath: root.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines))
                .appendingPathComponent("torlnk")
            _ = try? await npm(["rebuild", "node-datachannel"], in: package, timeout: .seconds(300))
        }
        return .updated
    }

    private func npm(_ arguments: [String], in directory: URL? = nil, timeout: Duration = .seconds(30)) async throws -> ProcessResult {
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = tools.node.deletingLastPathComponent().path + ":/usr/bin:/bin"
        env.merge(extraEnvironment) { _, new in new }
        let npm = tools.node.deletingLastPathComponent().appendingPathComponent("npm")
        return try await ProcessRunner.run(npm, arguments, environment: env, currentDirectory: directory, timeout: timeout)
    }
}
