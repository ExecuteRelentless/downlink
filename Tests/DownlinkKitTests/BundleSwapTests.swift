import Foundation
import Testing
import DownlinkKit

/// `swap.sh` on temp dirs with a stub open command. Every script run here is awaited.
@Suite struct BundleSwapTests {
    let dir: TempDir
    init() throws { dir = try TempDir() }

    /// A pid above macOS's pid_max: never a running process.
    static let gonePid: pid_t = 999_999

    var parent: URL { dir.path("Apps") }
    var opened: URL { dir.path("opened.txt") }
    var result: URL { dir.path("install-result") }

    @discardableResult
    func makeApp(_ url: URL, marker: String, executable: Bool = true) throws -> URL {
        let bin = url.appendingPathComponent("Contents/MacOS/Downlink")
        try FileManager.default.createDirectory(at: bin.deletingLastPathComponent(), withIntermediateDirectories: true)
        try marker.write(to: bin, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: executable ? 0o755 : 0o644], ofItemAtPath: bin.path)
        return url
    }

    func marker(_ app: URL) -> String? {
        try? String(contentsOf: app.appendingPathComponent("Contents/MacOS/Downlink"), encoding: .utf8)
    }

    /// Writes the target, the stage with the new copy, the script and the stub opener.
    func prepare(name: String = "Downlink.app", newCopy: Bool = true, newExecutable: Bool = true) throws -> (target: URL, stage: URL, script: URL, opener: URL) {
        let target = try makeApp(parent.appendingPathComponent(name), marker: "old")
        let stage = parent.appendingPathComponent(".Downlink-update-\(UUID().uuidString).noindex")
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
        if newCopy { try makeApp(stage.appendingPathComponent(name), marker: "new", executable: newExecutable) }
        let script = dir.path("swap.sh")
        try BundleSwap.script.write(to: script, atomically: true, encoding: .utf8)
        let opener = try dir.file("open-stub.sh", "#!/bin/sh\nprintf '%s\\n' \"$@\" >> '\(opened.path)'\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: opener.path)
        return (target, stage, script, opener)
    }

    func swap(_ p: (target: URL, stage: URL, script: URL, opener: URL), pid: pid_t = gonePid,
              enginePidFile: URL? = nil, wait: Int = 1) async throws -> ProcessResult {
        let args = BundleSwap.arguments(pid: pid, enginePidFile: enginePidFile ?? dir.path("engine.pid"), target: p.target,
                                        stageDir: p.stage, resultFile: result, version: "1.2.1", opener: p.opener)
        return try await ProcessRunner.run(URL(fileURLWithPath: "/bin/sh"), [p.script.path] + args,
                                           environment: ["PATH": "/usr/bin:/bin", "DOWNLINK_SWAP_WAIT": "\(wait)",
                                                         "DOWNLINK_SWAP_ENGINE_WAIT": "1"],
                                           timeout: .seconds(20))
    }

    var resultText: String? { try? String(contentsOf: result, encoding: .utf8) }
    var openedLines: [String] { (try? String(contentsOf: opened, encoding: .utf8))?.split(separator: "\n").map(String.init) ?? [] }

    @Test func theNewCopyReplacesTheOldAndReopens() async throws {
        let p = try prepare()
        let run = try await swap(p)
        #expect(run.exitCode == 0, "\(run.outputTail)")
        #expect(marker(p.target) == "new")
        #expect(!FileManager.default.fileExists(atPath: p.stage.path), "the stage and the old copy are gone")
        #expect(resultText == "installed version=1.2.1\n")
        #expect(openedLines == [p.target.path])
    }

    @Test func namesWithSpacesQuotesAndParenthesesSurvive() async throws {
        let p = try prepare(name: #"Down 'link' "x" (2) $HOME.app"#)
        let run = try await swap(p)
        #expect(run.exitCode == 0, "\(run.outputTail)")
        #expect(marker(p.target) == "new")
        #expect(openedLines == [p.target.path])
    }

    @Test func aFailedMoveInPutsTheOldCopyBack() async throws {
        let p = try prepare(newCopy: false)
        let run = try await swap(p)
        #expect(run.exitCode != 0)
        #expect(marker(p.target) == "old")
        #expect(resultText?.hasPrefix("failed step=in\n") == true)
        #expect(!FileManager.default.fileExists(atPath: p.stage.path))
        #expect(openedLines == [p.target.path], "the old app reopens")
    }

    @Test func aNewCopyThatCantRunIsRolledBack() async throws {
        let p = try prepare(newExecutable: false)
        let run = try await swap(p)
        #expect(run.exitCode != 0)
        #expect(marker(p.target) == "old")
        #expect(resultText?.hasPrefix("failed step=in\n") == true)
        #expect(openedLines == [p.target.path])
    }

    @Test func aFailedMoveAsideLeavesEverythingAlone() async throws {
        let p = try prepare()
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: parent.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: parent.path) }
        let run = try await swap(p)
        #expect(run.exitCode != 0)
        #expect(marker(p.target) == "old")
        let text = resultText ?? ""
        #expect(text.hasPrefix("failed step=aside\n"))
        #expect(text.contains("ermission denied") || text.contains("not permitted"), "mv's own message is kept: \(text)")
        #expect(openedLines == [p.target.path])
    }

    @Test func aStillRunningAppLeavesEverythingAloneAndNothingIsKilled() async throws {
        let p = try prepare()
        let sleeper = Process()
        sleeper.executableURL = URL(fileURLWithPath: "/bin/sleep")
        sleeper.arguments = ["30"]
        try sleeper.run()
        defer { sleeper.terminate(); sleeper.waitUntilExit() }
        let run = try await swap(p, pid: sleeper.processIdentifier, wait: 1)
        #expect(run.exitCode != 0)
        #expect(sleeper.isRunning, "the script never kills anything")
        #expect(marker(p.target) == "old")
        #expect(resultText == "failed step=wait\n")
        #expect(!FileManager.default.fileExists(atPath: p.stage.path))
        #expect(openedLines.isEmpty, "the app is still open; nothing to reopen")
    }

    @Test func anEngineStillRunningAfterItsWaitLeavesEverythingAlone() async throws {
        let p = try prepare()
        let engine = Process()
        engine.executableURL = URL(fileURLWithPath: "/bin/sleep")
        engine.arguments = ["30"]
        try engine.run()
        defer { engine.terminate(); engine.waitUntilExit() }
        let pidFile = try dir.file("engine.pid", "\(engine.processIdentifier)\n")
        let run = try await swap(p, enginePidFile: pidFile)
        #expect(run.exitCode != 0)
        #expect(engine.isRunning)
        #expect(marker(p.target) == "old")
        #expect(resultText == "failed step=wait\n")
        #expect(openedLines.isEmpty)
    }

    @Test func aStaleEnginePidFileDoesntBlockTheSwap() async throws {
        let p = try prepare()
        let pidFile = try dir.file("engine.pid", "\(Self.gonePid)\n")
        let run = try await swap(p, enginePidFile: pidFile)
        #expect(run.exitCode == 0, "\(run.outputTail)")
        #expect(marker(p.target) == "new")
    }

    @Test func theScriptParses() async throws {
        let script = try dir.file("swap.sh", BundleSwap.script)
        #expect(try await ProcessRunner.run(URL(fileURLWithPath: "/bin/sh"), ["-n", script.path]).exitCode == 0)
    }
}

/// The detached launcher that starts `swap.sh` just before the app quits.
@Suite struct BundleSwapLauncherTests {
    @Test func theChildDoesNotHoldAPipesWriteEndAndOutlivesItsLauncher() async throws {
        let dir = try TempDir()
        let marker = dir.path("done")
        let log = dir.path("install.log")
        // Stands in for the engine lifeline. A raw pipe(2), so no close-on-exec flag helps.
        var fds: [Int32] = [0, 0]
        #expect(pipe(&fds) == 0)
        let reader = FileHandle(fileDescriptor: fds[0], closeOnDealloc: true)
        try DetachedLauncher.spawn(URL(fileURLWithPath: "/bin/sh"),
                                   ["-c", "sleep 1; echo ran; echo ok > \"$0\"", marker.path], log: log)
        close(fds[1])
        let start = ContinuousClock.now
        _ = reader.readDataToEndOfFile()
        #expect(ContinuousClock.now - start < .milliseconds(500), "EOF at once: the child didn't inherit the write end")

        for _ in 0..<50 where !FileManager.default.fileExists(atPath: marker.path) {
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(FileManager.default.fileExists(atPath: marker.path), "it ran to the end without being awaited")
        try await Task.sleep(for: .milliseconds(100))
        #expect(try String(contentsOf: log, encoding: .utf8) == "ran\n")
    }
}
