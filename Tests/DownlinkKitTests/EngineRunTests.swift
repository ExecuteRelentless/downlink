import Foundation
import Testing
import DownlinkKit

/// Every torlnk child is `node <cli.cjs> …`: no shebang, no PATH lookup.
@Suite struct EngineRunTests {
    let dir: TempDir
    init() throws { dir = try TempDir() }

    /// A stand-in node: answers `--version`, otherwise runs its first argument with sh.
    func fakeNode() throws -> URL {
        let node = try dir.file("Helpers/node", """
        #!/bin/sh
        [ "$1" = "--version" ] && { echo v24.22.3; exit 0; }
        exec /bin/sh "$@"
        """)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: node.path)
        return node
    }

    @Test func childPathIsTheNodeFolderThenTheSystem() {
        let node = URL(fileURLWithPath: "/Applications/Downlink.app/Contents/Helpers/node")
        let env = Tools.childEnvironment(node: node, home: dir.url, stateDir: dir.path("state"))
        #expect(env["PATH"] == "/Applications/Downlink.app/Contents/Helpers:/usr/bin:/bin")
        #expect(env["TORLINK_STATE_DIR"] == dir.path("state").path)
        #expect(env["TORLINK_NO_WEBRTC"] == "1")
        #expect(env["TORLINK_NO_UPDATE_CHECK"] == "1")
    }

    @Test func theVersionProbeRunsTheCliThroughNodeWithTheChildEnvironment() async throws {
        let node = try fakeNode()
        // Not executable, and it answers only in the environment serve gets.
        let cli = try dir.file("engine/node_modules/torlnk/dist/cli.cjs", """
        [ "$1" = "--version" ] || exit 2
        [ "$TORLINK_NO_WEBRTC" = 1 ] && [ "$TORLINK_NO_UPDATE_CHECK" = 1 ] || exit 3
        case "$PATH" in "\(node.deletingLastPathComponent().path):"*) ;; *) exit 4 ;; esac
        echo "torlink v1.12.0"
        """)
        let tools = await EngineProbe.tools(node: node, cli: cli, home: dir.url, stateDir: dir.path("state"))
        #expect(tools == Tools(node: node, cli: cli, torlnkVersion: SemVer(1, 12, 0), nodeVersion: SemVer(24, 22, 3)))
    }

    @Test func aCliThatCannotAnswerIsNoEngine() async throws {
        let node = try fakeNode()
        let cli = try dir.file("engine/cli.cjs", "echo boom >&2; exit 1\n")
        #expect(await EngineProbe.tools(node: node, cli: cli, home: dir.url, stateDir: dir.path("state")) == nil)
        let missing = dir.path("nowhere/node")
        #expect(await EngineProbe.tools(node: missing, cli: cli, home: dir.url, stateDir: dir.path("state")) == nil)
    }
}
