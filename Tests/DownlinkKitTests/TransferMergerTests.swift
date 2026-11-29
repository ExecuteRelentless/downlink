import Foundation
import Testing
import DownlinkKit

@Suite struct TransferMergerTests {
    let snapshot: Snapshot
    let queue: [QueueFileItem]
    let history: [HistoryFileItem]

    init() throws {
        snapshot = try Snapshot.decode(Fixture.data("downloads.json"))
        queue = StateFiles.decodeQueue(try Fixture.data("queue.json"))
        history = StateFiles.decodeHistory(try Fixture.data("history.json"))
    }

    func merge(known: [String: Int64] = [:], previous: [String: Int64] = [:], elapsed: Double = 1) -> MergeResult {
        TransferMerger.merge(MergeInput(
            snapshot: snapshot, queue: queue, history: history,
            knownSizes: known, previousUploaded: previous, elapsed: elapsed))
    }

    @Test func sizeAndEtaComeFromQueueJson() throws {
        let bunny = try #require(merge().downloads.first)
        #expect(bunny.totalBytes == 219_538_056)
        #expect(bunny.fraction == 0.42)
        // (100 - 42) / 100 * 219538056 / 3250585 = 39.17 s
        #expect(abs((bunny.eta ?? 0) - 39.17) < 0.01)
        #expect(bunny.detail == "42% of 209.37 MB · 3.1 MB/s · 11 peers · 39s left")
    }

    @Test func sizeFallsBackToTheSearchResult() throws {
        let rows = merge(known: ["1111111111111111111111111111111111111111": 1_000_000]).downloads
        let waiting = try #require(rows.first { $0.id.hasPrefix("1111") })
        #expect(waiting.totalBytes == 1_000_000)
        #expect(waiting.eta == nil)
        #expect(waiting.detail == "Waiting")
    }

    @Test func failureTextAndMagnetComeFromQueueJson() throws {
        let broken = try #require(merge().downloads.first { $0.id.hasPrefix("2222") })
        #expect(broken.status == .failed)
        #expect(broken.detail == "Cannot add duplicate torrent")
        #expect(broken.magnet == "magnet:?xt=urn:btih:2222222222222222222222222222222222222222")
    }

    @Test func statusLines() {
        func row(_ status: DownloadStatus, progress: Int, peers: Int, speed: Double = 0) -> DownloadRow {
            let snap = Snapshot(downloads: [DownloadDTO(id: "x", name: "x", status: status, progress: progress, peers: peers, speed: speed)])
            return TransferMerger.merge(MergeInput(snapshot: snap, queue: [], history: [], knownSizes: ["x": 1_073_741_824])).downloads[0]
        }
        #expect(row(.downloading, progress: 0, peers: 0).detail == "Finding peers…")
        #expect(row(.downloading, progress: 0, peers: 1).detail == "0% of 1.00 GB · 1 peer")
        #expect(row(.paused, progress: 7, peers: 0).detail == "Paused · 7% of 1.00 GB")
    }

    @Test func uploadRateIsTheDeltaBetweenPolls() throws {
        let result = merge(previous: ["4444444444444444444444444444444444444444": 10_485_760], elapsed: 2)
        let sintel = try #require(result.finished.first)
        #expect(sintel.sharing == .sharing(peers: 3, uploaded: 12_582_912, rate: 1_048_576))
        #expect(result.sharingCount == 1)
        #expect(result.uploadRate == 1_048_576)
        #expect(result.uploaded["4444444444444444444444444444444444444444"] == 12_582_912)
    }

    @Test func aFirstPollOrAServeRestartReportsNoRate() throws {
        #expect(merge().uploadRate == 0)
        let restarted = merge(previous: ["4444444444444444444444444444444444444444": 99_000_000])
        #expect(restarted.uploadRate == 0)
    }

    @Test func finishedRowsFollowHistory() throws {
        let finished = merge().finished
        #expect(finished.map(\.name) == ["Sintel", "Tears of Steel"])
        #expect(finished[1].sharing == .notSharing)
        #expect(finished[1].sizeBytes == 5_000_000_000)
        #expect(finished[1].dir == "/tmp/torlink-fixture/downloads")
        #expect(finished[1].completedAt == Date(timeIntervalSince1970: 1_764_200_000))
    }

    @Test func aMissingSeedAndAReAddedItem() {
        let snap = Snapshot(
            downloads: [DownloadDTO(id: "5555555555555555555555555555555555555555", name: "Tears of Steel", status: .downloading, progress: 3, peers: 2)],
            seeds: [SeedDTO(id: "4444444444444444444444444444444444444444", name: "Sintel", status: .missing)])
        let result = TransferMerger.merge(MergeInput(snapshot: snap, queue: [], history: history))
        #expect(result.finished.map(\.name) == ["Sintel"])
        #expect(result.finished[0].sharing == .missing)
        #expect(result.downloads.count == 1)
    }

    @Test func downloadsCarryTheirFolderAndAddedDate() throws {
        let bunny = try #require(merge().downloads.first)
        #expect(bunny.dir == "/tmp/torlink-fixture/downloads")
        #expect(bunny.addedAt == Date(timeIntervalSince1970: 1_764_350_000))
        let waiting = try #require(merge().downloads.first { $0.id.hasPrefix("1111") })
        #expect(waiting.dir == nil)
        #expect(waiting.addedAt == nil)
    }

    /// The poll where a download has just become a seed but history.json is not rewritten yet.
    @Test func aSeedWithNoHistoryEntryStillYieldsAFinishedRow() throws {
        let fresh = "6666666666666666666666666666666666666666"
        let snap = Snapshot(seeds: [
            SeedDTO(id: fresh, name: "Just Done", status: .seeding, peers: 1, uploaded: 2048),
            SeedDTO(id: "4444444444444444444444444444444444444444", name: "Sintel", status: .seeding, peers: 3),
        ])
        let result = TransferMerger.merge(MergeInput(
            snapshot: snap, queue: [], history: history, knownSizes: [fresh: 9_000]))
        #expect(result.finished.map(\.name) == ["Just Done", "Sintel", "Tears of Steel"])
        let row = result.finished[0]
        #expect(row.id == fresh)
        #expect(row.sizeBytes == 9_000)
        #expect(row.sharing == .sharing(peers: 1, uploaded: 2048, rate: 0))
        #expect(result.sharingCount == 2)
    }
}
