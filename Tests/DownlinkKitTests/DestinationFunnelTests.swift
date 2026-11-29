import Foundation
import Testing
import DownlinkKit

@Suite struct EngineDirResolverTests {
    let last = URL(fileURLWithPath: "/Volumes/Elements/Movies")
    let chosen = URL(fileURLWithPath: "/Volumes/NAS/Films")
    let builtIn = URL(fileURLWithPath: "/Users/me/Downloads/Downlink")

    @Test func keepsTheLastEngineFolderWhileItsDriveIsMounted() {
        let choice = EngineDirResolver.resolve(last: last, default: chosen, fallback: builtIn, mounted: ["/", "/Volumes/Elements"])
        #expect(choice == EngineDirChoice(dir: last, defaultUnavailable: false))
    }

    @Test func fallsBackToTheDefaultThenTheBuiltInFolder() {
        #expect(EngineDirResolver.resolve(last: last, default: chosen, fallback: builtIn, mounted: ["/", "/Volumes/NAS"])
            == EngineDirChoice(dir: chosen, defaultUnavailable: false))
        #expect(EngineDirResolver.resolve(last: nil, default: chosen, fallback: builtIn, mounted: ["/"])
            == EngineDirChoice(dir: builtIn, defaultUnavailable: true))
        #expect(EngineDirResolver.resolve(last: last, default: chosen, fallback: builtIn, mounted: ["/"])
            == EngineDirChoice(dir: builtIn, defaultUnavailable: true))
    }

    @Test func neverPicksAMissingMount() {
        // "Elements 1" is a different mount, not a parent of /Volumes/Elements.
        #expect(!EngineDirResolver.isReachable("/Volumes/Elements/Movies", mounted: ["/", "/Volumes/Elements 1"]))
        #expect(EngineDirResolver.isReachable("/Volumes/Elements", mounted: ["/Volumes/Elements"]))
        #expect(!EngineDirResolver.isReachable("/Volumes", mounted: ["/"]))
        #expect(EngineDirResolver.isReachable("/Users/me/Downloads", mounted: []))
        #expect(EngineDirResolver.resolve(last: nil, default: builtIn, fallback: builtIn, mounted: [])
            == EngineDirChoice(dir: builtIn, defaultUnavailable: false))
    }
}

@Suite(.serialized) struct WriteProbeTests {
    @Test func createsTheFolderAndLeavesNothingBehind() throws {
        let dir = try TempDir()
        let target = dir.path("new/deeper")
        #expect(WriteProbe.check(target, cloud: false) == .ok)
        #expect(try FileManager.default.contentsOfDirectory(atPath: target.path).isEmpty)
        #expect(WriteProbe.check(dir.path("cloud"), cloud: true) == .ok)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path("cloud").path).isEmpty)
    }

    @Test func anUnwritableFolderIsBlocked() throws {
        let dir = try TempDir()
        let locked = dir.path("locked")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        #expect(WriteProbe.check(locked, cloud: false) == .blocked)
        #expect(WriteProbe.check(locked.appendingPathComponent("sub"), cloud: true) == .blocked)
    }

    @Test func aFileInTheWayFails() throws {
        let dir = try TempDir()
        let file = try dir.file("plain", "x")
        guard case .failed = WriteProbe.check(file, cloud: false) else {
            Issue.record("a file is not a folder"); return
        }
    }
}

@Suite struct AddResultTests {
    @Test func decodesWithAndWithoutTheInfoHash() {
        #expect(AddResult.decode(Data(#"{"ok":true,"outcome":"added","infoHash":"ABC"}"#.utf8))
            == AddResult(outcome: .added, infoHash: "abc"))
        #expect(AddResult.decode(Data(#"{"ok":true,"outcome":"duplicate"}"#.utf8))
            == AddResult(outcome: .duplicate, infoHash: nil))
        #expect(AddResult.decode(Data("nope".utf8)) == AddResult(outcome: .added, infoHash: nil))
    }
}

/// A real `torlnk serve` in temp dirs. Nothing is added over the API (the first add starts
/// the torrent client), and every pre-written item is paused, so nothing reaches the network.
@Suite(.serialized, .enabled(if: InstalledTools.available, "torlnk is not installed"))
struct EngineRestartTests {
    static let id = "a9df29de659e590a8ad3cb084407be38ec2ce4f2"

    @Test(.timeLimit(.minutes(1)))
    func aRestartWithANewFolderIsHealthyAndLeavesItemsWhereTheyWere() async throws {
        let sandbox = try await EngineSandbox.make()
        let a = sandbox.dir.path("A"), b = sandbox.dir.path("B")
        let first = EngineProcess(config: sandbox.config(downloadDir: a))
        _ = try await first.start()
        let stopped = ContinuousClock.now
        #expect(await first.stop() == .exited(code: 0))

        let queue = sandbox.stateDir.appendingPathComponent("data/queue.json")
        try FileManager.default.createDirectory(at: queue.deletingLastPathComponent(), withIntermediateDirectories: true)
        try """
            [{"id": "\(Self.id)", "name": "Kept", "magnet": "magnet:?xt=urn:btih:\(Self.id)", "dir": "\(a.path)",
              "status": "paused", "progress": 0, "totalBytes": 0, "downloadedBytes": 0, "speed": 0, "peers": 0, "addedAt": 1}]
            """.write(to: queue, atomically: true, encoding: .utf8)

        let second = EngineProcess(config: sandbox.config(downloadDir: b))
        let endpoint = try await second.start()
        let restart = ContinuousClock.now - stopped
        print("engine stop-to-healthy restart: \(restart)")
        #expect(restart < .seconds(10))

        let snapshot = try await DownlinkAPI(endpoint: endpoint).downloads()
        #expect(snapshot.downloads.map(\.status) == [.paused])
        #expect(await second.stop() == .exited(code: 0))
        let saved = StateFiles.decodeQueue(try Data(contentsOf: queue))
        #expect(saved.first?.dir == a.path, "--to only affects new adds")
    }
}
