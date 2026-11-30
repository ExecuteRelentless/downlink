import Foundation
import Testing
import DownlinkKit

@Suite struct AppUpdateCheckTests {
    func manifest(_ version: String = "1.2.1", name: String? = nil, size: Int64 = 68_557_096, minOS: String = "15.0") -> UpdateManifest {
        UpdateManifest(version: version, build: "1", minOS: minOS,
                       dmg: .init(name: name ?? "Downlink-\(version).dmg", size: size, sha256: String(repeating: "0", count: 64)),
                       notes: nil)
    }

    let running = SemVer(1, 2, 0)
    let macOS = SemVer(15, 4, 0)

    @Test func aNewerVersionIsOffered() {
        #expect(AppUpdateCheck.evaluate(manifest(), running: running, macOS: macOS) == .offer(manifest()))
        #expect(AppUpdateCheck.evaluate(manifest("2.0.0"), running: running, macOS: macOS) == .offer(manifest("2.0.0")))
    }

    @Test func equalIsUpToDateAndOlderIsIgnored() {
        #expect(AppUpdateCheck.evaluate(manifest("1.2.0"), running: running, macOS: macOS) == .upToDate)
        #expect(AppUpdateCheck.evaluate(manifest("1.1.9"), running: running, macOS: macOS) == .upToDate, "a replayed old manifest never downgrades")
    }

    @Test func theVersionIsComparedBeforeTheOtherFields() {
        // Spec check 3 before check 4: an equal or older release is up to date whatever else it says.
        #expect(AppUpdateCheck.evaluate(manifest("1.2.0", name: "odd.dmg", size: 5), running: running, macOS: macOS) == .upToDate)
        #expect(AppUpdateCheck.evaluate(manifest("1.1.0", minOS: "soon"), running: running, macOS: macOS) == .upToDate)
    }

    @Test func aVersionThatIsNotPlainMajorMinorPatchIsInvalid() {
        for bad in ["v1.2.1", "1.2", "1.2.1-beta", "Downlink 1.2.1", ""] {
            #expect(AppUpdateCheck.evaluate(manifest(bad, name: "Downlink-1.2.1.dmg"), running: running, macOS: macOS) == .invalid, "\(bad)")
        }
    }

    @Test func theDiskImageMustBeNamedForTheVersion() {
        #expect(AppUpdateCheck.evaluate(manifest(name: "Downlink-1.2.0.dmg"), running: running, macOS: macOS) == .invalid)
        #expect(AppUpdateCheck.evaluate(manifest(name: "../Downlink-1.2.1.dmg"), running: running, macOS: macOS) == .invalid)
        #expect(AppUpdateCheck.evaluate(manifest(name: "Downlink-1.2.1-arm64.dmg"), running: running, macOS: macOS) == .invalid)
    }

    @Test func theSizeMustBeBetweenOneMegabyteAndOneGigabyte() {
        #expect(AppUpdateCheck.evaluate(manifest(size: 999_999), running: running, macOS: macOS) == .invalid)
        #expect(AppUpdateCheck.evaluate(manifest(size: 1_000_000), running: running, macOS: macOS) == .offer(manifest(size: 1_000_000)))
        #expect(AppUpdateCheck.evaluate(manifest(size: 1_000_000_000), running: running, macOS: macOS) == .offer(manifest(size: 1_000_000_000)))
        #expect(AppUpdateCheck.evaluate(manifest(size: 1_000_000_001), running: running, macOS: macOS) == .invalid)
    }

    @Test func aNewerMacOSRequirementIsSaidAndNotOffered() {
        #expect(AppUpdateCheck.evaluate(manifest(minOS: "16"), running: running, macOS: macOS) == .needsNewerMacOS(manifest(minOS: "16")))
        #expect(AppUpdateCheck.evaluate(manifest(minOS: "15.5"), running: running, macOS: macOS) == .needsNewerMacOS(manifest(minOS: "15.5")))
        #expect(AppUpdateCheck.evaluate(manifest(minOS: "15.4"), running: running, macOS: macOS) == .offer(manifest(minOS: "15.4")))
        #expect(AppUpdateCheck.evaluate(manifest(minOS: "14"), running: running, macOS: macOS) == .offer(manifest(minOS: "14")))
        #expect(AppUpdateCheck.evaluate(manifest(minOS: "soon"), running: running, macOS: macOS) == .invalid)
    }

    @Test func theAutomaticCheckIsDueAfter24HoursWhenTheToggleIsOn() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(AppUpdateCheck.isDue(lastCheck: nil, autoCheck: true, now: now))
        #expect(!AppUpdateCheck.isDue(lastCheck: now.addingTimeInterval(-23 * 3600), autoCheck: true, now: now))
        #expect(AppUpdateCheck.isDue(lastCheck: now.addingTimeInterval(-24 * 3600), autoCheck: true, now: now))
        #expect(!AppUpdateCheck.isDue(lastCheck: nil, autoCheck: false, now: now))
        #expect(AppUpdateCheck.isDue(lastCheck: now.addingTimeInterval(3600), autoCheck: true, now: now),
                "a clock set back doesn't block checks forever")
    }

    @Test func theFeedIsTheLatestReleaseAssetAndTheDMGComesFromTheVersionTag() {
        let feed = AppUpdateFeed(base: nil)
        #expect(feed.manifestURL.absoluteString == "https://github.com/ExecuteRelentless/downlink/releases/latest/download/update.json")
        #expect(feed.dmgURL(manifest()).absoluteString == "https://github.com/ExecuteRelentless/downlink/releases/download/v1.2.1/Downlink-1.2.1.dmg")
        #expect(feed.releasePage("1.2.1").absoluteString == "https://github.com/ExecuteRelentless/downlink/releases/tag/v1.2.1")
    }

    @Test func aRehearsalBaseServesBothFiles() {
        let file = AppUpdateFeed(base: URL(string: "file:///tmp/build.nosync/")!)
        #expect(file.manifestURL.absoluteString == "file:///tmp/build.nosync/update.json")
        #expect(file.dmgURL(manifest()).absoluteString == "file:///tmp/build.nosync/Downlink-1.2.1.dmg")
        let noSlash = AppUpdateFeed(base: URL(string: "https://example.test/r")!)
        #expect(noSlash.manifestURL.absoluteString == "https://example.test/r/update.json")
    }

    @Test func onlyHTTPSAndFileBasesAreAccepted() {
        #expect(AppUpdateFeed.base(from: "https://example.test/r") == URL(string: "https://example.test/r"))
        #expect(AppUpdateFeed.base(from: "file:///tmp/x/") == URL(string: "file:///tmp/x/"))
        #expect(AppUpdateFeed.base(from: "http://example.test/r") == nil)
        #expect(AppUpdateFeed.base(from: "/tmp/x") == nil)
        #expect(AppUpdateFeed.base(from: nil) == nil)
    }
}
