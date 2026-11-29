import Foundation
import Testing
import DownlinkKit

@Suite(.serialized, .enabled(if: InstalledTools.available, "torlnk is not installed"))
struct EngineProcessTests {
    @Test(.timeLimit(.minutes(1)))
    func startsHealthyAndStopsCleanlyByClosingThePipe() async throws {
        let sandbox = try await EngineSandbox.make()
        let engine = sandbox.engine()
        let endpoint = try await engine.start()

        let health = try await DownlinkAPI(endpoint: endpoint).health()
        #expect(health.ok)
        #expect(SemVer(parsing: health.version) == sandbox.tools.torlnkVersion)

        let pid = try #require(await engine.enginePid)
        #expect(isAlive(pid))

        // stop() only closes the stdin pipe and waits; exit code 0 proves the wrapper's
        // watchdog sent SIGTERM and serve shut down on its own, with no SIGKILL.
        #expect(await engine.stop() == .exited(code: 0))
        #expect(!isAlive(pid))
        #expect(!FileManager.default.fileExists(atPath: sandbox.pidFile.path))
    }

    @Test(.timeLimit(.minutes(1)))
    func stopFallsBackToSigkillWhenServeCannotExit() async throws {
        let sandbox = try await EngineSandbox.make()
        let engine = sandbox.engine()
        _ = try await engine.start()
        let pid = try #require(await engine.enginePid)
        defer { kill(pid, SIGKILL) }  // never leave a frozen serve behind, even on failure
        kill(pid, SIGSTOP)  // frozen: the watchdog's SIGTERM stays pending

        let started = ContinuousClock.now
        #expect(await engine.stop() == .killed)
        #expect(ContinuousClock.now - started < .seconds(8))
        #expect(await waitUntil { !isAlive(pid) })
    }

    @Test(.timeLimit(.minutes(1)))
    func reportsAnUnexpectedExit() async throws {
        let sandbox = try await EngineSandbox.make()
        let engine = sandbox.engine()
        _ = try await engine.start()
        let pid = try #require(await engine.enginePid)

        var events = engine.events.makeAsyncIterator()
        kill(pid, SIGKILL)
        guard case .exited(let code, _) = await events.next() else {
            Issue.record("expected an exit event"); return
        }
        #expect(code != 0)
        #expect(await engine.stop() == .notRunning)
    }

    @Test(.timeLimit(.minutes(1)))
    func aCrashDuringBootIsReportedOnTheNextStart() async throws {
        let sandbox = try await EngineSandbox.make()
        let first = sandbox.engine()
        _ = try await first.start()
        let pid = try #require(await first.enginePid)
        kill(pid, SIGKILL)  // well inside torlink's 4 s boot window
        _ = await waitUntil { !isAlive(pid) }
        _ = await first.stop()

        let second = sandbox.engine()
        var events = second.events.makeAsyncIterator()
        _ = try await second.start()
        #expect(await events.next() == .recoveredPaused)
        #expect(await second.stop() == .exited(code: 0))
    }

    @Test(.timeLimit(.minutes(1)))
    func sweepsAnOrphanedServeBeforeStarting() async throws {
        let sandbox = try await EngineSandbox.make()
        let orphanOwner = sandbox.engine()
        _ = try await orphanOwner.start()
        let orphan = try #require(await orphanOwner.enginePid)

        let engine = sandbox.engine()
        _ = try await engine.start()
        #expect(!isAlive(orphan), "the previous serve should have been terminated")
        let fresh = try #require(await engine.enginePid)
        #expect(fresh != orphan)
        #expect(await engine.stop() == .exited(code: 0))
        _ = await orphanOwner.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func leavesAnUnrelatedProcessInThePidFileAlone() async throws {
        let sandbox = try await EngineSandbox.make()
        let bystander = Process()
        bystander.executableURL = URL(fileURLWithPath: "/bin/sleep")
        bystander.arguments = ["30"]
        try bystander.run()
        defer { bystander.terminate() }
        try FileManager.default.createDirectory(at: sandbox.pidFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "\(bystander.processIdentifier)\n".write(to: sandbox.pidFile, atomically: true, encoding: .utf8)

        let engine = sandbox.engine()
        _ = try await engine.start()
        #expect(isAlive(bystander.processIdentifier))
        #expect(await engine.stop() == .exited(code: 0))
    }

    @Test(.timeLimit(.minutes(1)))
    func retriesWithANewPortWhenTheFirstIsTaken() async throws {
        let sandbox = try await EngineSandbox.make()
        let squatter = try PortSquatter()
        let ports = PortSequence([squatter.port])
        let engine = sandbox.engine { try ports.next() ?? FreePort.pick() }

        let endpoint = try await engine.start()
        #expect(endpoint.port != squatter.port)
        #expect(try await DownlinkAPI(endpoint: endpoint).health().ok)
        #expect(await engine.stop() == .exited(code: 0))
    }
}

/// Holds a listening socket on 127.0.0.1 so serve cannot bind that port.
final class PortSquatter: @unchecked Sendable {
    let fd: Int32
    let port: UInt16

    init() throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_port = 0
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, len) } }
        listen(fd, 1)
        _ = withUnsafeMutablePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) } }
        self.fd = fd
        port = UInt16(bigEndian: addr.sin_port)
    }

    deinit { close(fd) }
}

final class PortSequence: @unchecked Sendable {
    private var ports: [UInt16]
    private let lock = NSLock()
    init(_ ports: [UInt16]) { self.ports = ports }
    func next() -> UInt16? { lock.withLock { ports.isEmpty ? nil : ports.removeFirst() } }
}
