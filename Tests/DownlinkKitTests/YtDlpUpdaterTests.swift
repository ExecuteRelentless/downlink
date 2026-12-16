import CryptoKit
import Foundation
import Testing
import DownlinkKit

@Suite struct YtDlpResolverAndStoreTests {
    @Test func ordersNewestUpdateThenOnePreviousThenBundledAndPrunesOlder() throws {
        let dir = try TempDir()
        let store = YtDlpStore(root: dir.path("yt-dlp-updates"))
        let bundled = YtDlpCandidate(version: YtDlpVersion(2026, 12, 12), executable: dir.path("bundle/yt-dlp"), origin: .bundled)

        let v1 = YtDlpCandidate(version: YtDlpVersion(2026, 12, 10), executable: dir.path("u1/yt-dlp"), origin: .update)
        let v2 = YtDlpCandidate(version: YtDlpVersion(2026, 12, 14), executable: dir.path("u2/yt-dlp"), origin: .update)
        let v3 = YtDlpCandidate(version: YtDlpVersion(2026, 12, 15), executable: dir.path("u3/yt-dlp"), origin: .update)
        let v4 = YtDlpCandidate(version: YtDlpVersion(2026, 12, 16), executable: dir.path("u4/yt-dlp"), origin: .update)

        try store.reject(YtDlpVersion(2026, 12, 16), reason: "broken")
        let resolution = YtDlpResolver.resolve(
            bundled: bundled,
            updates: [v1, v2, v3, v4],
            rejected: Set(store.rejected().keys)
        )
        #expect(resolution.order.map(\.version) == [v3.version, v2.version, bundled.version])
        #expect(Set(resolution.delete.map(\.version)) == [v1.version, v4.version])
    }

    @Test func storeSweepsStagingAndPersistsManifestAndRejections() throws {
        let dir = try TempDir()
        let store = YtDlpStore(root: dir.path("yt-dlp-updates"))
        let staging = try store.makeStaging()
        let bin = staging.appendingPathComponent("yt-dlp")
        try Data("#!/bin/sh\n".utf8).write(to: bin)

        let v = YtDlpVersion(2026, 12, 20)
        let promoted = try store.promote(staging, version: v)
        #expect(promoted.version == v)
        #expect(store.installed().map(\.version) == [v])

        let leftover = try store.makeStaging()
        #expect(FileManager.default.fileExists(atPath: leftover.path))
        store.sweepStaging()
        #expect(!FileManager.default.fileExists(atPath: leftover.path))
        #expect(store.installed().map(\.version) == [v])
    }
}

@Suite struct YtDlpUpdateCheckAndInstallerTests {
    @Test func parsesGitHubReleaseAndSha256Sums() throws {
        let json = """
        {
          "tag_name": "2026.12.20",
          "assets": [
            { "name": "yt-dlp_macos", "browser_download_url": "https://example.test/yt-dlp_macos" },
            { "name": "SHA2-256SUMS", "browser_download_url": "https://example.test/SHA2-256SUMS" }
          ]
        }
        """
        let release = try #require(YtDlpUpdateCheck.parseRelease(Data(json.utf8)))
        #expect(release.version == YtDlpVersion(2026, 12, 20))
        #expect(release.binaryURL.absoluteString == "https://example.test/yt-dlp_macos")
        #expect(release.sumsURL.absoluteString == "https://example.test/SHA2-256SUMS")

        let sums = """
        aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa  yt-dlp
        bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb  yt-dlp_macos
        """
        #expect(YtDlpUpdateInstaller.parseSHA256Sums(sums) == "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb")
    }

    @Test func installerVerifiesSha256SelfTestsAndPromotes() async throws {
        let dir = try TempDir()
        let store = YtDlpStore(root: dir.path("yt-dlp-updates"))
        let script = Data("#!/bin/sh\necho '2026.12.20'\n".utf8)
        let digest = SHA256.hash(data: script).map { String(format: "%02x", $0) }.joined()
        let sums = Data("\(digest)  yt-dlp_macos\n".utf8)

        let release = YtDlpLatestRelease(
            version: YtDlpVersion(2026, 12, 20),
            binaryURL: URL(string: "https://example.test/yt-dlp_macos")!,
            sumsURL: URL(string: "https://example.test/SHA2-256SUMS")!
        )

        let installer = YtDlpUpdateInstaller(
            store: store,
            download: { url in
                url.lastPathComponent == "SHA2-256SUMS" ? sums : script
            },
            selfTest: { exe, expected in
                let actual = await MusicToolProbe.ytDlpVersion(exe)
                return actual == expected ? nil : "wrong version"
            }
        )

        let outcome = await installer.install(release)
        guard case .installed(let candidate) = outcome else {
            Issue.record("Expected installed, got \(outcome)")
            return
        }
        #expect(candidate.version == YtDlpVersion(2026, 12, 20))
        #expect(store.installed().map(\.version) == [YtDlpVersion(2026, 12, 20)])
    }

    @Test func installerRejectsBadSha256WithoutPromoting() async throws {
        let dir = try TempDir()
        let store = YtDlpStore(root: dir.path("yt-dlp-updates"))
        let script = Data("#!/bin/sh\necho '2026.12.20'\n".utf8)
        let sums = Data("\(String(repeating: "0", count: 64))  yt-dlp_macos\n".utf8)
        let release = YtDlpLatestRelease(
            version: YtDlpVersion(2026, 12, 20),
            binaryURL: URL(string: "https://example.test/yt-dlp_macos")!,
            sumsURL: URL(string: "https://example.test/SHA2-256SUMS")!
        )

        let installer = YtDlpUpdateInstaller(
            store: store,
            download: { url in url.lastPathComponent == "SHA2-256SUMS" ? sums : script },
            selfTest: { _, _ in nil }
        )
        let outcome = await installer.install(release)
        guard case .failed = outcome else {
            Issue.record("Expected failed on sha256 mismatch, got \(outcome)")
            return
        }
        #expect(store.installed().isEmpty)
    }

    @Test func installerRecordsRejectionWhenSelfTestFails() async throws {
        let dir = try TempDir()
        let store = YtDlpStore(root: dir.path("yt-dlp-updates"))
        let script = Data("#!/bin/sh\necho 'broken'\n".utf8)
        let digest = SHA256.hash(data: script).map { String(format: "%02x", $0) }.joined()
        let sums = Data("\(digest)  yt-dlp_macos\n".utf8)
        let release = YtDlpLatestRelease(
            version: YtDlpVersion(2026, 12, 20),
            binaryURL: URL(string: "https://example.test/yt-dlp_macos")!,
            sumsURL: URL(string: "https://example.test/SHA2-256SUMS")!
        )

        let installer = YtDlpUpdateInstaller(
            store: store,
            download: { url in url.lastPathComponent == "SHA2-256SUMS" ? sums : script },
            selfTest: { _, _ in "--version did not answer" }
        )
        let outcome = await installer.install(release)
        #expect(outcome == .rejected(reason: "--version did not answer"))
        #expect(store.rejected() == [YtDlpVersion(2026, 12, 20): "--version did not answer"])
        #expect(store.installed().isEmpty)
    }
}
