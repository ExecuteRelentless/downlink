import BundleKit
import Foundation
import Testing
import DownlinkKit

/// The build's payload tools against a small hand-made `node_modules`.
@Suite struct BundleKitTests {
    let dir: TempDir
    init() throws { dir = try TempDir() }

    var modules: URL { dir.path("engine/node_modules") }

    @discardableResult
    func package(_ path: String, _ json: String, licence: (name: String, text: String)? = ("LICENSE", "Permission is hereby granted")) throws -> URL {
        let root = modules.appendingPathComponent(path)
        try dir.file("engine/node_modules/\(path)/package.json", json)
        if let licence { try dir.file("engine/node_modules/\(path)/\(licence.name)", licence.text) }
        return root
    }

    func exists(_ relative: String) -> Bool { FileManager.default.fileExists(atPath: modules.appendingPathComponent(relative).path) }

    // MARK: Notices

    @Test func noticesCoverScopedAndNestedPackagesWithEveryLicenceShape() throws {
        try package("torlnk", #"{"name":"torlnk","version":"1.11.1","license":"MIT"}"#, licence: ("LICENSE", "MIT text for torlnk"))
        try package("@scope/inner", #"{"name":"@scope/inner","version":"2.0.0","license":{"type":"ISC"}}"#, licence: ("license.md", "ISC text"))
        try package("torlnk/node_modules/nested", #"{"name":"nested","version":"0.1.0","licenses":[{"type":"Apache 2.0"}]}"#,
                    licence: ("LICENSE.APACHE2", "Apache text"))
        try package("dual", #"{"name":"dual","version":"1.0.0","license":"(MIT OR WTFPL)"}"#, licence: ("LICENCE", "dual text"))
        try package("bare-licence", #"{"name":"bare-licence","version":"3.0.0","license":"BSD-3-Clause"}"#, licence: nil)

        let result = try Notices.make(roots: [modules])
        #expect(result.packages.map(\.name) == ["@scope/inner", "bare-licence", "dual", "nested", "torlnk"])
        #expect(result.packages.map(\.licence) == ["ISC", "BSD-3-Clause", "(MIT OR WTFPL)", "Apache-2.0", "MIT"])
        #expect(result.text.contains("torlnk 1.11.1 (MIT)\n"))
        #expect(result.text.contains("MIT text for torlnk"))
        #expect(result.text.contains("ISC text"))
        #expect(result.text.contains("Apache text"))
        #expect(result.warnings == ["bare-licence 3.0.0: no licence file, listed by its id (BSD-3-Clause) only"])
        #expect(result.text.contains("bare-licence 3.0.0 (BSD-3-Clause)\nNo licence file is shipped with this package."))
    }

    @Test func aPackageDirectoryCountsItselfAndItsTree() throws {
        try dir.file("npm/package.json", #"{"name":"npm","version":"11.19.1","license":"Artistic-2.0"}"#)
        try dir.file("npm/LICENSE", "Artistic text")
        try dir.file("npm/node_modules/abbrev/package.json", #"{"name":"abbrev","version":"3.0.1","license":"ISC"}"#)
        try dir.file("npm/node_modules/abbrev/LICENSE", "ISC text")
        let result = try Notices.make(roots: [dir.path("npm")])
        #expect(result.packages.map(\.name) == ["abbrev", "npm"])
    }

    @Test func theSamePackageInTwoTreesIsListedOnce() throws {
        try package("err-code", #"{"name":"err-code","version":"2.0.3","license":"MIT"}"#)
        try dir.file("npm/node_modules/err-code/package.json", #"{"name":"err-code","version":"2.0.3","license":"MIT"}"#)
        #expect(try Notices.make(roots: [modules, dir.path("npm/node_modules")]).packages.count == 1)
    }

    @Test func aLicenceOutsideTheAllowlistFailsTheBuild() throws {
        try package("ok", #"{"name":"ok","version":"1.0.0","license":"MIT"}"#)
        try package("gpl", #"{"name":"gpl","version":"1.0.0","license":"GPL-3.0"}"#)
        #expect(throws: NoticesError.disallowed(["gpl 1.0.0: GPL-3.0"])) { try Notices.make(roots: [modules]) }
    }

    @Test func aMissingLicenceFieldFailsAndAnAndNeedsEveryPart() throws {
        try package("none", #"{"name":"none","version":"1.0.0"}"#)
        try package("both", #"{"name":"both","version":"1.0.0","license":"(MIT AND GPL-2.0)"}"#)
        #expect(throws: NoticesError.disallowed(["both 1.0.0: (MIT AND GPL-2.0)", "none 1.0.0: UNKNOWN"])) {
            try Notices.make(roots: [modules])
        }
    }

    // MARK: Prune

    @Test func pruneRemovesOnlyThePatternsAndKeepsDarwinPrebuildsAndLicences() throws {
        try package("torlnk", #"{"name":"torlnk","version":"1.11.1","license":"MIT"}"#)
        try dir.file("engine/node_modules/torlnk/dist/cli.cjs", "x")
        try dir.file("engine/node_modules/torlnk/dist/cli.cjs.map", "x")
        try dir.file("engine/node_modules/torlnk/preview/index.html", "x")
        try dir.file("engine/node_modules/node-datachannel/package.json", "{}")
        try dir.file("engine/node_modules/a/node_modules/node-datachannel/lib/index.js", "x")
        try dir.file("engine/node_modules/.bin/torlnk", "x")
        try dir.file("engine/node_modules/a/node_modules/.bin/x", "x")
        for platform in ["darwin-arm64", "darwin-x64", "linux-x64", "win32-x64", "android-arm64"] {
            try dir.file("engine/node_modules/utp-native/prebuilds/\(platform)/utp.node", "x")
        }
        try dir.file("engine/node_modules/utp-native/prebuilds/darwin-arm64/LICENSE", "keep")
        try dir.file("engine/node_modules/bare-fs/prebuilds/darwin-arm64/bare-fs.bare", "x")
        try dir.file("engine/node_modules/a/index.d.ts", "x")
        try dir.file("engine/node_modules/a/index.d.mts", "x")
        try dir.file("engine/node_modules/a/index.d.cts", "x")
        try dir.file("engine/node_modules/a/index.js", "x")
        try dir.file("engine/node_modules/a/LICENSE.map", "a licence, never pruned")
        try dir.file("engine/node_modules/a/test/fixture.js", "x")
        try dir.file("engine/node_modules/a/docs/readme.js", "x")
        try dir.file("engine/node_modules/preview/index.js", "another package's preview folder stays")

        let report = try Prune.run(dir.path("engine"))
        #expect(report.removed > 0)
        #expect(exists("torlnk/dist/cli.cjs"))
        #expect(!exists("torlnk/dist/cli.cjs.map"))
        #expect(!exists("torlnk/preview"))
        #expect(!exists("node-datachannel"))
        #expect(!exists("a/node_modules/node-datachannel"))
        #expect(!exists(".bin"))
        #expect(!exists("a/node_modules/.bin"))
        #expect(exists("utp-native/prebuilds/darwin-arm64/utp.node"))
        #expect(exists("utp-native/prebuilds/darwin-x64/utp.node"))
        #expect(exists("utp-native/prebuilds/darwin-arm64/LICENSE"))
        #expect(!exists("utp-native/prebuilds/linux-x64"))
        #expect(!exists("utp-native/prebuilds/win32-x64"))
        #expect(!exists("utp-native/prebuilds/android-arm64"))
        #expect(!exists("bare-fs/prebuilds/darwin-arm64/bare-fs.bare"))
        #expect(!exists("a/index.d.ts") && !exists("a/index.d.mts") && !exists("a/index.d.cts"))
        #expect(exists("a/index.js"))
        #expect(exists("a/LICENSE.map"))
        #expect(exists("a/test/fixture.js") && exists("a/docs/readme.js"), "no pruning by folder name")
        #expect(exists("preview/index.js"))
    }

    // MARK: Manifest

    @Test func theManifestRecordsWhatTheBundleCarries() throws {
        try package("torlnk", #"{"name":"torlnk","version":"1.11.1","license":"MIT"}"#)
        try dir.file("npm/package.json", #"{"name":"npm","version":"11.19.1"}"#)
        let manifest = try Manifest.write(engine: dir.path("engine"), node: "24.22.3", npm: dir.path("npm"), archs: ["arm64", "x86_64"])
        #expect(manifest == EngineManifest(torlnk: "1.11.1", node: "24.22.3", npm: "11.19.1", archs: ["arm64", "x86_64"]))
        let written = try String(contentsOf: dir.path("engine/engine.json"), encoding: .utf8)
        #expect(written == #"{"archs":["arm64","x86_64"],"node":"24.22.3","npm":"11.19.1","torlnk":"1.11.1"}"#)
        #expect(try EngineManifest.read(dir.path("engine")) == manifest)
    }

    @Test func aTorlnkBelowTheAppsMinimumFailsTheBuild() throws {
        try package("torlnk", #"{"name":"torlnk","version":"1.10.0","license":"MIT"}"#)
        try dir.file("npm/package.json", #"{"name":"npm","version":"11.19.1"}"#)
        #expect(throws: ManifestError.torlnkTooOld(found: "1.10.0", minimum: "1.11.1")) {
            try Manifest.write(engine: dir.path("engine"), node: "24.22.3", npm: dir.path("npm"), archs: ["arm64"])
        }
    }
}

/// `scripts/verify-sha256.sh`, run as the build runs it.
@Suite struct VerifySHA256ScriptTests {
    static let script = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("scripts/verify-sha256.sh")

    func run(_ file: URL, _ hex: String) async throws -> Int32 {
        try await ProcessRunner.run(URL(fileURLWithPath: "/bin/sh"), [Self.script.path, file.path, hex],
                                    environment: ["PATH": "/usr/bin:/bin"], timeout: .seconds(10)).exitCode
    }

    @Test func aMatchPassesAndAMismatchFails() async throws {
        let dir = try TempDir()
        let file = try dir.file("node.tar.xz", "hello\n")
        let sha = "5891b5b522d5df086d0ff0b110fbd9d21bb4fc7163af34d08286a2e846f6be03"
        #expect(try await run(file, sha) == 0)
        #expect(try await run(file, sha.uppercased()) == 0)
        #expect(try await run(file, String(repeating: "0", count: 64)) != 0)
        #expect(try await run(dir.path("missing"), sha) != 0)
        #expect(try await run(file, "") != 0)
    }
}
