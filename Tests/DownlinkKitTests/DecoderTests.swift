import Foundation
import Testing
import DownlinkKit

@Suite struct SearchDocumentDecoding {
    @Test func decodesARealSearchCapture() throws {
        let doc = try SearchDocument.decode(Fixture.data("search-ok.json"))
        #expect(doc.query == "big buck bunny")
        #expect(doc.count == 13)
        #expect(doc.results.count == 13)
        let first = try #require(doc.results.first)
        #expect(first.id == "a9df29de659e590a8ad3cb084407be38ec2ce4f2")
        #expect(first.sizeBytes == 219_538_056)
        #expect(first.seeders == 1)
        #expect(first.source == "tpb-movies")
        #expect(first.added == 1_290_433_222)
        #expect(first.magnet.hasPrefix("magnet:?xt=urn:btih:a9df29de"))
        #expect(doc.sources["bittorrented"]?.ok == false)
        #expect(doc.sources["bittorrented"]?.code == "HTTP 401")
        #expect(doc.sources.values.filter(\.ok).count == 7)
    }

    @Test func toleratesFractionalAddedAndMissingFields() throws {
        let json = """
        {"query":"x","category":"anime","count":2,"sources":{},"results":[
          {"infoHash":"ABCDEF0123456789ABCDEF0123456789ABCDEF01","name":"A","sizeBytes":10,
           "seeders":3,"leechers":null,"source":"nyaa","magnet":"magnet:?xt=urn:btih:abc","added":1732800000.75},
          {"name":"no hash, dropped"}
        ]}
        """
        let doc = try SearchDocument.decode(Data(json.utf8))
        #expect(doc.results.count == 1)
        let r = try #require(doc.results.first)
        #expect(r.id == "abcdef0123456789abcdef0123456789abcdef01")
        #expect(r.added == 1_732_800_000.75)
        #expect(r.leechers == 0)
        #expect(r.numFiles == nil)
    }

    @Test func allSourcesFailedStillDecodes() throws {
        let doc = try SearchDocument.decode(Fixture.data("search-all-failed.json"))
        #expect(doc.results.isEmpty)
        #expect(doc.allSourcesFailed)
        #expect(doc.sources["eztv"]?.error == "timed out after 20s")
    }
}

@Suite struct EngineDocumentDecoding {
    @Test func decodesTheDownloadsSnapshot() throws {
        let snap = try Snapshot.decode(Fixture.data("downloads.json"))
        #expect(snap.downloads.count == 4)
        let bunny = snap.downloads[0]
        #expect(bunny.status == .downloading)
        #expect(bunny.progress == 42)
        #expect(bunny.speed == 3_250_585)
        #expect(bunny.peers == 11)
        #expect(snap.downloads[1].status == .queued)
        #expect(snap.downloads[3].status == .unknown)
        #expect(snap.seeds.map(\.status) == [.seeding, .paused])
        #expect(snap.seeds[0].uploaded == 12_582_912)
        #expect(snap.network?.peerPort == 51413)
    }

    @Test func decodesQueueAndHistoryStateFiles() throws {
        let queue = StateFiles.decodeQueue(try Fixture.data("queue.json"))
        #expect(queue.map(\.id) == ["a9df29de659e590a8ad3cb084407be38ec2ce4f2", "2222222222222222222222222222222222222222"])
        #expect(queue[0].totalBytes == 219_538_056)
        #expect(queue[1].error == "Cannot add duplicate torrent")
        #expect(queue[0].addedAt == 1_764_350_000_000)

        let history = StateFiles.decodeHistory(try Fixture.data("history.json"))
        #expect(history.count == 2)
        #expect(history[0].dir == "/tmp/torlink-fixture/downloads")
        #expect(history[0].sizeBytes == 129_241_752)
        #expect(history[1].completedAt == 1_764_200_000_000)
    }

    @Test func addedAtMayBeFractionalOrMissing() throws {
        let json = #"[{"id":"a","addedAt":1764350000000.5},{"id":"b"},{"id":"c","addedAt":"soon"}]"#
        let queue = StateFiles.decodeQueue(Data(json.utf8))
        #expect(queue.map(\.addedAt) == [1_764_350_000_000.5, nil, nil])
    }

    @Test func aMissingOrCorruptStateFileReadsAsEmpty() throws {
        #expect(StateFiles.decodeHistory(Data("not json".utf8)).isEmpty)
        #expect(StateFiles.decodeQueue(Data("{}".utf8)).isEmpty)
    }

    @Test func theReaderPicksUpRewrittenFiles() throws {
        let dir = try TempDir()
        let reader = StateFileReader(stateDir: dir.url)
        #expect(reader.history().isEmpty)
        try dir.file("data/history.json", String(decoding: Fixture.data("history.json"), as: UTF8.self))
        #expect(reader.history().count == 2)
        // torlink writes atomically (temp file + rename), so the reader must notice a new file.
        try dir.file("data/history.json.tmp", "[]")
        _ = try FileManager.default.replaceItemAt(dir.path("data/history.json"), withItemAt: dir.path("data/history.json.tmp"))
        #expect(reader.history().isEmpty)
    }
}
