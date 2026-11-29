import Foundation
import Testing
import TorlinkKit

@Suite struct ToolLocatorTests {
    let home: TempDir
    init() throws { home = try TempDir() }

    var brew: URL { home.path("opt/homebrew/bin") }

    func locate(override: URL? = nil, probe: ShellProbe? = nil) async -> ToolStatus {
        await ToolLocator.locate(
            home: home.url, systemDirs: [brew], override: override, shellProbe: probe)
    }

    @Test func picksTheNewestNvmVersionNumerically() async throws {
        for v in ["v22.2.0", "v22.10.0", "v22.9.1"] {
            try home.executable(".nvm/versions/node/\(v)/bin/node", printing: v)
            try home.executable(".nvm/versions/node/\(v)/bin/torlnk", printing: "torlink v1.11.1")
        }
        guard case .ready(let tools) = await locate() else { Issue.record("not ready"); return }
        #expect(tools.torlnk.path.contains("v22.10.0"))
        #expect(tools.nodeVersion == SemVer(22, 10, 0))
    }

    @Test func systemDirsComeBeforeVersionManagers() async throws {
        try home.executable("opt/homebrew/bin/node", printing: "v23.9.0")
        try home.executable("opt/homebrew/bin/torlnk", printing: "torlink v1.11.1")
        try home.executable(".nvm/versions/node/v22.1.0/bin/node", printing: "v22.1.0")
        try home.executable(".nvm/versions/node/v22.1.0/bin/torlnk", printing: "torlink v1.12.0")
        guard case .ready(let tools) = await locate() else { Issue.record("not ready"); return }
        #expect(tools.torlnk == brew.appendingPathComponent("torlnk"))
        #expect(tools.torlnkVersion == SemVer(1, 11, 1))
    }

    @Test func prefersTheNodeBesideTorlnk() async throws {
        try home.executable("opt/homebrew/bin/node", printing: "v18.19.0")
        try home.executable(".volta/bin/node", printing: "v22.15.0")
        try home.executable(".volta/bin/torlnk", printing: "torlink v1.11.1")
        guard case .ready(let tools) = await locate() else { Issue.record("not ready"); return }
        #expect(tools.node == home.path(".volta/bin/node"))
    }

    @Test func savedOverrideWins() async throws {
        try home.executable("opt/homebrew/bin/node", printing: "v23.9.0")
        try home.executable("opt/homebrew/bin/torlnk", printing: "torlink v1.11.1")
        let custom = try home.executable("custom/torlnk", printing: "torlink v1.13.0")
        guard case .ready(let tools) = await locate(override: custom) else { Issue.record("not ready"); return }
        #expect(tools.torlnk == custom)
        #expect(tools.node == brew.appendingPathComponent("node"))
    }

    @Test func versionGates() async throws {
        try home.executable("opt/homebrew/bin/node", printing: "v20.11.0")
        try home.executable("opt/homebrew/bin/torlnk", printing: "torlink v1.11.1")
        #expect(await locate() == .nodeTooOld(found: "20.11.0"))

        try home.executable("opt/homebrew/bin/node", printing: "v22.0.0")
        try home.executable("opt/homebrew/bin/torlnk", printing: "torlink v1.10.9")
        #expect(await locate() == .torlnkTooOld(found: "1.10.9"))
    }

    @Test func missingToolsAndTheShellProbe() async throws {
        #expect(await locate() == .nodeMissing)

        try home.executable("opt/homebrew/bin/node", printing: "v22.15.0")
        #expect(await locate() == .torlnkMissing)

        let hidden = try home.executable("asdf-like/place/torlnk", printing: "torlink v1.11.1")
        let probe: ShellProbe = { (torlnk: hidden.path, node: nil) }
        guard case .ready(let tools) = await locate(probe: probe) else { Issue.record("not ready"); return }
        #expect(tools.torlnk == hidden)
    }
}
