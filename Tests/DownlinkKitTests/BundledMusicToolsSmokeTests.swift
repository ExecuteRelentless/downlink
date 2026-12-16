import Foundation
import Testing
import DownlinkKit

@Suite struct MusicToolsManifestTests {
    @Test func readsAndWritesManifest() throws {
        let dir = try TempDir()
        let manifest = MusicToolsManifest(ytDlp: "2026.12.12", ffmpeg: "8.1.4", lame: "3.100", archs: ["arm64", "x86_64"])
        try manifest.write(to: dir.path("music"))
        let readBack = try MusicToolsManifest.read(dir.path("music"))
        #expect(readBack == manifest)
    }

    @Test func comparesYtDlpCalVerVersions() throws {
        let v1 = try #require(YtDlpVersion(parsing: "2026.12.12"))
        let v2 = try #require(YtDlpVersion(parsing: "2026.12.15"))
        let v3 = try #require(YtDlpVersion(parsing: "2026.12.15.1"))
        #expect(v1 < v2)
        #expect(v2 < v3)
        #expect(v1.description == "2026.12.12")
    }

    @Test func respectsDownlinkYtDlpEnvironmentOverride() {
        let overridePath = "/tmp/custom-ytdlp-bin/yt-dlp"
        let resolved = StagedMusicTools.resolvedYtDlp(environment: ["DOWNLINK_YTDLP": overridePath])
        #expect(resolved == URL(fileURLWithPath: overridePath).resolvingSymlinksInPath())
    }
}

/// Verifies `DOWNLINK_YTDLP` (when set, e.g. by `upstream-watch.sh`) or the staged `yt-dlp` binary directly.
@Suite(.serialized, .enabled(if: StagedMusicTools.ytDlpOverride != nil || StagedMusicTools.built, "set DOWNLINK_YTDLP or run scripts/make-music-tools.sh"))
struct YtDlpCandidateSmokeTests {
    @Test func ytDlpExecutesVersionHelpAndIgnoreConfigCleanly() async throws {
        let ytDlp = StagedMusicTools.ytDlp
        let version = try #require(await MusicToolProbe.ytDlpVersion(ytDlp))
        let failure = await YtDlpUpdateInstaller.defaultSelfTest(ytDlp, version)
        #expect(failure == nil)

        let ignoreConfig = try await ProcessRunner.run(
            ytDlp,
            ["--ignore-config", "--version"],
            environment: ["PATH": "/usr/bin:/bin"],
            timeout: .seconds(30)
        )
        #expect(ignoreConfig.exitCode == 0)
        #expect(YtDlpVersion(parsing: ignoreConfig.stdoutText) == version)
    }
}

/// The staged music tools (`scripts/make-music-tools.sh`), verified on every runnable slice.
@Suite(.serialized, .enabled(if: StagedMusicTools.built, "run scripts/make-music-tools.sh first"))
struct BundledMusicToolsSmokeTests {
    @Test func ytDlpAndFFmpegMatchManifestAndRunOnEverySlice() async throws {
        let manifest = try MusicToolsManifest.read(StagedMusicTools.musicDir)
        let archs = try BundledEngineSmokeTests.lipoArchs(StagedMusicTools.ffmpeg)
        #expect(archs.contains("arm64"))

        for arch in BundledEngineSmokeTests.runnableArchs {
            let ytdlp = try await ProcessRunner.run(
                URL(fileURLWithPath: "/usr/bin/arch"),
                ["-\(arch)", StagedMusicTools.ytDlp.path, "--version"],
                environment: ["PATH": "/usr/bin:/bin"],
                timeout: .seconds(30)
            )
            #expect(ytdlp.exitCode == 0, "\(arch) yt-dlp: \(ytdlp.outputTail)")
            if StagedMusicTools.ytDlpOverride == nil {
                #expect(YtDlpVersion(parsing: ytdlp.stdoutText)?.description == manifest.ytDlp)
            } else {
                #expect(YtDlpVersion(parsing: ytdlp.stdoutText) != nil)
            }

            let ff = try await ProcessRunner.run(
                URL(fileURLWithPath: "/usr/bin/arch"),
                ["-\(arch)", StagedMusicTools.ffmpeg.path, "-version"],
                environment: ["PATH": "/usr/bin:/bin"],
                timeout: .seconds(30)
            )
            #expect(ff.exitCode == 0, "\(arch) ffmpeg: \(ff.outputTail)")
            #expect(ff.stdoutText.contains("--disable-gpl"))
            #expect(ff.stdoutText.contains("--disable-nonfree"))
            #expect(ff.stdoutText.contains("--enable-libmp3lame"))
        }
    }

    @Test func ffmpegLinksOnlySystemLibraries() async throws {
        let otool = try await ProcessRunner.run(
            URL(fileURLWithPath: "/usr/bin/otool"),
            ["-L", StagedMusicTools.ffmpeg.path],
            environment: ["PATH": "/usr/bin:/bin"],
            timeout: .seconds(10)
        )
        #expect(otool.exitCode == 0)
        #expect(!otool.stdoutText.contains("/opt/homebrew"))
        #expect(!otool.stdoutText.contains("/usr/local"))
    }

    @Test func musicLicensesAndNoticesExist() throws {
        let licenses = StagedMusicTools.licensesDir
        #expect(FileManager.default.fileExists(atPath: licenses.appendingPathComponent("YTDLP-LICENSE.txt").path))
        #expect(FileManager.default.fileExists(atPath: licenses.appendingPathComponent("YTDLP-THIRD_PARTY_LICENSES.txt").path))
        #expect(FileManager.default.fileExists(atPath: licenses.appendingPathComponent("FFMPEG-COPYING.LGPLv2.1.txt").path))
        let notices = try String(contentsOf: licenses.appendingPathComponent("MUSIC_THIRD_PARTY_NOTICES.txt"), encoding: .utf8)
        #expect(notices.contains("yt-dlp"))
        #expect(notices.contains("FFmpeg"))
        #expect(notices.contains("LAME"))
    }
}
