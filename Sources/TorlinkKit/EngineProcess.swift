import Foundation

public struct EngineConfig: Sendable {
    public var node: URL
    public var cli: URL
    public var environment: [String: String]
    public var downloadDir: URL
    public var pidFile: URL

    public init(node: URL, cli: URL, environment: [String: String], downloadDir: URL, pidFile: URL) {
        self.node = node
        self.cli = cli
        self.environment = environment
        self.downloadDir = downloadDir
        self.pidFile = pidFile
    }
}

public enum EngineEvent: Sendable, Equatable {
    /// torlink found its previous boot died and restored everything paused.
    case recoveredPaused
    /// serve exited while it was supposed to be running.
    case exited(code: Int32, stderrTail: String)
}

public enum EngineError: Error, Equatable {
    case failedToStart(stderrTail: String)
}

public enum StopOutcome: Equatable, Sendable {
    case exited(code: Int32)
    case killed
    case notRunning
}

/// What AppModel needs from a running engine. `EngineProcess` is the real one; tests swap in
/// fakes through `EngineRunner`.
public protocol EngineHandle: AnyObject, Sendable {
    var events: AsyncStream<EngineEvent> { get }
    var stderrTail: String { get async }
    func start() async throws -> Endpoint
    func stop() async -> StopOutcome
}

/// How AppModel probes and starts engines.
public struct EngineRunner: Sendable {
    public var probe: @Sendable (_ node: URL, _ cli: URL, _ home: URL, _ stateDir: URL) async -> Tools?
    public var make: @Sendable (EngineConfig) -> any EngineHandle

    public init(probe: @escaping @Sendable (URL, URL, URL, URL) async -> Tools?,
                make: @escaping @Sendable (EngineConfig) -> any EngineHandle) {
        self.probe = probe
        self.make = make
    }

    public static let live = EngineRunner(
        probe: { await EngineProbe.tools(node: $0, cli: $1, home: $2, stateDir: $3) },
        make: { EngineProcess(config: $0) })
}

/// Owns one `torlnk serve` child.
///
/// It runs under a small sh wrapper whose stdin is a pipe only this app holds the write end
/// of. When the app goes away for any reason, SIGKILL included, the pipe closes, the
/// wrapper's watchdog reads EOF and sends serve SIGTERM, and serve flushes its state and
/// exits. stop() uses the same path, with SIGKILL only as a 3 s fallback.
public actor EngineProcess: EngineHandle {
    /// Verified with `sleep` as the child: closing stdin kills it within a second and the
    /// child's own exit code propagates. The pid written is serve's, for the orphan sweep.
    public static let wrapperScript = #"exec 3<&0; "$@" </dev/null & child=$!; echo $child > "$TORLINK_MAC_PIDFILE"; (cat <&3 >/dev/null; kill -TERM $child 2>/dev/null) & wd=$!; wait $child; code=$?; kill $wd 2>/dev/null; exit $code"#

    public nonisolated let events: AsyncStream<EngineEvent>
    private let eventSink: AsyncStream<EngineEvent>.Continuation
    private let config: EngineConfig
    private let portPicker: @Sendable () throws -> UInt16

    private var running: Running?
    private let log = StderrLog()

    private struct Running {
        let process: Process
        let lifeline: FileHandle
        let exit: ExitSignal
        let endpoint: Endpoint
    }

    public init(config: EngineConfig, portPicker: @escaping @Sendable () throws -> UInt16 = FreePort.pick) {
        self.config = config
        self.portPicker = portPicker
        (events, eventSink) = AsyncStream.makeStream(of: EngineEvent.self, bufferingPolicy: .bufferingNewest(16))
        log.onRecovered = { [eventSink] in eventSink.yield(.recoveredPaused) }
    }

    public var stderrTail: String { log.tail }

    /// serve's own pid, as the wrapper recorded it.
    public var enginePid: pid_t? { Self.readPid(config.pidFile) }

    public func start() async throws -> Endpoint {
        if let running { return running.endpoint }
        await Self.sweepOrphan(pidFile: config.pidFile)
        try? FileManager.default.createDirectory(at: config.pidFile.deletingLastPathComponent(), withIntermediateDirectories: true)

        for _ in 0..<3 {
            let endpoint = Endpoint(port: try portPicker(), token: Self.newToken())
            let attempt = try spawn(endpoint)
            if await Self.waitUntilHealthy(endpoint, exit: attempt.exit) {
                running = attempt
                attempt.exit.onFire = { [weak self] code in Task { await self?.exited(attempt.process, code: code) } }
                return endpoint
            }
            await terminate(attempt)
        }
        throw EngineError.failedToStart(stderrTail: log.tail)
    }

    public func stop() async -> StopOutcome {
        guard let current = running else { return .notRunning }
        running = nil
        let pid = enginePid
        try? current.lifeline.close()
        if let code = await current.exit.wait(timeout: .seconds(3)) {
            try? FileManager.default.removeItem(at: config.pidFile)
            return .exited(code: code)
        }
        if let pid { kill(pid, SIGKILL) }
        kill(current.process.processIdentifier, SIGKILL)
        _ = await current.exit.wait(timeout: .seconds(2))
        try? FileManager.default.removeItem(at: config.pidFile)
        return .killed
    }

    private func exited(_ process: Process, code: Int32) {
        guard let current = running, current.process === process else { return }
        running = nil
        try? current.lifeline.close()
        eventSink.yield(.exited(code: code, stderrTail: log.tail))
    }

    private func spawn(_ endpoint: Endpoint) throws -> Running {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", Self.wrapperScript, "sh", config.node.path, config.cli.path, "serve",
                             "--host", "127.0.0.1", "--port", String(endpoint.port), "--to", config.downloadDir.path]
        var env = config.environment
        env["TORLINK_API_TOKEN"] = endpoint.token
        env["TORLINK_MAC_PIDFILE"] = config.pidFile.path
        process.environment = env

        let stdin = Pipe(), stderr = Pipe()
        process.standardInput = stdin
        // serve logs every request and Node's pipe writes are synchronous on macOS: an
        // undrained stdout would stall the engine, so it goes nowhere.
        process.standardOutput = FileHandle.nullDevice
        process.standardError = stderr
        let log = self.log
        stderr.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil } else { log.append(data) }
        }
        let exit = ExitSignal()
        process.terminationHandler = { exit.fire($0.terminationStatus) }
        try process.run()
        try? stdin.fileHandleForReading.close()
        return Running(process: process, lifeline: stdin.fileHandleForWriting, exit: exit, endpoint: endpoint)
    }

    private func terminate(_ attempt: Running) async {
        try? attempt.lifeline.close()
        if await attempt.exit.wait(timeout: .seconds(3)) == nil {
            if let pid = enginePid { kill(pid, SIGKILL) }
            kill(attempt.process.processIdentifier, SIGKILL)
            _ = await attempt.exit.wait(timeout: .seconds(2))
        }
    }

    static func waitUntilHealthy(_ endpoint: Endpoint, exit: ExitSignal) async -> Bool {
        let api = TorlinkAPI(endpoint: endpoint)
        let deadline = ContinuousClock.now + .seconds(15)
        while ContinuousClock.now < deadline, !exit.hasFired {
            if (try? await api.health(timeout: 1).ok) == true { return true }
            try? await Task.sleep(for: .milliseconds(150))
        }
        return false
    }

    /// A previous run's serve is still alive (the app was killed before its watchdog fired,
    /// or the pipe trick failed): stop it before two engines share one state dir.
    public static func sweepOrphan(pidFile: URL) async {
        guard let pid = readPid(pidFile), kill(pid, 0) == 0 else { return }
        guard let result = try? await ProcessRunner.run(
            URL(fileURLWithPath: "/bin/ps"), ["-o", "command=", "-p", String(pid)], timeout: .seconds(3)) else { return }
        let command = result.stdoutText
        guard command.contains("serve"), command.contains("torlnk") || command.contains("cli.cjs") else { return }
        kill(pid, SIGTERM)
        for _ in 0..<30 where kill(pid, 0) == 0 { try? await Task.sleep(for: .milliseconds(100)) }
        if kill(pid, 0) == 0 { kill(pid, SIGKILL) }
    }

    static func readPid(_ file: URL) -> pid_t? {
        (try? String(contentsOf: file, encoding: .utf8))
            .flatMap { pid_t($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            .flatMap { $0 > 1 ? $0 : nil }
    }

    static func newToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
}

/// The last 100 lines of serve's stderr, for the error screen.
final class StderrLog: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    private var partial = ""
    var onRecovered: (@Sendable () -> Void)?

    func append(_ data: Data) {
        var recovered = false
        lock.withLock {
            let text = partial + String(decoding: data, as: UTF8.self)
            var parts = text.components(separatedBy: "\n")
            partial = parts.removeLast()
            for line in parts {
                if line.contains("recovered from a crashed start") { recovered = true }
                lines.append(line)
            }
            if lines.count > 100 { lines.removeFirst(lines.count - 100) }
        }
        if recovered { onRecovered?() }
    }

    var tail: String {
        lock.withLock { (lines + (partial.isEmpty ? [] : [partial])).suffix(100).joined(separator: "\n") }
    }
}

public enum FreePort {
    /// Bind 127.0.0.1:0, read the port the kernel chose, close. `--port 0` cannot be used:
    /// torlnk's parsePort turns it into the default 9161.
    public static func pick() throws -> UInt16 {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EMFILE) }
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, len) } }
        guard bound == 0 else { throw POSIXError(.EADDRINUSE) }
        _ = withUnsafeMutablePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) } }
        return UInt16(bigEndian: addr.sin_port)
    }
}
