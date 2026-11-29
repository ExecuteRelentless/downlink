import Foundation
import Testing
import DownlinkKit

/// End to end through AppModel with real peers and real search sites. Runs only with
/// DOWNLINK_NETWORK_TESTS=1: it can raise the macOS firewall or local-network prompt.
/// Everything lives in temp dirs; nothing touches ~/Downloads or the app's real state.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["DOWNLINK_NETWORK_TESTS"] == "1", "set DOWNLINK_NETWORK_TESTS=1"))
struct NetworkTierTests {
    static let bigBuckBunny = "a9df29de659e590a8ad3cb084407be38ec2ce4f2"

    @Test(.timeLimit(.minutes(10)))
    func searchDownloadPauseResumeDelete() async throws {
        let dir = try TempDir()
        let suite = "downlink-network-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let env = AppEnvironment(
            home: FileManager.default.homeDirectoryForCurrentUser,
            stateRoot: dir.path("state"), defaultDownloadDir: dir.path("downloads"),
            node: InstalledTools.node, bundledEngine: InstalledTools.engine, developerOverride: true)
        let model = AppModel(environment: env, defaults: defaults)
        model.registryFetch = { throw URLError(.cancelled) }

        await model.locateTools()
        #expect(await waitFor(.seconds(30)) { model.enginePhase == .running })

        model.query = "big buck bunny"
        model.submitSearch()
        #expect(await waitFor(.seconds(40)) {
            if case .done = model.searchPhase { true } else { false }
        })
        guard case .done(let doc) = model.searchPhase,
              let bunny = doc.results.first(where: { $0.id == Self.bigBuckBunny }) else {
            Issue.record("Big Buck Bunny not in the live results"); await model.shutdown(); return
        }

        model.download(bunny)
        #expect(model.isKnown(bunny.id))
        #expect(await waitFor(.seconds(300)) {
            (model.downloads.first { $0.id == bunny.id }?.progress ?? 0) > 0
        }, "progress should rise")
        let row = try #require(model.downloads.first { $0.id == bunny.id })
        #expect(row.totalBytes == 219_538_056, "size from queue.json once metadata arrived")

        model.pause(bunny.id)
        #expect(await waitFor(.seconds(10)) { model.downloads.first { $0.id == bunny.id }?.status == .paused })
        model.resume(bunny.id)
        #expect(await waitFor(.seconds(10)) { model.downloads.first { $0.id == bunny.id }?.status == .downloading })

        model.deleteFiles(bunny.id)
        #expect(await waitFor(.seconds(10)) { !model.isKnown(bunny.id) })
        let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: dir.path("downloads").path)) ?? []
        #expect(leftovers.isEmpty, "delete should remove the files: \(leftovers)")

        await model.shutdown()
    }
}

@MainActor
func waitFor(_ timeout: Duration, _ condition: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(100))
    }
    return condition()
}
