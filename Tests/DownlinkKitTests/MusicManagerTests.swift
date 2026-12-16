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
            enrichTrackArtwork: { _, _, _ in [:] },
            fetchTrackCoverArtURL: { _ in nil },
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

        manager.enqueueTracks(collection.tracks, to: env.defaultDownloadDir.appendingPathComponent("Music", isDirectory: true), collection: collection)
        let settled = await waitUntilMain {
            manager.items.count == 2 && manager.items.allSatisfy { !$0.stage.isActive }
        }
        #expect(settled)

        let item1 = try #require(manager.items.first { $0.track.id == "t1" })
        #expect(item1.stage == .finished)
        let expectedOut = env.defaultDownloadDir
            .appendingPathComponent("Music/Test Mix/Artist A - Good Track.m4a").path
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

    @MainActor
    @Test func cancelThenImmediateRetryDoesNotRunDuplicateWorkers() async throws {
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

        let counter = ConcurrencyCounter()
        let firstAttemptStarted = AsyncLatch()
        let allowFirstAttemptExit = AsyncLatch()

        let track = SpotifyTrack(id: "t-cancel", title: "Slow Song", artists: ["Artist"], album: "Album", trackNumber: 1, durationMs: 180_000)
        let pipeline = MusicPipeline(
            fetchCollection: { _ in SpotifyCollection(kind: .track, id: "t-cancel", title: "Slow Song", subtitle: "Artist", tracks: [track]) },
            enrichTrackArtwork: { _, _, _ in [:] },
            fetchTrackCoverArtURL: { _ in nil },
            searchYouTube: { _, _ in
                [YouTubeCandidate(id: "yt-c", title: "Slow Song", channel: "Artist - Topic", durationSeconds: 180, url: URL(string: "https://www.youtube.com/watch?v=yt-c")!)]
            },
            downloadAudio: { _, staging, _, _ in
                let attempt = counter.enter()
                defer { counter.exit() }
                try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
                let file = staging.appendingPathComponent("audio.m4a")
                try Data("bytes".utf8).write(to: file)
                if attempt == 1 {
                    firstAttemptStarted.signal()
                    await allowFirstAttemptExit.wait()
                    throw CancellationError()
                }
                return file
            },
            downloadCoverArt: { _, _ in nil },
            tagAndWrite: { _, _, output, _, _, _ in
                try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data("tagged".utf8).write(to: output)
            }
        )

        let settings = Settings(defaults: UserDefaults(suiteName: "test-\(UUID().uuidString)")!, defaultDownloadDir: env.defaultDownloadDir)
        let manager = MusicManager(environment: env, settings: settings, pipeline: pipeline)
        await manager.resolveTools()

        manager.enqueueTracks([track], to: env.defaultDownloadDir.appendingPathComponent("Music", isDirectory: true))
        await firstAttemptStarted.wait()

        let id = MusicItem.makeID(trackID: track.id, format: .m4a)
        manager.cancel(ids: [id])
        manager.retry(ids: [id])

        // Give the runtime a chance to wrongly spawn a second worker while worker 1 is still alive.
        try? await Task.sleep(for: .milliseconds(100))
        #expect(counter.maxConcurrent == 1)

        allowFirstAttemptExit.signal()
        let settled = await waitUntilMain { manager.items.first?.stage == .finished }
        #expect(settled)
        #expect(counter.maxConcurrent == 1)
        #expect(counter.totalAttempts == 2)
    }

    @MainActor
    @Test func concurrentDuplicateTitlesMoveAtomicallyWithoutFileExistsError() async throws {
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

        let t1 = SpotifyTrack(id: "d1", title: "Same Song", artists: ["Same Artist"], album: "Same Album", trackNumber: 1, durationMs: 180_000)
        let t2 = SpotifyTrack(id: "d2", title: "Same Song", artists: ["Same Artist"], album: "Same Album", trackNumber: 1, durationMs: 180_000)
        let t3 = SpotifyTrack(id: "d3", title: "Same Song", artists: ["Same Artist"], album: "Same Album", trackNumber: 1, durationMs: 180_000)

        let readyCount = LockedCounter()
        let releaseTagging = AsyncLatch()

        let pipeline = MusicPipeline(
            fetchCollection: { _ in SpotifyCollection(kind: .playlist, id: "p", title: "P", subtitle: "S", tracks: [t1, t2, t3]) },
            enrichTrackArtwork: { _, _, _ in [:] },
            fetchTrackCoverArtURL: { _ in nil },
            searchYouTube: { tr, _ in
                [YouTubeCandidate(id: tr.id, title: "Same Song", channel: "Same Artist - Topic", durationSeconds: 180, url: URL(string: "https://www.youtube.com/watch?v=\(tr.id)")!)]
            },
            downloadAudio: { _, staging, _, _ in
                try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
                let f = staging.appendingPathComponent("audio.m4a")
                try Data("a".utf8).write(to: f)
                return f
            },
            downloadCoverArt: { _, _ in nil },
            tagAndWrite: { _, _, output, _, _, _ in
                try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data("tagged".utf8).write(to: output)
                if readyCount.increment() == 3 {
                    releaseTagging.signal()
                }
                await releaseTagging.wait()
            }
        )

        let settings = Settings(defaults: UserDefaults(suiteName: "test-\(UUID().uuidString)")!, defaultDownloadDir: env.defaultDownloadDir)
        let manager = MusicManager(environment: env, settings: settings, pipeline: pipeline)
        await manager.resolveTools()
        manager.enqueueTracks([t1, t2, t3], to: env.defaultDownloadDir.appendingPathComponent("Music", isDirectory: true))

        let settled = await waitUntilMain { manager.items.count == 3 && manager.items.allSatisfy { !$0.stage.isActive } }
        #expect(settled)
        #expect(manager.items.allSatisfy { $0.stage == .finished })
        let paths = Set(manager.items.compactMap(\.outputPath))
        #expect(paths.count == 3)
    }

    @MainActor
    @Test func revertYtDlpToBuiltInIsBlockedWhileDownloadsAreActive() async throws {
        let dir = try TempDir()
        let bundled = try dir.executable("bundle/yt-dlp", printing: "2026.12.12")
        let ffmpeg = try dir.executable("bundle/ffmpeg", printing: "ffmpeg version 8.1.4")
        let store = YtDlpStore(root: dir.path("state/yt-dlp-updates"))
        let staging = try store.makeStaging()
        let stagedScript = try dir.executable("state/yt-dlp-updates/\(staging.lastPathComponent)/yt-dlp", printing: "2026.12.20")
        _ = stagedScript
        let updated = try store.promote(staging, version: YtDlpVersion(2026, 12, 20))

        let started = AsyncLatch()
        let finish = AsyncLatch()
        let track = SpotifyTrack(id: "act1", title: "Active Song", artists: ["Artist"], durationMs: 180_000)
        let pipeline = MusicPipeline(
            fetchCollection: { _ in SpotifyCollection(kind: .track, id: "act1", title: "Active Song", subtitle: "Artist", tracks: [track]) },
            enrichTrackArtwork: { _, _, _ in [:] },
            fetchTrackCoverArtURL: { _ in nil },
            searchYouTube: { _, _ in
                [YouTubeCandidate(id: "yt", title: "Active Song", channel: "Artist - Topic", durationSeconds: 180, url: URL(string: "https://www.youtube.com/watch?v=yt")!)]
            },
            downloadAudio: { _, stagingDir, _, _ in
                started.signal()
                await finish.wait()
                try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
                let f = stagingDir.appendingPathComponent("audio.m4a")
                try Data("x".utf8).write(to: f)
                return f
            },
            downloadCoverArt: { _, _ in nil },
            tagAndWrite: { _, _, output, _, _, _ in
                try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data("y".utf8).write(to: output)
            }
        )

        let env = AppEnvironment(
            home: dir.url,
            stateRoot: dir.path("state"),
            defaultDownloadDir: dir.path("downloads"),
            ytDlp: bundled,
            ffmpeg: ffmpeg
        )
        let settings = Settings(defaults: UserDefaults(suiteName: "test-\(UUID().uuidString)")!, defaultDownloadDir: env.defaultDownloadDir)
        let manager = MusicManager(environment: env, settings: settings, pipeline: pipeline)
        await manager.resolveTools()
        #expect(manager.activeYtDlpOrigin == .update)

        manager.enqueueTracks([track], to: env.defaultDownloadDir.appendingPathComponent("Music", isDirectory: true))
        await started.wait()
        #expect(manager.hasActiveWorkers)

        // Attempt revert mid-download: must be blocked so the updated binary isn't deleted under the running worker.
        await manager.revertYtDlpToBuiltIn()
        #expect(manager.activeYtDlpOrigin == .update)
        #expect(FileManager.default.fileExists(atPath: updated.executable.path))

        finish.signal()
        let settled = await waitUntilMain { !manager.hasActiveWorkers && manager.items.first?.stage == .finished }
        #expect(settled)

        // Once workers finish, revert works cleanly.
        await manager.revertYtDlpToBuiltIn()
        #expect(manager.activeYtDlpOrigin == .bundled)
        #expect(manager.tools?.ytDlp == bundled)
        #expect(!FileManager.default.fileExists(atPath: updated.executable.path))
    }

    @MainActor
    @Test func passesDistinctPerTrackCoverArtToTaggingAndLeavesNoExtraCoverFiles() async throws {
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

        let t1 = SpotifyTrack(id: "c1", title: "Track One", artists: ["Artist 1"], album: "Album 1", durationMs: 180_000, coverArtURL: URL(string: "https://example.test/art-1.jpg"))
        let t2 = SpotifyTrack(id: "c2", title: "Track Two", artists: ["Artist 2"], album: "Album 2", durationMs: 180_000, coverArtURL: URL(string: "https://example.test/art-2.png"))
        let t3 = SpotifyTrack(id: "c3", title: "Track Three", artists: ["Artist 3"], album: "Album 3", durationMs: 180_000, coverArtURL: nil)

        let taggedCovers = CoverRecorder()
        let pipeline = MusicPipeline(
            fetchCollection: { _ in SpotifyCollection(kind: .playlist, id: "pl", title: "Mix", subtitle: "Me", coverArtURL: URL(string: "https://example.test/playlist-mosaic.jpg"), tracks: [t1, t2, t3]) },
            enrichTrackArtwork: { _, _, _ in [:] },
            fetchTrackCoverArtURL: { _ in nil },
            searchYouTube: { tr, _ in
                [YouTubeCandidate(id: tr.id, title: tr.title, channel: "\(tr.primaryArtist) - Topic", durationSeconds: 180, url: URL(string: "https://www.youtube.com/watch?v=\(tr.id)")!)]
            },
            downloadAudio: { _, staging, _, _ in
                try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
                let f = staging.appendingPathComponent("audio.m4a")
                try Data("a".utf8).write(to: f)
                return f
            },
            downloadCoverArt: { url, staging in
                try? FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
                let file = staging.appendingPathComponent("cover-\(url.lastPathComponent)")
                try? Data(url.absoluteString.utf8).write(to: file)
                return file
            },
            tagAndWrite: { _, cover, output, track, _, _ in
                let coverPayload = cover.flatMap { try? String(contentsOf: $0, encoding: .utf8) }
                taggedCovers.record(track.id, coverPayload)
                try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data("tagged".utf8).write(to: output)
            }
        )

        let settings = Settings(defaults: UserDefaults(suiteName: "test-\(UUID().uuidString)")!, defaultDownloadDir: env.defaultDownloadDir)
        let manager = MusicManager(environment: env, settings: settings, pipeline: pipeline)
        await manager.resolveTools()

        let musicRoot = env.defaultDownloadDir.appendingPathComponent("Music", isDirectory: true)
        manager.enqueueTracks([t1, t2, t3], to: musicRoot)
        let settled = await waitUntilMain { manager.items.count == 3 && manager.items.allSatisfy { !$0.stage.isActive } }
        #expect(settled)
        #expect(manager.items.allSatisfy { $0.stage == .finished })

        #expect(taggedCovers.value(for: "c1") == "https://example.test/art-1.jpg")
        #expect(taggedCovers.value(for: "c2") == "https://example.test/art-2.png")
        #expect(taggedCovers.value(for: "c3") == nil)

        // Ensure no stray cover image files were left anywhere under musicRoot.
        let enumerator = FileManager.default.enumerator(at: musicRoot, includingPropertiesForKeys: nil)
        let files = (enumerator?.allObjects as? [URL] ?? []).filter { !$0.hasDirectoryPath }
        #expect(files.allSatisfy { $0.pathExtension == "m4a" })
    }

    @MainActor
    @Test func failsClearlyWithoutTouchingFilesystemWhenExternalDriveIsUnplugged() async throws {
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

        let track = SpotifyTrack(id: "ext1", title: "Offline Drive Song", artists: ["Artist"], durationMs: 180_000)
        let unpluggedRoot = URL(fileURLWithPath: "/Volumes/Unplugged Passport/Music", isDirectory: true)
        let searchCalls = CallRecorder()
        let pipeline = MusicPipeline(
            fetchCollection: { _ in SpotifyCollection(kind: .track, id: "ext1", title: "Offline Drive Song", subtitle: "Artist", tracks: [track]) },
            enrichTrackArtwork: { _, _, _ in [:] },
            fetchTrackCoverArtURL: { _ in nil },
            searchYouTube: { tr, _ in
                searchCalls.record(tr.id)
                return [YouTubeCandidate(id: "yt-ext", title: "Offline Drive Song", channel: "Artist - Topic", durationSeconds: 180, url: URL(string: "https://www.youtube.com/watch?v=yt-ext")!)]
            },
            downloadAudio: { _, staging, _, _ in
                try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
                let f = staging.appendingPathComponent("audio.m4a")
                try Data("a".utf8).write(to: f)
                return f
            },
            downloadCoverArt: { _, _ in nil },
            tagAndWrite: { _, _, output, _, _, _ in
                try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data("tagged".utf8).write(to: output)
            },
            isDestinationReachable: { _ in false }
        )

        let suite = "test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = Settings(defaults: defaults, defaultDownloadDir: env.defaultDownloadDir)
        let manager = MusicManager(environment: env, settings: settings, pipeline: pipeline)
        await manager.resolveTools()

        manager.enqueueTracks([track], to: unpluggedRoot)
        let settled = await waitUntilMain { manager.items.first?.stage.isActive == false }
        #expect(settled)

        let item = try #require(manager.items.first)
        #expect(item.stage == .failed)
        #expect(item.error?.contains("Unplugged Passport") == true)
        #expect(item.error?.contains("isn't connected") == true)
        #expect(searchCalls.count(for: "ext1") == 0)
        #expect(!FileManager.default.fileExists(atPath: "/Volumes/Unplugged Passport"))
    }

    @MainActor
    @Test func persistsMusicDestinationAndResolvesNearestExistingDirectory() async throws {
        let dir = try TempDir()
        let suite = "test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let chosen = dir.path("external/MusicFolder")
        let env = AppEnvironment(
            home: dir.url,
            stateRoot: dir.path("state"),
            defaultDownloadDir: dir.path("downloads"),
            ytDlp: try dir.executable("bin/yt-dlp", printing: "2026.12.12"),
            ffmpeg: try dir.executable("bin/ffmpeg", printing: "ffmpeg version 8.1.4")
        )

        let s1 = Settings(defaults: defaults, defaultDownloadDir: env.defaultDownloadDir)
        let m1 = MusicManager(environment: env, settings: s1)
        m1.destination = chosen

        // Reload with fresh Settings & MusicManager backed by the same defaults: destination persists.
        let s2 = Settings(defaults: defaults, defaultDownloadDir: env.defaultDownloadDir)
        let m2 = MusicManager(environment: env, settings: s2)
        #expect(m2.destination?.standardizedFileURL.path == chosen.standardizedFileURL.path)

        // Resetting returns to default nil.
        m2.destination = nil
        let m3 = MusicManager(environment: env, settings: Settings(defaults: defaults, defaultDownloadDir: env.defaultDownloadDir))
        #expect(m3.destination == nil)

        // nearestExistingDirectory walks up past folders not yet created on disk.
        let deepNew = dir.path("a/b/c")
        #expect(MusicPath.nearestExistingDirectory(deepNew).standardizedFileURL == dir.url.standardizedFileURL)
    }

    @MainActor
    @Test func defaultReachabilitySkipsVolumeScanOutsideVolumesAndDetachesUnderVolumes() async {
        let scanCalls = LockedCounter()
        let mainThreadFlags = ThreadRecorder()

        let bootOK = await MusicPipeline.defaultIsDestinationReachable("/Users/someone/Downloads/Music") {
            _ = scanCalls.increment()
            mainThreadFlags.record(Thread.isMainThread)
            return []
        }
        #expect(bootOK == true)
        #expect(scanCalls.value == 0)

        let volumeOK = await MusicPipeline.defaultIsDestinationReachable("/Volumes/Passport/Music") {
            _ = scanCalls.increment()
            mainThreadFlags.record(Thread.isMainThread)
            return ["/Volumes/Passport"]
        }
        #expect(volumeOK == true)
        #expect(scanCalls.value == 1)
        #expect(mainThreadFlags.allOffMainThread)
    }

    @MainActor
    @Test func downloadMusicClearsNoticeWhenFallbackDestinationFailsLaterChecks() async throws {
        let dir = try TempDir()
        let suite = "test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let env = AppEnvironment(
            home: dir.url,
            stateRoot: dir.path("state"),
            defaultDownloadDir: dir.path("downloads"),
            ytDlp: try dir.executable("bin/yt-dlp", printing: "2026.12.12"),
            ffmpeg: try dir.executable("bin/ffmpeg", printing: "ffmpeg version 8.1.4")
        )
        let settings = Settings(defaults: defaults, defaultDownloadDir: env.defaultDownloadDir)
        // Main downloads folder lives on an unplugged USB drive; fallback default is env.defaultDownloadDir/Music.
        settings.downloadDir = URL(fileURLWithPath: "/Volumes/MissingUSB/Downloads", isDirectory: true)
        // Block the fallback Downloads root so WriteProbe fails cleanly after fallback selection.
        try FileManager.default.createDirectory(at: env.defaultDownloadDir, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: env.defaultDownloadDir.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: env.defaultDownloadDir.path) }

        let model = AppModel(environment: env, defaults: defaults)
        let responder = Task {
            while !Task.isCancelled {
                if model.alert != nil { model.answer(.ok) }
                try? await Task.sleep(for: .milliseconds(20))
            }
        }
        defer { responder.cancel() }
        let track = SpotifyTrack(id: "fb1", title: "Fallback Song", artists: ["Artist"], durationMs: 180_000)
        let accepted = await model.downloadMusic([track])
        #expect(accepted == false)
        #expect(model.notice == nil)
        #expect(model.music.items.isEmpty)
    }

    @MainActor
    @Test func lazyArtworkEnrichmentCancelsOnNewLinkAndDownloadTimeLookupRecoversNilArt() async throws {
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

        let plTrack1 = SpotifyTrack(id: "lazy1", title: "Lazy One", artists: ["A1"], durationMs: 180_000, coverArtURL: nil)
        let plTrack2 = SpotifyTrack(id: "lazy2", title: "Lazy Two", artists: ["A2"], durationMs: 180_000, coverArtURL: nil)
        let albumTrack = SpotifyTrack(id: "alb1", title: "Instant Album Track", artists: ["B1"], album: "Alb", durationMs: 180_000, coverArtURL: URL(string: "https://example.test/alb.jpg"))

        let firstEnrichCancelled = AsyncLatch()
        let enrichStarted = AsyncLatch()
        let lookupCalls = CallRecorder()
        let taggedCovers = CoverRecorder()

        let pipeline = MusicPipeline(
            fetchCollection: { link in
                if link.id == "37i9dQZF1DX4UtSsGT1Sbe" {
                    return SpotifyCollection(kind: .playlist, id: link.id, title: "Mix", subtitle: "Me", tracks: [plTrack1, plTrack2])
                }
                return SpotifyCollection(kind: .album, id: link.id, title: "Alb", subtitle: "B1", tracks: [albumTrack])
            },
            enrichTrackArtwork: { _, _, _ in
                enrichStarted.signal()
                do {
                    try await Task.sleep(for: .seconds(10))
                } catch is CancellationError {
                    firstEnrichCancelled.signal()
                    throw CancellationError()
                }
                return [:]
            },
            fetchTrackCoverArtURL: { trackID in
                lookupCalls.record(trackID)
                if trackID == "lazy1" {
                    return URL(string: "https://example.test/lazy1-art.jpg")
                }
                return nil
            },
            searchYouTube: { tr, _ in
                [YouTubeCandidate(id: tr.id, title: tr.title, channel: "\(tr.primaryArtist) - Topic", durationSeconds: 180, url: URL(string: "https://www.youtube.com/watch?v=\(tr.id)")!)]
            },
            downloadAudio: { _, staging, _, _ in
                try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
                let f = staging.appendingPathComponent("audio.m4a")
                try Data("a".utf8).write(to: f)
                return f
            },
            downloadCoverArt: { url, staging in
                try? FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
                let f = staging.appendingPathComponent("cover.jpg")
                try? Data(url.absoluteString.utf8).write(to: f)
                return f
            },
            tagAndWrite: { _, cover, output, track, _, _ in
                taggedCovers.record(track.id, cover.flatMap { try? String(contentsOf: $0, encoding: .utf8) })
                try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data("tagged".utf8).write(to: output)
            }
        )

        let settings = Settings(defaults: UserDefaults(suiteName: "test-\(UUID().uuidString)")!, defaultDownloadDir: env.defaultDownloadDir)
        let manager = MusicManager(environment: env, settings: settings, pipeline: pipeline)
        await manager.resolveTools()

        // 1. Pasting playlist returns immediately (.loaded), starts lazy enrichment, and cancels on a new link.
        manager.linkInput = "https://open.spotify.com/playlist/37i9dQZF1DX4UtSsGT1Sbe"
        await manager.submitLink()
        guard case .loaded(let firstLoaded) = manager.fetchPhase else {
            Issue.record("Expected loaded playlist, got \(manager.fetchPhase)")
            return
        }
        #expect(firstLoaded.id == "37i9dQZF1DX4UtSsGT1Sbe")
        await enrichStarted.wait()

        manager.linkInput = "https://open.spotify.com/album/5Z9iiGl2FcIfa3BMiv6OIw"
        await firstEnrichCancelled.wait() // Cancelled as soon as a new link is pasted/submitted

        await manager.submitLink()
        guard case .loaded(let secondLoaded) = manager.fetchPhase else {
            Issue.record("Expected loaded album, got \(manager.fetchPhase)")
            return
        }
        #expect(secondLoaded.id == "5Z9iiGl2FcIfa3BMiv6OIw")

        // 2. Download-time art lookup: resolves lazy1, embeds nothing for lazy2, and skips lookup for albumTrack.
        let musicRoot = env.defaultDownloadDir.appendingPathComponent("Music", isDirectory: true)
        manager.enqueueTracks([plTrack1, plTrack2, albumTrack], to: musicRoot)
        let settled = await waitUntilMain { manager.items.count == 3 && manager.items.allSatisfy { !$0.stage.isActive } }
        #expect(settled)

        #expect(lookupCalls.count(for: "lazy1") == 1)
        #expect(lookupCalls.count(for: "lazy2") == 1)
        #expect(lookupCalls.count(for: "alb1") == 0)
        #expect(taggedCovers.value(for: "lazy1") == "https://example.test/lazy1-art.jpg")
        #expect(taggedCovers.value(for: "lazy2") == nil)
        #expect(taggedCovers.value(for: "alb1") == "https://example.test/alb.jpg")
        #expect(manager.items.first { $0.track.id == "lazy1" }?.track.coverArtURL?.absoluteString == "https://example.test/lazy1-art.jpg")
    }
}

private final class ThreadRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var flags: [Bool] = []
    func record(_ isMain: Bool) { lock.withLock { flags.append(isMain) } }
    var allOffMainThread: Bool { lock.withLock { !flags.isEmpty && flags.allSatisfy { !$0 } } }
}

private final class CoverRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String: String?] = [:]
    func record(_ id: String, _ value: String?) { lock.withLock { entries[id] = value } }
    func value(for id: String) -> String? { lock.withLock { entries[id] ?? nil } }
}

private final class ConcurrencyCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var current = 0
    private(set) var maxConcurrent = 0
    private(set) var totalAttempts = 0

    @discardableResult
    func enter() -> Int {
        lock.withLock {
            current += 1
            totalAttempts += 1
            maxConcurrent = max(maxConcurrent, current)
            return totalAttempts
        }
    }

    func exit() {
        lock.withLock { current -= 1 }
    }
}

private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func increment() -> Int {
        lock.withLock {
            count += 1
            return count
        }
    }
}

private final class AsyncLatch: @unchecked Sendable {
    private let lock = NSLock()
    private var fired = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func signal() {
        let toResume: [CheckedContinuation<Void, Never>] = lock.withLock {
            guard !fired else { return [] }
            fired = true
            let w = waiters
            waiters.removeAll()
            return w
        }
        toResume.forEach { $0.resume() }
    }

    func wait() async {
        let already = lock.withLock { fired }
        if already { return }
        await withCheckedContinuation { cont in
            let resumeNow = lock.withLock { () -> Bool in
                if fired { return true }
                waiters.append(cont)
                return false
            }
            if resumeNow { cont.resume() }
        }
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
