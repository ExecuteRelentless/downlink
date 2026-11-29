import Foundation
import Testing
import TorlinkKit

@Suite struct UpdateCheckTests {
    @Test func comparesVersions() {
        #expect(UpdateCheck.isNewer("1.12.0", than: SemVer(1, 11, 1)))
        #expect(UpdateCheck.isNewer("2.0.0", than: SemVer(1, 99, 99)))
        #expect(!UpdateCheck.isNewer("1.11.1", than: SemVer(1, 11, 1)))
        #expect(!UpdateCheck.isNewer("1.9.9", than: SemVer(1, 11, 1)))
        #expect(!UpdateCheck.isNewer("not a version", than: SemVer(1, 11, 1)))
    }

    @Test func checksAtMostOnceADay() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(UpdateCheck.isDue(lastCheck: nil, now: now))
        #expect(!UpdateCheck.isDue(lastCheck: now.addingTimeInterval(-23 * 3600), now: now))
        #expect(UpdateCheck.isDue(lastCheck: now.addingTimeInterval(-24 * 3600), now: now))
    }

    @Test func readsTheRegistryAnswer() async {
        let newer = await UpdateCheck.latest(installed: SemVer(1, 11, 1)) { Data(#"{"name":"torlnk","version":"1.12.0"}"#.utf8) }
        #expect(newer == SemVer(1, 12, 0))
        let same = await UpdateCheck.latest(installed: SemVer(1, 11, 1)) { Data(#"{"version":"1.11.1"}"#.utf8) }
        #expect(same == nil)
        let broken = await UpdateCheck.latest(installed: SemVer(1, 11, 1)) { throw URLError(.notConnectedToInternet) }
        #expect(broken == nil)
    }

    @Test func majorVersionsPastOneAreUntested() {
        #expect(!EngineResolver.isUntested(SemVer(1, 40, 0)))
        #expect(EngineResolver.isUntested(SemVer(2, 0, 0)))
    }
}

/// The updater against a fake npm beside a fake node: never the real npm, never the registry.
@Suite struct TorlinkUpdaterTests {
    let dir: TempDir
    let tools: Tools
    var log: URL { dir.path("npm.log") }
    var prefix: URL { dir.path("prefix") }

    init() throws {
        dir = try TempDir()
        try FileManager.default.createDirectory(at: dir.path("prefix/lib/node_modules/torlnk"), withIntermediateDirectories: true)
        let node = try dir.executable("bin/node", printing: "v22.15.0")
        let torlnk = try dir.executable("bin/torlnk", printing: "torlink v1.11.1")
        try dir.file("bin/npm", """
        #!/bin/sh
        echo "$PWD|$PATH|$*" >> "\(dir.path("npm.log").path)"
        case "$1" in
          prefix) echo "\(dir.path("prefix").path)" ;;
          root) echo "\(dir.path("prefix/lib/node_modules").path)" ;;
          install) echo "npm error ip-set preinstall: npx only-allow pnpm" >&2; exit "${FAKE_INSTALL_EXIT:-0}" ;;
          rebuild) echo "rebuild failed" >&2; exit 1 ;;
        esac
        """)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path("bin/npm").path)
        tools = Tools(node: node, cli: torlnk, torlnkVersion: SemVer(1, 11, 1), nodeVersion: SemVer(22, 15, 0))
    }

    func calls() throws -> [(cwd: String, path: String, args: String)] {
        try String(contentsOf: log, encoding: .utf8).split(separator: "\n").map {
            let parts = $0.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            return (parts[0], parts[1], parts[2])
        }
    }

    @Test func installsWithoutScriptsThenRebuildsDataChannelBestEffort() async throws {
        let outcome = await TorlinkUpdater(tools: tools).update()
        #expect(outcome == .updated)
        let calls = try calls()
        #expect(calls.map(\.args) == ["prefix -g", "install -g torlnk@latest --ignore-scripts", "root -g", "rebuild node-datachannel"])
        #expect(calls[3].cwd.hasSuffix("/prefix/lib/node_modules/torlnk"))
        #expect(calls[1].path.hasPrefix(tools.node.deletingLastPathComponent().path + ":"))
    }

    @Test func aFailedInstallReportsItsStderr() async throws {
        let outcome = await TorlinkUpdater(tools: tools, extraEnvironment: ["FAKE_INSTALL_EXIT": "1"]).update()
        guard case .failed(let tail) = outcome else { Issue.record("expected failure, got \(outcome)"); return }
        #expect(tail.contains("only-allow pnpm"))
        #expect(try calls().map(\.args).contains("rebuild node-datachannel") == false)
    }

    @Test func anUnwritablePrefixGetsACommandToCopyInstead() async throws {
        let modules = prefix.appendingPathComponent("lib/node_modules")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: modules.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: modules.path) }

        let outcome = await TorlinkUpdater(tools: tools).update()
        #expect(outcome == .manual(command: "sudo npm install -g torlnk@latest --ignore-scripts"))
        #expect(try calls().map(\.args) == ["prefix -g"])
    }

    @Test func aNixInstallIsLeftToNix() async throws {
        let nixNpm = try dir.file("nix/bin/npm", "#!/bin/sh\necho /nix/store/abc-nodejs-22\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: nixNpm.path)
        let node = try dir.executable("nix/bin/node", printing: "v22.15.0")
        let nixTools = Tools(node: node, cli: tools.cli, torlnkVersion: SemVer(1, 11, 1), nodeVersion: SemVer(22, 15, 0))
        #expect(await TorlinkUpdater(tools: nixTools).update() == .managedByNix)
    }
}
