import Foundation
import Testing
import DownlinkKit

private func row(_ id: String, _ state: TransferState, name: String? = nil, progress: Int = 0, size: Int64? = nil,
                 down: Double = 0, up: Double = 0, eta: Double? = nil, added: Double? = nil) -> TransferRow {
    TransferRow(id: id, name: name ?? id, state: state, progress: progress, totalBytes: size, downSpeed: down,
                upSpeed: up, eta: eta, addedAt: added.map { Date(timeIntervalSince1970: $0) })
}

@Suite struct TransferFilterTests {
    let everyState = TransferState.allCases.map { row($0.rawValue, $0) }

    @Test func everyRowLandsInExactlyOneExclusiveBucket() {
        let exclusive: [TransferFilter] = [.downloading, .sharing, .paused, .finished, .error]
        for r in everyState {
            #expect(exclusive.filter { $0.matches(r) }.count == 1, "\(r.state)")
        }
    }

    @Test func bucketsByState() {
        func ids(_ f: TransferFilter) -> [String] { everyState.filter(f.matches).map(\.id) }
        #expect(ids(.all) == everyState.map(\.id))
        #expect(ids(.downloading) == ["downloading", "queued", "unknown"])
        #expect(ids(.paused) == ["paused"])
        #expect(ids(.sharing) == ["seeding"])
        #expect(ids(.finished) == ["finished"])
        #expect(ids(.error) == ["failed", "missing"])
    }

    @Test func activeMeansSomethingIsMovingEitherWay() {
        #expect(TransferFilter.active.matches(row("a", .downloading, down: 1)))
        #expect(TransferFilter.active.matches(row("b", .seeding, up: 1)))
        #expect(!TransferFilter.active.matches(row("c", .downloading)))
        #expect(!TransferFilter.active.matches(row("d", .seeding)))
        // serve can leave the last speed on a paused download.
        #expect(!TransferFilter.active.matches(row("e", .paused, down: 500)))
    }

    @Test func countsPerFilter() {
        let rows = everyState + [row("fast", .downloading, down: 10)]
        let counts = TransferFilter.counts(rows)
        #expect(counts[.all] == 9)
        #expect(counts[.active] == 1)
        #expect(counts[.downloading] == 4)
        #expect(counts[.sharing] == 1)
        #expect(counts[.paused] == 1)
        #expect(counts[.finished] == 1)
        #expect(counts[.error] == 2)
    }

    @Test func theSharingButtonSaysSharing() {
        #expect(TransferFilter.allCases.map(\.title) == ["All", "Active", "Downloading", "Sharing", "Paused", "Finished", "Error"])
    }
}

@Suite struct TransferSortTests {
    func names(_ rows: [TransferRow], _ sort: TransferSort, reversed: Bool = false) -> [String] {
        TransferQuery.apply(rows, filter: .all, text: "", sort: sort, reversed: reversed).map(\.id)
    }

    @Test func queueOrderIsTheIncomingOrder() {
        let rows = [row("b", .downloading), row("a", .finished), row("c", .paused)]
        #expect(names(rows, .queueOrder) == ["b", "a", "c"])
        #expect(names(rows, .queueOrder, reversed: true) == ["c", "a", "b"])
    }

    @Test func nameSortIsNaturalAndCaseInsensitive() {
        let rows = [row("1", .finished, name: "episode 10"), row("2", .finished, name: "Episode 2"), row("3", .finished, name: "alpha")]
        #expect(names(rows, .name) == ["3", "2", "1"])
        #expect(names(rows, .name, reversed: true) == ["1", "2", "3"])
    }

    @Test func tiesKeepQueueOrderEvenReversed() {
        let rows = [row("x", .downloading, progress: 5), row("y", .downloading, progress: 50), row("z", .downloading, progress: 5)]
        #expect(names(rows, .progress) == ["x", "z", "y"])
        #expect(names(rows, .progress, reversed: true) == ["y", "x", "z"])
    }

    @Test func unknownDatesEtasAndSizesSortLastBothWays() {
        let dated = [row("old", .downloading, added: 100), row("none", .finished), row("new", .downloading, added: 200)]
        #expect(names(dated, .dateAdded) == ["old", "new", "none"])
        #expect(names(dated, .dateAdded, reversed: true) == ["new", "old", "none"])

        let timed = [row("none", .downloading), row("slow", .downloading, eta: 600), row("soon", .downloading, eta: 5)]
        #expect(names(timed, .timeRemaining) == ["soon", "slow", "none"])
        #expect(names(timed, .timeRemaining, reversed: true) == ["slow", "soon", "none"])

        let sized = [row("none", .downloading), row("big", .finished, size: 9), row("small", .finished, size: 1)]
        #expect(names(sized, .size) == ["small", "big", "none"])
        #expect(names(sized, .size, reversed: true) == ["big", "small", "none"])
    }

    @Test func activityPutsTheBusiestFirst() {
        let rows = [row("idle", .finished), row("up", .seeding, up: 50), row("down", .downloading, down: 100)]
        #expect(names(rows, .activity) == ["down", "up", "idle"])
        let stale = [row("held", .paused, down: 900), row("slow", .downloading, down: 1)]
        #expect(names(stale, .activity) == ["slow", "held"])
    }

    @Test func stateGroupsWorkInProgressBeforeFinishedItems() {
        let rows = [row("f", .finished), row("p", .paused), row("s", .seeding), row("d", .downloading), row("e", .failed)]
        #expect(names(rows, .state) == ["d", "s", "p", "e", "f"])
    }
}

@Suite struct TransferQueryTests {
    let rows = [
        row("1", .downloading, name: "Big Buck Bunny 720p"),
        row("2", .finished, name: "Sintel 1080p"),
        row("3", .paused, name: "big buck bunny 1080p"),
    ]

    @Test func everyWordMustMatchIgnoringCase() {
        #expect(TransferQuery.apply(rows, filter: .all, text: "BUNNY 1080", sort: .queueOrder, reversed: false).map(\.id) == ["3"])
        #expect(TransferQuery.apply(rows, filter: .all, text: "  1080p  ", sort: .queueOrder, reversed: false).map(\.id) == ["2", "3"])
        #expect(TransferQuery.apply(rows, filter: .all, text: "", sort: .queueOrder, reversed: false).count == 3)
        #expect(TransferQuery.apply(rows, filter: .all, text: "tears", sort: .queueOrder, reversed: false).isEmpty)
    }

    @Test func filterTextAndSortCombine() {
        #expect(TransferQuery.apply(rows, filter: .downloading, text: "bunny", sort: .name, reversed: false).map(\.id) == ["1"])
        #expect(TransferQuery.apply(rows, filter: .all, text: "bunny", sort: .name, reversed: true).map(\.id) == ["3", "1"])
    }
}

@Suite struct TransferTextTests {
    let gb: Int64 = 1_288_490_189 // 1.20 GB

    @Test func downloading() {
        let r = row("d", .downloading, progress: 50, size: gb, down: 3_250_585, eta: 252)
        var busy = r
        busy.peers = 11
        #expect(TransferText.progressLine(busy) == "614.40 MB of 1.20 GB (50%) – 4m 12s remaining")
        #expect(TransferText.statusLine(busy) == "Downloading from 11 peers – ↓ 3.1 MB/s")
        #expect(TransferText.compactStatus(busy) == "4m 12s remaining")
    }

    @Test func downloadingEdgeCases() {
        var r = row("d", .downloading, progress: 42)
        #expect(TransferText.progressLine(r) == "42%")
        #expect(TransferText.statusLine(r) == "Stalled – no peers connected")
        r.progress = 0
        #expect(TransferText.statusLine(r) == "Finding peers…")
        #expect(TransferText.compactStatus(r) == "Finding peers…")
        r.peers = 1
        #expect(TransferText.statusLine(r) == "Downloading from 1 peer – ↓ 0 KB/s")
        r.downSpeed = 143_360
        #expect(TransferText.compactStatus(r) == "↓ 140 KB/s")
    }

    @Test func waitingPausedFailedAndUnknown() {
        let queued = row("q", .queued, progress: 50, size: gb, eta: 99)
        #expect(TransferText.progressLine(queued) == "614.40 MB of 1.20 GB (50%)")
        #expect(TransferText.statusLine(queued) == "Waiting to download…")
        #expect(TransferText.compactStatus(queued) == "Waiting…")

        let paused = row("p", .paused, progress: 7)
        #expect(TransferText.progressLine(paused) == "7%")
        #expect(TransferText.statusLine(paused) == "Paused")
        #expect(TransferText.compactStatus(paused) == "Paused")

        var failed = row("f", .failed, progress: 7)
        #expect(TransferText.statusLine(failed) == "Error: download failed")
        failed.error = "Cannot add duplicate torrent"
        #expect(TransferText.statusLine(failed) == "Error: Cannot add duplicate torrent")
        #expect(TransferText.compactStatus(failed) == "Error")

        let unknown = row("u", .unknown, progress: 3, size: gb)
        #expect(TransferText.progressLine(unknown) == "3%")
        #expect(TransferText.statusLine(unknown) == "Working…")
        #expect(TransferText.compactStatus(unknown) == "Working…")
    }

    @Test func sharingFinishedAndMissing() {
        var seed = row("s", .seeding, progress: 100, size: gb, up: 143_360)
        seed.peers = 3
        seed.uploaded = 12_582_912
        #expect(TransferText.progressLine(seed) == "1.20 GB, uploaded 12.00 MB this session")
        #expect(TransferText.statusLine(seed) == "Sharing with 3 peers – ↑ 140 KB/s")
        #expect(TransferText.compactStatus(seed) == "↑ 140 KB/s")
        seed.peers = 1
        seed.upSpeed = 0
        #expect(TransferText.statusLine(seed) == "Sharing with 1 peer – ↑ 0 KB/s")

        let done = row("f", .finished, progress: 100, size: gb)
        #expect(TransferText.progressLine(done) == "1.20 GB")
        #expect(TransferText.statusLine(done) == "Finished – not sharing")
        #expect(TransferText.compactStatus(done) == "Finished")

        let gone = row("m", .missing, progress: 100, size: gb)
        #expect(TransferText.progressLine(gone) == "1.20 GB")
        #expect(TransferText.statusLine(gone) == "Files not found")
        #expect(TransferText.compactStatus(gone) == "Files not found")
    }

    @Test func downloadedAmountForTheInspector() {
        #expect(TransferText.downloadedAmount(row("d", .downloading, progress: 50, size: gb)) == "about 614.40 MB of 1.20 GB")
        #expect(TransferText.downloadedAmount(row("d", .paused, progress: 42)) == "42%")
        #expect(TransferText.downloadedAmount(row("f", .finished, progress: 100, size: gb)) == "1.20 GB")
    }

    @Test func spokenStatusHasWordsForTheArrows() {
        var busy = row("d", .downloading, progress: 50, size: gb, down: 3_250_585)
        busy.peers = 11
        #expect(TransferText.spokenStatus(busy) == "50 percent, Downloading from 11 peers, download speed 3.1 MB/s")
        var seed = row("s", .seeding, progress: 100, up: 143_360)
        seed.peers = 1
        #expect(TransferText.spokenStatus(seed) == "100 percent, Sharing with 1 peer, upload speed 140 KB/s")
        #expect(TransferText.spokenStatus(row("p", .paused, progress: 7)) == "7 percent, Paused")
    }

    @Test func aFinishedItemWithNoKnownSize() {
        #expect(TransferText.progressLine(row("f", .finished, progress: 100)) == "Size unknown")
        var seed = row("s", .seeding, progress: 100)
        seed.uploaded = 1024
        #expect(TransferText.progressLine(seed) == "Uploaded 1.00 KB this session")
    }
}
