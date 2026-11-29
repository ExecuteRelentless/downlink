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
        let doc = try await runner(["FAKE_MODE": "big", "FAKE_COUNT": "3000"]).search(query: "big", category: .movies)
        #expect(doc.results.count == 3000)
        #expect(doc.results.first?.name == "Result number 2999 with a reasonably long release name")  // most seeders first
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
        #expect(recorded == ["search", "dune part two", "--category", "movies", "--timeout", "8s"])

        // All fans out to one search per category; allShowsResultsBeforeASlowCategoryAnswers covers it.
    }

    // Owner 2026-11-29: a release name pasted with dots ("big.buck.bunny") found nothing,
    // because some sources match the text literally. Dots and underscores become spaces.
    @Test func dotsAndUnderscoresInAQuerySearchAsSpaces() async throws {
        let args = dir.path("args.txt")
        _ = try await runner(["FAKE_DOC": Fixture.url("search-ok.json").path, "FAKE_ARGS_FILE": args.path])
            .search(query: "  Big.Buck_Bunny..2008 ", category: .movies)
        let recorded = try String(contentsOf: args, encoding: .utf8).split(separator: "\n").map(String.init)
        #expect(recorded[1] == "Big Buck Bunny 2008")
        // Ordinary queries with a dot stay as typed.
        #expect(SearchRunner.searchable("Mr. Robot") == "Mr. Robot")
        #expect(SearchRunner.searchable("H.264 web") == "H.264 web")
        #expect(SearchRunner.searchable("H.264") == "H.264")
    }

    // Owner 2026-11-29: "make it very quick". torlnk prints nothing until its slowest source is
    // done, so one dead site held every result for the whole timeout. All now runs the 4
    // categories side by side and hands over results as each one answers.
    @Test(.timeLimit(.minutes(1)))
    func allShowsResultsBeforeASlowCategoryAnswers() async throws {
        let pidfile = dir.path("pids")
        let r = runner(["FAKE_DOC": Fixture.url("search-ok.json").path, "FAKE_SLOW_CATEGORY": "movies", "FAKE_PIDFILE": pidfile.path])
        let firstPartial = FirstDoc()
        let start = Date()
        let search = Task { try await r.search(query: "dune", category: .all) { doc in await firstPartial.set(doc) } }
        while await firstPartial.doc == nil, Date().timeIntervalSince(start) < 10 { try await Task.sleep(for: .milliseconds(50)) }
        let doc = try #require(await firstPartial.doc)
        #expect(Date().timeIntervalSince(start) < 5)
        #expect(!doc.results.isEmpty)
        await r.cancel()
        search.cancel()
        _ = try? await search.value
        // The hung category's process is gone too.
        let pid = try #require(Int32(String(contentsOf: pidfile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        try await Task.sleep(for: .seconds(1))
        #expect(kill(pid, 0) != 0)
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

actor FirstDoc {
    var doc: SearchDocument?
    func set(_ d: SearchDocument) { if doc == nil { doc = d } }
}

@Suite struct SearchMergeTests {
    func doc(_ category: String, _ sources: [String], _ results: [(String, Int, String)]) throws -> SearchDocument {
        let src = sources.map { "\"\($0)\":{\"ok\":true,\"count\":1,\"error\":null,\"code\":null}" }.joined(separator: ",")
        let res = results.map { "{\"infoHash\":\"\($0.0)\",\"name\":\"\($0.0)\",\"sizeBytes\":1,\"seeders\":\($0.1),\"leechers\":0,\"source\":\"\($0.2)\",\"magnet\":\"magnet:?xt=urn:btih:\($0.0)\"}" }.joined(separator: ",")
        return try SearchDocument.decode(Data("{\"query\":\"q\",\"category\":\"\(category)\",\"count\":\(results.count),\"sources\":{\(src)},\"results\":[\(res)]}".utf8))
    }

    // BitTorrented answers for both Movies and TV: one row per torrent, the best-seeded copy.
    @Test func mergingCategoriesKeepsOneRowPerTorrentMostSeededFirst() throws {
        let movies = try doc("movies", ["yts", "bittorrented"], [("aa", 5, "yts"), ("bb", 9, "bittorrented")])
        let tv = try doc("tv", ["eztv", "bittorrented"], [("bb", 12, "bittorrented"), ("cc", 1, "eztv")])
        let merged = SearchDocument.merged([movies, tv], query: "q")
        #expect(merged.results.map(\.id) == ["bb", "aa", "cc"])
        #expect(merged.results.first?.seeders == 12)
        #expect(merged.count == 3 && merged.category == "all")
        #expect(Set(merged.sources.keys) == ["yts", "bittorrented", "eztv"])
    }
}
