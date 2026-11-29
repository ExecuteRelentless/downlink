import Foundation
import Testing
import TorlinkKit

@Suite struct ToolLocatorTests {
    let home: TempDir
    init() throws { home = try TempDir() }

    var brew: URL { home.path("opt/homebrew/bin") }

    /// Answers `--version` like node; anything else runs the script it was given, as node runs cli.cjs.
    @discardableResult
    func node(_ path: String, _ version: String) throws -> URL {
        let url = try home.file(path, "#!/bin/sh\n[ \"$1\" = --version ] && { echo '\(version)'; exit 0; }\nexec /bin/sh \"$@\"\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    func locate(override: URL? = nil, probe: ShellProbe? = nil) async -> ToolStatus {
        await ToolLocator.locate(
            home: home.url, systemDirs: [brew], override: override, shellProbe: probe)
    }

    @Test func picksTheNewestNvmVersionNumerically() async throws {
        for v in ["v22.2.0", "v22.10.0", "v22.9.1"] {
            try node(".nvm/versions/node/\(v)/bin/node", v)
            try home.executable(".nvm/versions/node/\(v)/bin/torlnk", printing: "torlink v1.11.1")
        }
        guard case .ready(let tools) = await locate() else { Issue.record("not ready"); return }
        #expect(tools.cli.path.contains("v22.10.0"))
        #expect(tools.nodeVersion == SemVer(22, 10, 0))
    }

    @Test func systemDirsComeBeforeVersionManagers() async throws {
        try node("opt/homebrew/bin/node", "v23.9.0")
        try home.executable("opt/homebrew/bin/torlnk", printing: "torlink v1.11.1")
        try node(".nvm/versions/node/v22.1.0/bin/node", "v22.1.0")
        try home.executable(".nvm/versions/node/v22.1.0/bin/torlnk", printing: "torlink v1.12.0")
        guard case .ready(let tools) = await locate() else { Issue.record("not ready"); return }
        #expect(tools.cli == brew.appendingPathComponent("torlnk"))
        #expect(tools.torlnkVersion == SemVer(1, 11, 1))
    }

    @Test func prefersTheNodeBesideTorlnk() async throws {
        try node("opt/homebrew/bin/node", "v18.19.0")
        try node(".volta/bin/node", "v22.15.0")
        try home.executable(".volta/bin/torlnk", printing: "torlink v1.11.1")
        guard case .ready(let tools) = await locate() else { Issue.record("not ready"); return }
        #expect(tools.node == home.path(".volta/bin/node"))
    }

    @Test func savedOverrideWins() async throws {
        try node("opt/homebrew/bin/node", "v23.9.0")
        try home.executable("opt/homebrew/bin/torlnk", printing: "torlink v1.11.1")
        let custom = try home.executable("custom/torlnk", printing: "torlink v1.13.0")
        guard case .ready(let tools) = await locate(override: custom) else { Issue.record("not ready"); return }
        #expect(tools.cli == custom)
        #expect(tools.node == brew.appendingPathComponent("node"))
    }

    @Test func versionGates() async throws {
        try node("opt/homebrew/bin/node", "v20.11.0")
        try home.executable("opt/homebrew/bin/torlnk", printing: "torlink v1.11.1")
        #expect(await locate() == .nodeTooOld(found: "20.11.0"))

        try node("opt/homebrew/bin/node", "v22.0.0")
        try home.executable("opt/homebrew/bin/torlnk", printing: "torlink v1.10.9")
        #expect(await locate() == .torlnkTooOld(found: "1.10.9"))
    }

    @Test func missingToolsAndTheShellProbe() async throws {
        #expect(await locate() == .nodeMissing)

        try node("opt/homebrew/bin/node", "v22.15.0")
        #expect(await locate() == .torlnkMissing)

        let hidden = try home.executable("asdf-like/place/torlnk", printing: "torlink v1.11.1")
        let probe: ShellProbe = { (torlnk: hidden.path, node: nil) }
        guard case .ready(let tools) = await locate(probe: probe) else { Issue.record("not ready"); return }
        #expect(tools.cli == hidden)
    }
}
