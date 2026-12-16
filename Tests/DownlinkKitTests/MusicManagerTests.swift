import CryptoKit
import Foundation
import Testing
import DownlinkKit

@Suite struct MusicManagerTests {
    @MainActor
    @Test func fetchesLinkDownloadsMatchesTagsAndHandlesNoMatchCancelAndRetry() async throws {
        let dir = try TempDir()
        let env = AppEnvironment(
            home: dir.url,
            stateRoot: dir.path("state"),
            defaultDownloadDir: dir.path("downloads"),
            node: dir.path("bin/node"),
            ytDlp: dir.path("bin/yt-dlp"),
            ffmpeg: dir.path("bin/ffmpeg")
        )
        try FileManager.default.createDirectory(at: dir.path("bin"), withIntermediateDirectories: true)
        for tool in ["node", "yt-dlp", "ffmpeg"] {
            try dir.executable("bin/\(tool)", printing: tool == "ffmpeg" ? "ffmpeg version 8.1.4" : "2026.12.12")
        }

        let track1 = SpotifyTrack(id: "t1", title: "Good Track", artists: ["Artist A"], album: "Album A", trackNumber: 1, year: 2024, durationMs: 180_000)
        let track2 = SpotifyTrack(id: "t2", title: "Missing Track", artists: ["Artist B"], album: "Album B", trackNumber: 2, year: 2024, durationMs: 200_000)

        let searchCalls = CallRecorder()
        let pipeline = MusicPipeline(
            fetchCollection: { _ in
                SpotifyCollection(kind: .playlist, id: "pl1", title: "Test Mix", subtitle: "Me", tracks: [track1, track2])
            },
            searchYouTube: { track, _ in
                searchCalls.record(track.id)
                if track.id == "t1" {
                    return [
                        YouTubeCandidate(
                            id: "yt1",
                            title: "Good Track",
                            channel: "Artist A - Topic",
                            uploader: "Artist A - Topic",
                            durationSeconds: 180,
                            url: URL(string: "https://www.youtube.com/watch?v=yt1")!
                        ),
                    ]
                }
                // Too long: rejected by YouTubeMatcher -> noMatch
                return [
                    YouTubeCandidate(
                        id: "yt2",
                        title: "Missing Track [1 HOUR]",
                        channel: "Random",
                        uploader: "Random",
                        durationSeconds: 3600,
                        url: URL(string: "https://www.youtube.com/watch?v=yt2")!
                    ),
                ]
            },
            downloadAudio: { _, staging, _, onProgress in
                onProgress(0.5)
                let file = staging.appendingPathComponent("audio.m4a")
                try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
                try Data("audio-bytes".utf8).write(to: file)
                onProgress(1.0)
                return file
            },
            downloadCoverArt: { _, _ in nil },
            tagAndWrite: { input, _, output, _, _, _ in
                try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data("tagged-audio".utf8).write(to: output)
                _ = input
            }
        )

        let settings = Settings(defaults: UserDefaults(suiteName: "test-\(UUID().uuidString)")!, defaultDownloadDir: env.defaultDownloadDir)
        let manager = MusicManager(environment: env, settings: settings, pipeline: pipeline)
        await manager.resolveTools()
        #expect(manager.tools != nil)

        manager.linkInput = "https://open.spotify.com/playlist/37i9dQZF1DX4UtSsGT1Sbe"
        await manager.submitLink()
        guard case .loaded(let collection) = manager.fetchPhase else {
            Issue.record("Expected loaded, got \(manager.fetchPhase)")
            return
        }
        #expect(collection.tracks.count == 2)

        manager.enqueueTracks(collection.tracks, to: env.defaultDownloadDir.appendingPathComponent("Music", isDirectory: true))
        let settled = await waitUntilMain {
            manager.items.count == 2 && manager.items.allSatisfy { !$0.stage.isActive }
        }
        #expect(settled)

        let item1 = try #require(manager.items.first { $0.track.id == "t1" })
        #expect(item1.stage == .finished)
        let expectedOut = env.defaultDownloadDir
            .appendingPathComponent("Music/Artist A/Album A/01 - Good Track.m4a").path
        #expect(item1.outputPath == expectedOut)
        #expect(FileManager.default.fileExists(atPath: expectedOut))

        let item2 = try #require(manager.items.first { $0.track.id == "t2" })
        #expect(item2.stage == .noMatch)

        // Retry noMatch item
        manager.retry(ids: [item2.id])
        let retried = await waitUntilMain {
            searchCalls.count(for: "t2") >= 2 &&
            manager.items.first { $0.track.id == "t2" }?.stage == .noMatch
        }
        #expect(retried)

        // Remove and trash file for item1
        manager.remove(ids: [item1.id], trashFiles: true)
        #expect(!manager.items.contains { $0.id == item1.id })
    }

    @MainActor
    @Test func fallsBackToBundledYtDlpWhenUpdatedBinaryFailsProbe() async throws {
        let dir = try TempDir()
        let bundled = try dir.executable("bundle/yt-dlp", printing: "2026.12.12")
        let ffmpeg = try dir.executable("bundle/ffmpeg", printing: "ffmpeg version 8.1.4")
        let store = YtDlpStore(root: dir.path("state/yt-dlp-updates"))
        let staging = try store.makeStaging()
        // Updated binary exits 1 on --version
        try dir.file("state/yt-dlp-updates/\(staging.lastPathComponent)/yt-dlp", "#!/bin/sh\nexit 1\n")
        let broken = try store.promote(staging, version: YtDlpVersion(2026, 12, 20))

        let env = AppEnvironment(
            home: dir.url,
            stateRoot: dir.path("state"),
            defaultDownloadDir: dir.path("downloads"),
            ytDlp: bundled,
            ffmpeg: ffmpeg
        )
        let settings = Settings(defaults: UserDefaults(suiteName: "test-\(UUID().uuidString)")!, defaultDownloadDir: env.defaultDownloadDir)
        let manager = MusicManager(environment: env, settings: settings)
        await manager.resolveTools()

        #expect(manager.tools?.ytDlp == bundled)
        #expect(manager.tools?.ytDlpVersion == YtDlpVersion(2026, 12, 12))
        #expect(manager.activeYtDlpOrigin == .bundled)
        #expect(store.rejected().keys.contains(broken.version))
    }
}

private final class CallRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String] = []
    func record(_ id: String) { lock.withLock { values.append(id) } }
    func count(for id: String) -> Int { lock.withLock { values.filter { $0 == id }.count } }
}

@MainActor
private func waitUntilMain(timeout: Duration = .seconds(5), _ condition: @MainActor () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(50))
    }
    return condition()
}
