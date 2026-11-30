import Foundation
import Testing
import DownlinkKit

/// The whole path on real engines: a second engine runs `torlnk seed` on a three-file folder,
/// and the engine under test fetches only files 0 and 2 of it. Both are bound to the loopback
/// interface, and the only way the downloader learns of the seeder is the magnet's x.pe, so
/// nothing leaves this Mac.
@Suite(.serialized, .enabled(if: InstalledTools.available, "torlnk is not installed"))
struct RealEngineFileSelectionTests {
    /// Piece boundaries fall inside files, so the skipped middle file shares a piece with each
    /// neighbour.
    static let sizes = [50_000, 40_000, 70_000]

    func filler(_ count: Int, seed: Int) -> Data {
        Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ seed &* 17 &+ 7) })
    }

    @Test(.timeLimit(.minutes(2)))
    func onlyTheChosenFilesComplete() async throws {
        let sandbox = try await EngineSandbox.make()
        let tools = sandbox.tools
        let home = FileManager.default.homeDirectoryForCurrentUser
        let source = sandbox.dir.path("seed/Pack")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        for (i, size) in Self.sizes.enumerated() {
            try filler(size, seed: i).write(to: source.appendingPathComponent("\(i).bin"))
        }

        var env = tools.childEnvironment(home: home, stateDir: sandbox.stateDir)
        env["TORLINK_INTERFACE"] = "lo0"
        let engine = EngineProcess(config: EngineConfig(node: tools.node, cli: tools.cli, environment: env,
                                                        downloadDir: sandbox.downloads, pidFile: sandbox.pidFile))
        let api = DownlinkAPI(endpoint: try await engine.start())
        let enginePid = await engine.enginePid
        defer { if let enginePid { kill(enginePid, SIGKILL) } }
        // An engine without the patch (a developer override, an npm release) has nothing to test.
        guard try await api.health().features?.contains(EngineFeature.fileSelection) == true else {
            #expect(InstalledTools.testOverride != nil, "the staged engine must pick files")
            _ = await engine.stop()
            return
        }

        let peerPort = try FreePort.pick()
        var seedEnv = tools.childEnvironment(home: home, stateDir: sandbox.dir.path("seeder-state"))
        seedEnv["TORLINK_INTERFACE"] = "lo0"
        seedEnv["TORLINK_PEER_PORT"] = String(peerPort)
        let seeder = Process()
        seeder.executableURL = tools.node
        seeder.arguments = [tools.cli.path, "seed", source.path]
        seeder.environment = seedEnv
        let out = Pipe()
        seeder.standardOutput = out
        seeder.standardError = FileHandle.nullDevice
        try seeder.run()
        defer {
            if seeder.isRunning { kill(seeder.processIdentifier, SIGKILL) }
            seeder.waitUntilExit()
        }

        let magnet = try await firstMagnet(out.fileHandleForReading, timeout: .seconds(30))
        let hash = try #require(magnet.firstMatch(of: /btih:([0-9a-fA-F]{40})/)).1.lowercased()
        try await api.add(magnet: "magnet:?xt=urn:btih:\(hash)&dn=Pack&x.pe=127.0.0.1:\(peerPort)", seedTime: nil, files: [0, 2])

        let historyFile = sandbox.stateDir.appendingPathComponent("data/history.json")
        let finished = await waitUntil(timeout: .seconds(60)) {
            let history = (try? Data(contentsOf: historyFile)).map(StateFiles.decodeHistory) ?? []
            return history.contains { $0.id == hash }
        }
        #expect(finished, "the partial download never finished")
        let entry = ((try? Data(contentsOf: historyFile)).map(StateFiles.decodeHistory) ?? []).first { $0.id == hash }
        #expect(entry?.selectedFiles == [0, 2])
        #expect(entry?.sizeBytes == Int64(Self.sizes[0] + Self.sizes[2]))

        let landed = sandbox.downloads.appendingPathComponent("Pack")
        for i in [0, 2] {
            #expect(try Data(contentsOf: landed.appendingPathComponent("\(i).bin")) == filler(Self.sizes[i], seed: i), "file \(i)")
        }
        let skipped = try? Data(contentsOf: landed.appendingPathComponent("1.bin"))
        #expect(skipped != filler(Self.sizes[1], seed: 1), "the skipped file must not be complete")

        let files = try await api.files(id: hash)
        #expect(files?.map(\.selected) == [true, false, true])

        seeder.terminate()
        #expect(await engine.stop() == .exited(code: 0))
    }

    /// The line `torlnk seed` prints with the magnet on it.
    func firstMagnet(_ handle: FileHandle, timeout: Duration) async throws -> String {
        try await withThrowingTaskGroup(of: String?.self) { group in
            group.addTask {
                for try await line in handle.bytes.lines where line.hasPrefix("magnet:") { return line }
                return nil
            }
            group.addTask {
                try await Task.sleep(for: timeout)
                return nil
            }
            defer { group.cancelAll() }
            guard let magnet = try await group.next() ?? nil else { throw SeederSilent() }
            return magnet
        }
    }

    struct SeederSilent: Error {}
}
