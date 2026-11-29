import Foundation
import Testing
import DownlinkKit

@Suite struct SearchRunnerTests {
    let dir: TempDir
    let fake: URL
    init() throws {
        dir = try TempDir()
        fake = dir.path("torlnk")
        try FileManager.default.copyItem(at: Fixture.url("fake-torlnk.sh"), to: fake)
        // Not executable: the runner must hand it to node, never rely on a shebang.
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: fake.path)
    }

    /// `/bin/sh` stands in for node: `sh <cli> search …` runs the fake the way node runs cli.cjs.
    static let node = URL(fileURLWithPath: "/bin/sh")

    func runner(_ env: [String: String]) -> SearchRunner {
        SearchRunner(node: Self.node, cli: fake, environment: env.merging(["PATH": "/usr/bin:/bin"]) { a, _ in a })
    }

    @Test(.timeLimit(.minutes(1)))
    func drainsLargeOutputOnBothPipes() async throws {
        let doc = try await runner(["FAKE_MODE": "big", "FAKE_COUNT": "3000"]).search(query: "big", category: .all)
        #expect(doc.results.count == 3000)
        #expect(doc.results.last?.name == "Result number 2999 with a reasonably long release name")
    }

    @Test func exitOneStillReturnsTheDocument() async throws {
        let doc = try await runner(["FAKE_MODE": "fail", "FAKE_DOC": Fixture.url("search-all-failed.json").path])
            .search(query: "ubuntu", category: .tv)
        #expect(doc.allSourcesFailed)
    }

    @Test func passesQueryCategoryAndTimeout() async throws {
        let args = dir.path("args.txt")
        _ = try await runner(["FAKE_DOC": Fixture.url("search-ok.json").path, "FAKE_ARGS_FILE": args.path])
            .search(query: "dune part two", category: .movies)
        let recorded = try String(contentsOf: args, encoding: .utf8).split(separator: "\n").map(String.init)
        #expect(recorded == ["search", "dune part two", "--category", "movies", "--timeout", "20s"])

        _ = try await runner(["FAKE_DOC": Fixture.url("search-ok.json").path, "FAKE_ARGS_FILE": args.path])
            .search(query: "dune", category: .all)
        let all = try String(contentsOf: args, encoding: .utf8).split(separator: "\n").map(String.init)
        #expect(all == ["search", "dune", "--timeout", "20s"])
    }

    @Test(.timeLimit(.minutes(1)))
    func aNewSearchKillsTheOldOne() async throws {
        let pidfile = dir.path("slow.pid")
        let slowRunner = runner([
            "FAKE_MODE": "slow", "FAKE_PIDFILE": pidfile.path, "FAKE_DOC": Fixture.url("search-ok.json").path,
        ])
        let first = Task { try await slowRunner.search(query: "slow", category: .all) }
        let pid = try await waitForPid(pidfile)

        await slowRunner.cancel()
        await #expect(throws: CancellationError.self) { try await first.value }
        #expect(kill(pid, 0) != 0, "the slow torlnk process should be gone")
    }

    @Test(.timeLimit(.minutes(1)))
    func lateOutputFromASupersededSearchIsDiscarded() async throws {
        let pidfile = dir.path("slow.pid")
        let shared = try SharedModeRunner(fake: fake, pidfile: pidfile)
        let first = Task { try await shared.runner.search(query: "slow", category: .all) }
        let pid = try await waitForPid(pidfile)
        try "ok".write(to: shared.modeFile, atomically: true, encoding: .utf8)

        let second = try await shared.runner.search(query: "big buck bunny", category: .all)
        #expect(second.count == 13)
        await #expect(throws: CancellationError.self) { try await first.value }
        #expect(kill(pid, 0) != 0)
    }

    func waitForPid(_ file: URL) async throws -> pid_t {
        for _ in 0..<200 {
            if let text = try? String(contentsOf: file, encoding: .utf8),
               let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)) { return pid }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw CancellationError()
    }
}

/// One runner whose fake reads its mode from a file, so the first search can be slow and
/// the second fast through the same SearchRunner.
struct SharedModeRunner {
    let runner: SearchRunner
    let modeFile: URL

    init(fake: URL, pidfile: URL) throws {
        modeFile = pidfile.deletingLastPathComponent().appendingPathComponent("mode")
        try "slow".write(to: modeFile, atomically: true, encoding: .utf8)
        let wrapper = pidfile.deletingLastPathComponent().appendingPathComponent("torlnk-modal")
        try """
        #!/bin/sh
        FAKE_MODE=$(cat "\(modeFile.path)") exec /bin/sh "\(fake.path)" "$@"
        """.write(to: wrapper, atomically: true, encoding: .utf8)
        runner = SearchRunner(node: SearchRunnerTests.node, cli: wrapper, environment: [
            "PATH": "/usr/bin:/bin", "FAKE_PIDFILE": pidfile.path, "FAKE_DOC": Fixture.url("search-ok.json").path,
        ])
    }
}
