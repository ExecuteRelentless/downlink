import Foundation
import Testing
import DownlinkKit

/// Opt-in live end-to-end Music smoke test using a Creative Commons track (Kevin MacLeod — "Sneaky Snitch").
/// Run with: DOWNLINK_MUSIC_NETWORK_TESTS=1 swift test --filter MusicLiveSmokeTests
@MainActor
@Suite(
    .serialized,
    .enabled(
        if: ProcessInfo.processInfo.environment["DOWNLINK_MUSIC_NETWORK_TESTS"] == "1" && StagedMusicTools.built,
        "set DOWNLINK_MUSIC_NETWORK_TESTS=1 and run scripts/make-music-tools.sh"
    )
)
struct MusicLiveSmokeTests {
    static let ccTrackURL = "https://open.spotify.com/track/4pDVTrGQcpUiJ9QFhkat4n"

    @Test(.timeLimit(.minutes(3)))
    func downloadsAndTagsCreativeCommonsTrackEndToEnd() async throws {
        let dir = try TempDir()
        let suite = "downlink-music-live-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let env = AppEnvironment(
            home: FileManager.default.homeDirectoryForCurrentUser,
            stateRoot: dir.path("state"),
            defaultDownloadDir: dir.path("downloads"),
            node: InstalledTools.node,
            ytDlp: StagedMusicTools.ytDlp,
            ffmpeg: StagedMusicTools.ffmpeg,
            bundledMusicDir: StagedMusicTools.musicDir,
            ytDlpDeveloperOverride: true
        )
        let settings = Settings(defaults: defaults, defaultDownloadDir: env.defaultDownloadDir)
        let manager = MusicManager(environment: env, settings: settings)
        await manager.resolveTools()
        #expect(manager.tools != nil)

        manager.linkInput = Self.ccTrackURL
        await manager.submitLink()
        guard case .loaded(let collection) = manager.fetchPhase else {
            Issue.record("Expected loaded Spotify collection, got \(manager.fetchPhase)")
            return
        }
        #expect(collection.tracks.count == 1)
        let track = collection.tracks[0]
        #expect(track.title.contains("Sneaky Snitch"))

        let musicRoot = dir.path("downloads/Music")
        manager.enqueueTracks([track], to: musicRoot)

        let settled = await waitFor(.seconds(120)) {
            manager.items.first?.stage.isActive == false
        }
        #expect(settled)

        let finished = try #require(manager.items.first)
        #expect(finished.stage == .finished, "error: \(finished.error ?? "none")")
        let outPath = try #require(finished.outputPath)
        #expect(outPath.hasSuffix(".m4a"))
        #expect(FileManager.default.fileExists(atPath: outPath))
        let attrs = try FileManager.default.attributesOfItem(atPath: outPath)
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        #expect(size > 100_000)

        // Verify tags via bundled ffmpeg
        let probe = try await ProcessRunner.run(
            StagedMusicTools.ffmpeg,
            ["-i", outPath],
            environment: ["PATH": "/usr/bin:/bin"],
            timeout: .seconds(15)
        )
        let info = probe.stderrText + probe.stdoutText
        #expect(info.contains("Sneaky Snitch"))
        #expect(info.contains("Kevin MacLeod"))
    }
}
