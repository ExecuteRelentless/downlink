import Foundation
import Testing
import DownlinkKit

@Suite struct TransferListTests {
    let merged: MergeResult

    init() throws {
        merged = TransferMerger.merge(MergeInput(
            snapshot: try Snapshot.decode(Fixture.data("downloads.json")),
            queue: StateFiles.decodeQueue(try Fixture.data("queue.json")),
            history: StateFiles.decodeHistory(try Fixture.data("history.json")),
            previousUploaded: ["4444444444444444444444444444444444444444": 10_485_760], elapsed: 2))
    }

    func unify(missing: Set<String> = []) -> [TransferRow] {
        TransferList.unify(downloads: merged.downloads, finished: merged.finished, missing: missing)
    }

    @Test func queueOrderIsDownloadsThenFinished() {
        #expect(unify().map(\.name) == [
            "Big Buck Bunny (2008) 720p Bluray nHD x264-NhaNc3", "Waiting One", "Broken One", "From The Future",
            "Sintel", "Tears of Steel",
        ])
        #expect(unify().map(\.state) == [.downloading, .queued, .failed, .unknown, .seeding, .finished])
    }

    @Test func aDownloadKeepsWhatTheMergerKnew() throws {
        let bunny = try #require(unify().first)
        #expect(bunny.progress == 42)
        #expect(bunny.totalBytes == 219_538_056)
        #expect(bunny.downSpeed == 3_250_585)
        #expect(bunny.upSpeed == 0)
        #expect(bunny.peers == 11)
        #expect(bunny.eta != nil)
        #expect(bunny.dir == "/tmp/torlink-fixture/downloads")
        #expect(bunny.addedAt == Date(timeIntervalSince1970: 1_764_350_000))
        #expect(bunny.completedAt == nil)
        let broken = try #require(unify().first { $0.state == .failed })
        #expect(broken.error == "Cannot add duplicate torrent")
        #expect(broken.magnet == "magnet:?xt=urn:btih:2222222222222222222222222222222222222222")
    }

    @Test func finishedItemsAreWholeAndCarryTheirSharing() throws {
        let rows = unify()
        let sintel = try #require(rows.first { $0.name == "Sintel" })
        #expect(sintel.progress == 100)
        #expect(sintel.totalBytes == 129_241_752)
        #expect(sintel.peers == 3)
        #expect(sintel.uploaded == 12_582_912)
        #expect(sintel.upSpeed == 1_048_576)
        #expect(sintel.downSpeed == 0)
        #expect(sintel.eta == nil)
        #expect(sintel.completedAt == Date(timeIntervalSince1970: 1_764_300_000))
        let tears = try #require(rows.last)
        #expect(tears.progress == 100)
        #expect(tears.peers == 0)
        #expect(tears.upSpeed == 0)
        #expect(tears.uploaded == 0)
    }

    @Test func filesNotOnDiskOrAMissingSeedReadAsMissing() {
        let tears = "5555555555555555555555555555555555555555"
        #expect(unify(missing: [tears]).last?.state == .missing)

        let gone = FinishedRow(id: "x", name: "x", sizeBytes: nil, dir: nil, completedAt: nil, magnet: nil, sharing: .missing)
        #expect(TransferList.unify(downloads: [], finished: [gone], missing: []).map(\.state) == [.missing])
    }

    @Test func aSharedItemStaysSharingEvenIfTheCheckMissedIt() {
        let sintel = "4444444444444444444444444444444444444444"
        #expect(unify(missing: [sintel]).first { $0.id == sintel }?.state == .seeding)
    }

    @Test func totalsLeaveOutPausedSpeed() {
        let stale = DownloadRow(
            id: "p", name: "p", status: .paused, progress: 5, totalBytes: nil, speed: 500, peers: 0,
            eta: nil, error: nil, magnet: nil)
        let rows = TransferList.unify(downloads: merged.downloads + [stale], finished: merged.finished, missing: [])
        let totals = TransferList.totals(rows, uploadRate: merged.uploadRate)
        #expect(totals == TransferTotals(download: 3_250_585, upload: 1_048_576))
        #expect(TransferList.totals([], uploadRate: 0) == .zero)
    }
}

// Owner 2026-11-29: "when a download is complete its bar color should change or should make a
// sound". The sound plays once per download, the moment it stops downloading because it finished.
@Suite struct CompletionTests {
    func row(_ id: String, _ state: TransferState) -> TransferRow {
        TransferRow(id: id, name: id, state: state, progress: state == .downloading ? 40 : 100, totalBytes: 10, magnet: "magnet:?xt=urn:btih:\(id)")
    }

    @Test func aDownloadThatFinishesIsAnnouncedOnce() {
        let before = [row("a", .downloading), row("b", .downloading), row("c", .finished)]
        let after = [row("a", .finished), row("b", .paused), row("c", .finished), row("d", .seeding)]
        #expect(Completion.newlyFinished(previous: before, current: after) == ["a"])
        #expect(Completion.newlyFinished(previous: after, current: after).isEmpty)
        #expect(Completion.newlyFinished(previous: [row("e", .downloading)], current: [row("e", .seeding)]) == ["e"])
    }
}

// Owner 2026-11-29: "save a copy of the magnet file in the same folder and clicking it should
// open in downlink".
@Suite struct TorrentFileTests {
    @Test func theCopyIsNamedAfterTheTorrentAndSafeForAnyDrive() {
        let folder = URL(fileURLWithPath: "/Volumes/Spare", isDirectory: true)
        #expect(TorrentCopy.destination(name: "Sintel (2010) [720p]", folder: folder).path == "/Volumes/Spare/Sintel (2010) [720p].torrent")
        #expect(TorrentCopy.destination(name: "AC/DC: Live?", folder: folder).lastPathComponent == "AC-DC- Live-.torrent")
        #expect(TorrentCopy.destination(name: "  ", folder: folder).lastPathComponent == "download.torrent")
    }

    @Test func linksAndFilesOpenedFromFinderOrABrowserAreRecognised() {
        #expect(ExternalOpen.classify(URL(string: "magnet:?xt=urn:btih:abc&dn=x")!) == .magnet("magnet:?xt=urn:btih:abc&dn=x"))
        #expect(ExternalOpen.classify(URL(fileURLWithPath: "/Users/me/Downloads/a.TORRENT")) == .torrentFile(URL(fileURLWithPath: "/Users/me/Downloads/a.TORRENT")))
        #expect(ExternalOpen.classify(URL(string: "https://example.com")!) == nil)
    }
}
