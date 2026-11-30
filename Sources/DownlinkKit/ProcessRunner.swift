import Foundation

public struct ProcessResult: Sendable {
    public var exitCode: Int32
    public var stdout: Data
    public var stderr: Data
    public var timedOut: Bool

    public init(exitCode: Int32, stdout: Data, stderr: Data, timedOut: Bool) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
        self.timedOut = timedOut
    }

    public var stdoutText: String { String(decoding: stdout, as: UTF8.self) }
    public var stderrText: String { String(decoding: stderr, as: UTF8.self) }

    /// The last 20 lines of stderr (stdout when stderr is empty), for error screens.
    public var outputTail: String {
        let text = stderrText.isEmpty ? stdoutText : stderrText
        return text.split(separator: "\n", omittingEmptySubsequences: false).suffix(20).joined(separator: "\n")
    }
}

/// Runs a child process to completion. stdout and stderr are drained concurrently so a
/// large document can never fill a pipe and stall the child; cancelling the calling task
/// (or hitting `timeout`) sends SIGTERM, then SIGKILL a second later.
public enum ProcessRunner {
    public static func run(
        _ executable: URL,
        _ arguments: [String] = [],
        environment: [String: String]? = nil,
        currentDirectory: URL? = nil,
        timeout: Duration? = nil
    ) async throws -> ProcessResult {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        if let environment { process.environment = environment }
        if let currentDirectory { process.currentDirectoryURL = currentDirectory }
        let out = Pipe(), err = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = out
        process.standardError = err

        let exit = ExitSignal()
        process.terminationHandler = { exit.fire($0.terminationStatus) }
        try process.run()
        let child = ChildHandle(pid: process.processIdentifier)

        let timer = timeout.map { limit in
            Task {
                try await Task.sleep(for: limit)
                child.markTimedOut()
                child.stop()
            }
        }

        return try await withTaskCancellationHandler {
            async let stdout = readToEnd(out.fileHandleForReading)
            async let stderr = readToEnd(err.fileHandleForReading)
            let code = await exit.wait()
            timer?.cancel()
            let result = ProcessResult(
                exitCode: code, stdout: await stdout, stderr: await stderr, timedOut: child.timedOut)
            try Task.checkCancellation()
            return result
        } onCancel: {
            child.stop()
        }
    }

    private static func readToEnd(_ handle: FileHandle) async -> Data {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: (try? handle.readToEnd()) ?? Data())
            }
        }
    }
}

/// A pid plus the TERM-then-KILL escalation, safe to call from any thread.
final class ChildHandle: @unchecked Sendable {
    let pid: pid_t
    private let lock = NSLock()
    private var _timedOut = false

    init(pid: pid_t) { self.pid = pid }

    var timedOut: Bool { lock.withLock { _timedOut } }
    func markTimedOut() { lock.withLock { _timedOut = true } }

    func stop() {
        let pid = self.pid
        kill(pid, SIGTERM)
        DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
            if kill(pid, 0) == 0 { kill(pid, SIGKILL) }
        }
    }
}

/// One-shot exit status that can be awaited before or after it fires.
final class ExitSignal: @unchecked Sendable {
    private let lock = NSLock()
    private var status: Int32?
    private var _onFire: (@Sendable (Int32) -> Void)?
    private var waiters: [ResumeOnce] = []

    /// Called once with the exit code; immediately if the signal already fired.
    var onFire: (@Sendable (Int32) -> Void)? {
        get { lock.withLock { _onFire } }
        set {
            let fired: Int32? = lock.withLock {
                if status == nil { _onFire = newValue }
                return status
            }
            if let fired { newValue?(fired) }
        }
    }

    func fire(_ code: Int32) {
        let (pending, callback) = lock.withLock {
            status = code
            defer { waiters = [] }
            return (waiters, _onFire)
        }
        pending.forEach { $0.resume(code) }
        callback?(code)
    }

    func wait() async -> Int32 {
        await wait(timeout: nil) ?? -1  // nil only comes from a timeout, and there is none
    }

    /// The exit code, or nil if the process is still running after `timeout`. Either the
    /// exit or the timer resumes the caller, whichever comes first.
    func wait(timeout: Duration?) async -> Int32? {
        await withCheckedContinuation { (continuation: CheckedContinuation<Int32?, Never>) in
            let once = ResumeOnce(continuation)
            let fired: Int32? = lock.withLock {
                if let status { return status }
                waiters.append(once)
                return nil
            }
            if let fired { return once.resume(fired) }
            guard let timeout else { return }
            Task {
                try? await Task.sleep(for: timeout)
                once.resume(nil)
            }
        }
    }

    var hasFired: Bool { lock.withLock { status != nil } }
}

/// A continuation that tolerates being resumed more than once; only the first wins.
final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Int32?, Never>?

    init(_ continuation: CheckedContinuation<Int32?, Never>) { self.continuation = continuation }

    func resume(_ value: Int32?) {
        let pending: CheckedContinuation<Int32?, Never>? = lock.withLock {
            defer { continuation = nil }
            return continuation
        }
        pending?.resume(returning: value)
    }
}
