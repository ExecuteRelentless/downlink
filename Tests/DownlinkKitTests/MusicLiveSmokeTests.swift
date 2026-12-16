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
        #expect(outPath == musicRoot.appendingPathComponent("Kevin MacLeod - Sneaky Snitch.m4a").path)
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

    @Test(.timeLimit(.minutes(4)))
    func downloadsRealPublicPlaylistWithDistinctPerTrackArtAndFlatLayout() async throws {
        let dir = try TempDir()
        let suite = "downlink-music-pl-live-\(UUID().uuidString)"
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

        // Public multi-artist Spotify playlist ("All Out 80s")
        manager.linkInput = "https://open.spotify.com/playlist/37i9dQZF1DX4UtSsGT1Sbe"
        await manager.submitLink()
        guard case .loaded(let collection) = manager.fetchPhase else {
            Issue.record("Expected loaded playlist, got \(manager.fetchPhase)")
            return
        }
        #expect(collection.kind == .playlist)
        #expect(collection.tracks.count >= 2)

        // Verify distinct album art URLs across tracks (never duplicated playlist mosaic).
        let firstTwo = Array(collection.tracks.prefix(2))
        let art0 = try #require(firstTwo[0].coverArtURL)
        let art1 = try #require(firstTwo[1].coverArtURL)
        #expect(art0 != art1)
        #expect(art0 != collection.coverArtURL)

        let musicRoot = dir.path("downloads/Music")
        manager.enqueueTracks(firstTwo, to: musicRoot, collection: collection)
        let settled = await waitFor(.seconds(180)) {
            manager.items.count == 2 && manager.items.allSatisfy { !$0.stage.isActive }
        }
        #expect(settled)
        for item in manager.items {
            #expect(item.stage == .finished, "error: \(item.error ?? "none")")
        }

        // Verify flat playlist folder layout and zero stray image files.
        let playlistDir = musicRoot.appendingPathComponent(
            MusicPath.sanitiseComponent(collection.title, fallback: "Playlist", maxUTF8Bytes: 240),
            isDirectory: true
        )
        let folderContents = try FileManager.default.contentsOfDirectory(at: playlistDir, includingPropertiesForKeys: nil)
        #expect(folderContents.count == 2)
        for file in folderContents {
            #expect(file.deletingLastPathComponent().standardizedFileURL == playlistDir.standardizedFileURL)
            #expect(file.pathExtension == "m4a")
            #expect(file.lastPathComponent.contains(" - "))
        }

        // Extract embedded cover art from both audio files and confirm they are valid and distinct bytes.
        var extractedCovers: [Data] = []
        for (i, item) in manager.items.enumerated() {
            let outPath = try #require(item.outputPath)
            let extracted = dir.path("extracted-\(i).jpg")
            let extractResult = try await ProcessRunner.run(
                StagedMusicTools.ffmpeg,
                ["-y", "-i", outPath, "-an", "-vcodec", "copy", extracted.path],
                environment: ["PATH": "/usr/bin:/bin"],
                timeout: .seconds(15)
            )
            #expect(extractResult.exitCode == 0, "extract failed: \(extractResult.outputTail)")
            let imgData = try Data(contentsOf: extracted)
            #expect(imgData.count > 1000)
            extractedCovers.append(imgData)
        }
        #expect(extractedCovers[0] != extractedCovers[1])
    }
}
