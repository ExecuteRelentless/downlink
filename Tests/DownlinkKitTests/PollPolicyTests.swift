import Testing
import DownlinkKit

@Suite struct PollPolicyTests {
    func snap(_ downloads: [DownloadStatus], seeds: [SeedStatus] = []) -> Snapshot {
        Snapshot(
            downloads: downloads.enumerated().map { DownloadDTO(id: "d\($0)", name: "d", status: $1, progress: 0) },
            seeds: seeds.enumerated().map { SeedDTO(id: "s\($0)", name: "s", status: $1) })
    }

    @Test func everySecondWhileDownloadingAndVisible() {
        #expect(PollPolicy.interval(snap([.downloading]), windowVisible: true) == .seconds(1))
        #expect(PollPolicy.interval(snap([.paused, .queued]), windowVisible: true) == .seconds(1))
    }

    @Test func backsOffWhenHiddenOrOnlySharing() {
        #expect(PollPolicy.interval(snap([.downloading]), windowVisible: false) == .seconds(5))
        #expect(PollPolicy.interval(snap([.paused], seeds: [.seeding]), windowVisible: true) == .seconds(5))
    }

    @Test func stopsWhenNothingIsActive() {
        #expect(PollPolicy.interval(snap([]), windowVisible: true) == nil)
        #expect(PollPolicy.interval(snap([.paused, .failed], seeds: [.paused, .missing]), windowVisible: true) == nil)
    }
}
