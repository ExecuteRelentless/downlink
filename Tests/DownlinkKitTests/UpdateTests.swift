import Foundation
import Testing
import DownlinkKit

@Suite struct UpdateCheckTests {
    @Test func comparesVersions() {
        #expect(UpdateCheck.isNewer("1.12.0", than: SemVer(1, 11, 1)))
        #expect(UpdateCheck.isNewer("2.0.0", than: SemVer(1, 99, 99)))
        #expect(!UpdateCheck.isNewer("1.11.1", than: SemVer(1, 11, 1)))
        #expect(!UpdateCheck.isNewer("1.9.9", than: SemVer(1, 11, 1)))
        #expect(!UpdateCheck.isNewer("not a version", than: SemVer(1, 11, 1)))
    }

    @Test func checksAtMostOnceADay() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(UpdateCheck.isDue(lastCheck: nil, now: now))
        #expect(!UpdateCheck.isDue(lastCheck: now.addingTimeInterval(-23 * 3600), now: now))
        #expect(UpdateCheck.isDue(lastCheck: now.addingTimeInterval(-24 * 3600), now: now))
    }

    @Test func readsTheRegistryAnswer() async {
        let newer = await UpdateCheck.latest(installed: SemVer(1, 11, 1)) { Data(#"{"name":"torlnk","version":"1.12.0"}"#.utf8) }
        #expect(newer == LatestRelease(version: SemVer(1, 12, 0), nodeRange: nil))
        let engines = await UpdateCheck.latest(installed: SemVer(1, 11, 1)) {
            Data(#"{"name":"torlnk","version":"2.0.0","engines":{"node":">=26"}}"#.utf8)
        }
        #expect(engines == LatestRelease(version: SemVer(2, 0, 0), nodeRange: ">=26"))
        let same = await UpdateCheck.latest(installed: SemVer(1, 11, 1)) { Data(#"{"version":"1.11.1"}"#.utf8) }
        #expect(same == nil)
        let broken = await UpdateCheck.latest(installed: SemVer(1, 11, 1)) { throw URLError(.notConnectedToInternet) }
        #expect(broken == nil)
    }

    @Test func majorVersionsPastOneAreUntested() {
        #expect(!EngineResolver.isUntested(SemVer(1, 40, 0)))
        #expect(EngineResolver.isUntested(SemVer(2, 0, 0)))
    }
}
