import Testing
import DownlinkKit

// Expected strings come from torlink's own src/util/format.test.ts, so the app and the
// terminal print the same numbers.
@Suite struct FormatTests {
    @Test func bytes() {
        #expect(Format.bytes(0) == "0 B")
        #expect(Format.bytes(933) == "933 B")
        #expect(Format.bytes(1024) == "1.00 KB")
        #expect(Format.bytes(2_100_000_000) == "1.96 GB")
        #expect(Format.bytes(nil) == "0 B")
    }

    @Test func speed() {
        #expect(Format.speed(0) == "")
        #expect(Format.speed(5_200_000) == "5.0 MB/s")
        #expect(Format.speed(143_360) == "140 KB/s")
    }

    @Test func rateShowsZero() {
        #expect(Format.rate(0) == "0 KB/s")
        #expect(Format.rate(nil) == "0 KB/s")
        #expect(Format.rate(.infinity) == "0 KB/s")
        #expect(Format.rate(5_200_000) == "5.0 MB/s")
        #expect(Format.rate(143_360) == "140 KB/s")
    }

    @Test func compactRateForTheDockBadge() {
        #expect(Format.rateCompact(0) == "")
        #expect(Format.rateCompact(3_250_585) == "3.1 M")
        #expect(Format.rateCompact(143_360) == "140 K")
        #expect(Format.rateCompact(512) == "512 B")
    }

    @Test func counts() {
        #expect(Format.count(0) == "0")
        #expect(Format.count(9999) == "9999")
        #expect(Format.count(11500) == "12k")
        #expect(Format.count(999_600) == "1m")
        #expect(Format.count(1_500_000) == "1.5m")
        #expect(Format.count(12_000_000) == "12m")
    }

    @Test func relativeAge() {
        let now = 1_800_000_000.0
        #expect(Format.relative(now - 30, now: now) == "now")
        #expect(Format.relative(now - 125, now: now) == "2m ago")
        #expect(Format.relative(now - 3 * 3600 - 60 * 5, now: now) == "3hr 5m ago")
        #expect(Format.relative(now - 400 * 86400, now: now) == "1y ago")
        #expect(Format.relative(0, now: now) == "")
        #expect(Format.relative(nil, now: now) == "")
    }

    @Test func eta() {
        #expect(Format.eta(45) == "45s")
        #expect(Format.eta(125) == "2m 5s")
        #expect(Format.eta(3725) == "1hr 2m")
        #expect(Format.eta(90061) == "1d 1hr 1m")
        #expect(Format.eta(nil) == "")
    }
}
