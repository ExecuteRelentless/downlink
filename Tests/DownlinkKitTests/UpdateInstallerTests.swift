import Foundation
import Testing
import DownlinkKit

/// Does the bundled Node satisfy a release's `engines.node`? Only a plain `>=` can say no.
@Suite struct NodeGateTests {
    let node = SemVer(24, 22, 3)

    @Test func aMinimumAtOrBelowTheBundledNodePasses() {
        #expect(NodeGate.allows(">=22", node: node))
        #expect(NodeGate.allows(">= 22.15.0", node: node))
        #expect(NodeGate.allows(">=24.22.3", node: node))
    }

    @Test func aMinimumAboveTheBundledNodeNeedsANewerApp() {
        #expect(!NodeGate.allows(">=26", node: node))
        #expect(!NodeGate.allows(">=24.23", node: node))
    }

    @Test func oddRangesAndNoRangePassToTheSelfTest() {
        #expect(NodeGate.allows(nil, node: node))
        #expect(NodeGate.allows("^26 || ^28", node: node))
        #expect(NodeGate.allows(">=26 <30", node: node))
        #expect(NodeGate.allows("*", node: node))
        #expect(NodeGate.allows("latest", node: node))
    }
}

/// The installer against a fake node that plays npm: never the real npm, never the registry.
@Suite struct UpdateInstallerTests {
    let dir: TempDir
    let store: EngineStore
    let node: URL
    var log: URL { dir.path("npm.log") }
    var envLog: URL { dir.path("npm.env") }
    var conf: URL { dir.path("bin/fake.conf") }
    var npm: URL { dir.path("bundle/npm") }
    var cache: URL { dir.path("caches/npm") }
    static let base = EngineManifest(torlnk: "1.11.1", node: "24.22.3", npm: "11.19.1", archs: ["arm64", "x86_64"])

    init() throws {
        dir = try TempDir()
        store = EngineStore(root: dir.path("state/engine-updates"))
        try dir.file("bundle/npm/bin/npm-cli.js", "// stand-in")
        // Called as `node <npm-cli.js> install torlnk@<v> --prefix <dir> …`. fake.conf may set
        // INSTALLED (the version npm "installs") and EXIT.
        node = try dir.file("bin/node", """
        #!/bin/sh
        [ -f "$(dirname "$0")/fake.conf" ] && . "$(dirname "$0")/fake.conf"
        shift
        echo "$*" >> "\(dir.path("npm.log").path)"
        env > "\(dir.path("npm.env").path)"
        prefix=""; want=""
        while [ $# -gt 0 ]; do
          case "$1" in --prefix) prefix="$2"; shift ;; torlnk@*) want="${1#torlnk@}" ;; --cache) mkdir -p "$2"; touch "$2/blob" ;; esac
          shift
        done
        if [ "${EXIT:-0}" != 0 ]; then echo "npm error code E404" >&2; echo "npm error 404 Not Found - torlnk@$want" >&2; exit "$EXIT"; fi
        mkdir -p "$prefix/node_modules/torlnk/dist"
        echo '{"name":"torlnk","version":"'"${INSTALLED:-$want}"'"}' > "$prefix/node_modules/torlnk/package.json"
        echo "" > "$prefix/node_modules/torlnk/dist/cli.cjs"
        """)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: node.path)
    }

    func installer(base: EngineManifest = Self.base,
                   selfTest: @escaping UpdateInstaller.SelfTest = { _, _, _ in .passed(features: []) }) -> UpdateInstaller {
        UpdateInstaller(node: node, npm: npm, store: store, cache: cache, home: dir.url, base: base, selfTest: selfTest)
    }

    var leftovers: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: store.root.path)) ?? []).filter { $0.hasPrefix(".staging-") }
    }

    @Test func installsTheExactVersionWithIsolatedNpmAndPromotesIt() async throws {
        let outcome = await installer().install(SemVer(1, 12, 0), nodeRange: ">=22")
        let installed = EngineCandidate(version: SemVer(1, 12, 0), dir: store.root.appendingPathComponent("1.12.0"), origin: .update)
        #expect(outcome == .installed(installed))

        let args = try String(contentsOf: log, encoding: .utf8).trimmingCharacters(in: .newlines)
        let staging = try #require(args.firstMatch(of: /--prefix (\S+)/)).1
        #expect(args == "install torlnk@1.12.0 --prefix \(staging) --save-exact --ignore-scripts --omit=dev --no-audit --no-fund"
            + " --no-update-notifier --userconfig /dev/null --globalconfig \(staging)/.no-globalconfig"
            + " --registry https://registry.npmjs.org/ --cache \(cache.path)")
        #expect(staging.contains("/engine-updates/.staging-"))

        let env = try String(contentsOf: envLog, encoding: .utf8).split(separator: "\n").compactMap { $0.split(separator: "=").first.map(String.init) }
        #expect(Set(env).subtracting(["PATH", "HOME", "TMPDIR", "LANG", "PWD", "SHLVL", "_", "OLDPWD"]).isEmpty, "a minimal environment, got \(env)")
        let path = try String(contentsOf: envLog, encoding: .utf8).split(separator: "\n").first { $0.hasPrefix("PATH=") }
        #expect(path == "PATH=\(node.deletingLastPathComponent().path):/usr/bin:/bin")

        #expect(try EngineManifest.read(installed.dir) == EngineManifest(torlnk: "1.12.0", node: "24.22.3", npm: "11.19.1", archs: ["arm64", "x86_64"]))
        #expect(store.installed() == [installed])
        #expect(leftovers.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: cache.path), "npm's cache is deleted afterwards")
    }

    @Test func theSelfTestRunsOnTheStagedInstallBeforeItIsPromoted() async throws {
        let seen = Box<URL>()
        _ = await installer { node, engine, version in
            #expect(node == self.node)
            #expect(version == SemVer(1, 12, 0))
            #expect(FileManager.default.fileExists(atPath: EngineLayout.cli(in: engine).path))
            seen.value = engine
            return .passed(features: [])
        }.install(SemVer(1, 12, 0), nodeRange: nil)
        #expect(seen.value?.lastPathComponent.hasPrefix(".staging-") == true)
    }

    @Test func aFailedNpmRunReportsItsTailAndChangesNothing() async throws {
        try "EXIT=1".write(to: conf, atomically: true, encoding: .utf8)
        let outcome = await installer().install(SemVer(1, 12, 0), nodeRange: nil)
        guard case .failed(let tail) = outcome else { Issue.record("expected failure, got \(outcome)"); return }
        #expect(tail.contains("404 Not Found - torlnk@1.12.0"))
        #expect(store.installed().isEmpty && leftovers.isEmpty)
        #expect(store.rejected().isEmpty, "a network failure is not the version's fault")
    }

    @Test func npmInstallingAnotherVersionIsAFailure() async throws {
        try "INSTALLED=1.11.9".write(to: conf, atomically: true, encoding: .utf8)
        let outcome = await installer().install(SemVer(1, 12, 0), nodeRange: nil)
        #expect(outcome == .failed(tail: "npm installed torlnk 1.11.9 instead of 1.12.0."))
        #expect(store.installed().isEmpty && leftovers.isEmpty)
    }

    @Test func aFailedSelfTestRejectsTheVersion() async throws {
        let outcome = await installer { _, _, _ in .failed("serve did not become healthy") }.install(SemVer(1, 13, 0), nodeRange: nil)
        #expect(outcome == .rejected(reason: "serve did not become healthy"))
        #expect(store.rejected() == [SemVer(1, 13, 0): "serve did not become healthy"])
        #expect(store.installed().isEmpty && leftovers.isEmpty)
    }

    /// Review finding: Cancel during the check must not record the version as bad.
    @Test func cancellingDuringTheSelfTestRejectsNothing() async throws {
        let installer = installer { _, _, _ in
            try? await Task.sleep(for: .seconds(30))
            return .failed("--version did not answer")
        }
        let task = Task { await installer.install(SemVer(1, 12, 0), nodeRange: nil) }
        #expect(await waitUntil(timeout: .seconds(10)) { !self.leftovers.isEmpty && FileManager.default.fileExists(atPath: self.log.path) })
        try await Task.sleep(for: .milliseconds(100))
        task.cancel()
        #expect(await task.value == .failed(tail: "The update was cancelled."))
        #expect(store.rejected().isEmpty)
        #expect(store.installed().isEmpty && leftovers.isEmpty)
    }

    /// F8: until upstream has file picking, an npm release without it is held back for good.
    @Test func aReleaseWithoutABundledFeatureIsRejectedWithAPlainReason() async throws {
        var picking = Self.base
        picking.features = ["file-selection"]
        let outcome = await installer(base: picking).install(SemVer(1, 12, 0), nodeRange: nil)
        let reason = "torlink 1.12.0 doesn't include file picking yet, so Downlink kept 1.11.1. A Downlink update will bring it."
        #expect(outcome == .rejected(reason: reason))
        #expect(store.rejected() == [SemVer(1, 12, 0): reason])
        #expect(store.installed().isEmpty && leftovers.isEmpty)
    }

    @Test func aReleaseWithTheFeaturesIsInstalledWithThemInItsManifest() async throws {
        var picking = Self.base
        picking.features = ["file-selection"]
        let outcome = await installer(base: picking) { _, _, _ in .passed(features: ["file-selection", "more"]) }
            .install(SemVer(1, 12, 0), nodeRange: nil)
        guard case .installed(let candidate) = outcome else { Issue.record("expected an install, got \(outcome)"); return }
        #expect(candidate.features == ["file-selection", "more"])
        #expect(try EngineManifest.read(candidate.dir).features == ["file-selection", "more"])
    }

    @Test func aReleaseThatNeedsANewerNodeNeverRunsNpm() async throws {
        #expect(await installer().install(SemVer(2, 0, 0), nodeRange: ">=26") == .needsNewerApp)
        #expect(!FileManager.default.fileExists(atPath: log.path))
    }

    @Test func aVersionBelowTheMinimumIsRefused() async throws {
        let outcome = await installer().install(SemVer(1, 10, 0), nodeRange: nil)
        guard case .rejected = outcome else { Issue.record("expected a refusal, got \(outcome)"); return }
        #expect(!FileManager.default.fileExists(atPath: log.path))
    }
}

final class Box<T>: @unchecked Sendable {
    var value: T?
}
