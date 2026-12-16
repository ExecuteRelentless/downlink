import Foundation
import Testing
import DownlinkKit

@Suite struct SpotifyClientTests {
    @Test func paginatesLongPlaylistViaPathfinder() async throws {
        let embedHTML = try String(decoding: Fixture.data("spotify-embed-playlist.html"), as: UTF8.self)
        let page0 = Data("""
        {
          "data": { "playlistV2": { "content": {
            "totalCount": 3,
            "pagingInfo": { "limit": 2, "offset": 0 },
            "items": [
              { "itemV2": { "data": { "__typename": "Track", "uri": "spotify:track:t1", "name": "One", "trackNumber": 1, "trackDuration": { "totalMilliseconds": 180000 }, "artists": { "items": [{ "profile": { "name": "A1" } }] }, "albumOfTrack": { "name": "Alb1" } } } },
              { "itemV2": { "data": { "__typename": "Track", "uri": "spotify:track:t2", "name": "Two", "trackNumber": 2, "trackDuration": { "totalMilliseconds": 190000 }, "artists": { "items": [{ "profile": { "name": "A2" } }] }, "albumOfTrack": { "name": "Alb2" } } } }
            ]
          } } }
        }
        """.utf8)
        let page1 = Data("""
        {
          "data": { "playlistV2": { "content": {
            "totalCount": 3,
            "pagingInfo": { "limit": 2, "offset": 2 },
            "items": [
              { "itemV2": { "data": { "__typename": "Track", "uri": "spotify:track:t3", "name": "Three", "trackNumber": 3, "trackDuration": { "totalMilliseconds": 200000 }, "artists": { "items": [{ "profile": { "name": "A3" } }] }, "albumOfTrack": { "name": "Alb3" } } } }
            ]
          } } }
        }
        """.utf8)

        let client = SpotifyClient { req in
            let url = try #require(req.url)
            let ok = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            if url.path.hasPrefix("/embed/") {
                return (Data(embedHTML.utf8), ok)
            }
            if url.host == "api-partner.spotify.com" {
                let body = req.httpBody ?? Data()
                let obj = try JSONSerialization.jsonObject(with: body) as? [String: Any]
                let offset = (obj?["variables"] as? [String: Any])?["offset"] as? Int ?? 0
                return (offset == 0 ? page0 : page1, ok)
            }
            return (Data("<html></html>".utf8), ok)
        }

        let link = try #require(SpotifyLink.parse("https://open.spotify.com/playlist/37i9dQZF1DX4UtSsGT1Sbe"))
        let collection = try await client.fetchCollection(for: link)
        #expect(collection.tracks.map(\.title) == ["One", "Two", "Three"])
        #expect(collection.tracks.map(\.album) == ["Alb1", "Alb2", "Alb3"])
        #expect(collection.totalCount == 3)
        #expect(collection.warning == nil)
    }

    @Test func fallsBackToEmbedListWhenPathfinderFails() async throws {
        let embedHTML = try String(decoding: Fixture.data("spotify-embed-playlist.html"), as: UTF8.self)
        let client = SpotifyClient { req in
            let url = try #require(req.url)
            if url.host == "api-partner.spotify.com" {
                let err = HTTPURLResponse(url: url, statusCode: 400, httpVersion: nil, headerFields: nil)!
                return (Data(), err)
            }
            let ok = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (Data(embedHTML.utf8), ok)
        }
        let link = try #require(SpotifyLink.parse("https://open.spotify.com/playlist/37i9dQZF1DX4UtSsGT1Sbe"))
        let collection = try await client.fetchCollection(for: link)
        #expect(collection.tracks.count == 2)
        // Embed playlist mosaic image must never be stamped onto individual tracks.
        #expect(collection.tracks.allSatisfy { $0.coverArtURL == nil })
    }

    @Test func pathfinderSessionUsesTLS12ForApiPartnerCompatibility() {
        #expect(SpotifyClient.pathfinderSession.configuration.tlsMaximumSupportedProtocolVersion == .TLSv12)
    }

    @Test func fetchCollectionReturnsImmediatelyWithoutBlockingOnMissingTrackArt() async throws {
        let embedPlaylist = try String(decoding: Fixture.data("spotify-embed-playlist.html"), as: UTF8.self)
        let embedTrackCalled = LockedBool()

        let client = SpotifyClient { req in
            let url = try #require(req.url)
            if url.host == "api-partner.spotify.com" {
                return (Data(), HTTPURLResponse(url: url, statusCode: 400, httpVersion: nil, headerFields: nil)!)
            }
            if url.path.hasPrefix("/embed/track/") {
                embedTrackCalled.setTrue()
                return (Data(), HTTPURLResponse(url: url, statusCode: 500, httpVersion: nil, headerFields: nil)!)
            }
            let ok = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (Data(embedPlaylist.utf8), ok)
        }
        let link = try #require(SpotifyLink.parse("https://open.spotify.com/playlist/37i9dQZF1DX4UtSsGT1Sbe"))
        let collection = try await client.fetchCollection(for: link)
        #expect(collection.tracks.count == 2)
        #expect(embedTrackCalled.value == false)
        #expect(collection.tracks.allSatisfy { $0.coverArtURL == nil })
    }

    @Test func enrichesTracksLazilyWithTimeBudgetCancellationAndOEmbedFallback() async throws {
        let embedPlaylist = try String(decoding: Fixture.data("spotify-embed-playlist.html"), as: UTF8.self)
        let embedTrack = try String(decoding: Fixture.data("spotify-embed-track.html"), as: UTF8.self)
        let parsedPl = try SpotifyParser.parseEmbedHTML(embedPlaylist, kind: .playlist, id: "37i9dQZF1DX4UtSsGT1Sbe")
        let firstTrackID = try #require(parsedPl.collection.tracks.first?.id)
        let secondTrackID = try #require(parsedPl.collection.tracks.dropFirst().first?.id)

        let client = SpotifyClient { req in
            let url = try #require(req.url)
            if url.path == "/embed/track/\(firstTrackID)" {
                return (Data(embedTrack.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
            if url.path == "/embed/track/\(secondTrackID)" {
                return (Data(), HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!)
            }
            if url.path == "/oembed", url.absoluteString.contains(secondTrackID) {
                let json = Data(#"{"thumbnail_url":"https://example.test/oembed-second.jpg"}"#.utf8)
                return (json, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
            return (Data(), HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!)
        }

        let enriched = try await client.enrichMissingTrackArtwork(in: parsedPl.collection.tracks, maxLookups: 10, timeBudget: .seconds(5))
        #expect(enriched[0].coverArtURL?.absoluteString == "https://example.test/cover-640.jpg")
        #expect(enriched[1].coverArtURL?.absoluteString == "https://example.test/oembed-second.jpg")

        // Truly missing art on both endpoints returns nil rather than a wrong cover.
        let missing = try await client.fetchTrackCoverArtURL(forTrackID: "missing999")
        #expect(missing == nil)

        // Overall time budget stops slow per-track lookups promptly instead of waiting indefinitely.
        let slowClient = SpotifyClient { req in
            try await Task.sleep(for: .seconds(5))
            let url = try #require(req.url)
            return (Data(), HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!)
        }
        let clock = ContinuousClock()
        let start = clock.now
        let timedOutResult = try await slowClient.enrichMissingTrackArtwork(in: parsedPl.collection.tracks, maxLookups: 10, timeBudget: .milliseconds(80))
        #expect(clock.now - start < .seconds(2))
        #expect(timedOutResult.allSatisfy { $0.coverArtURL == nil })
    }
}

private final class LockedBool: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    var value: Bool { lock.withLock { flag } }
    func setTrue() { lock.withLock { flag = true } }
}

@Suite struct MusicQueueAndTransferIntegrationTests {
    @Test func queueStorePersistsAndResetsInFlightItemsToQueuedOnReload() throws {
        let dir = try TempDir()
        let file = dir.path("music-queue.json")
        let track = SpotifyTrack(id: "t1", title: "Carefree", artists: ["Kevin MacLeod"], album: "Calming", trackNumber: 1, year: 2014, durationMs: 206_000)
        let active = MusicItem(id: "music:t1:m4a", track: track, format: .m4a, destinationRoot: "/tmp/Music", stage: .downloading, progress: 0.45)
        let done = MusicItem(id: "music:t2:mp3", track: track, format: .mp3, destinationRoot: "/tmp/Music", stage: .finished, progress: 1.0, outputPath: "/tmp/Music/Kevin MacLeod/Calming/01 - Carefree.mp3")

        try MusicQueueStore.save([active, done], to: file)
        let reloaded = MusicQueueStore.load(from: file)
        #expect(reloaded.count == 2)
        #expect(reloaded[0].stage == .queued)
        #expect(reloaded[0].progress == 0)
        #expect(reloaded[1].stage == .finished)
        #expect(reloaded[1].outputPath == "/tmp/Music/Kevin MacLeod/Calming/01 - Carefree.mp3")
    }

    @Test func queueStoreDecodesLegacy140ItemsWithoutPlacementKey() throws {
        let dir = try TempDir()
        let file = dir.path("music-queue.json")
        let legacyJSON = """
        [
          {
            "addedAt": 0,
            "destinationRoot": "/tmp/Music",
            "format": "m4a",
            "id": "music:t1:m4a",
            "progress": 1,
            "stage": "finished",
            "track": {
              "artists": ["Artist"],
              "durationMs": 120000,
              "id": "t1",
              "title": "Song"
            }
          }
        ]
        """
        try Data(legacyJSON.utf8).write(to: file)
        let loaded = MusicQueueStore.load(from: file)
        #expect(loaded.count == 1)
        #expect(loaded[0].placement == .singleTrack)
    }

    @Test func transferRowAndTextFormatMusicStatesCorrectly() {
        let track = SpotifyTrack(id: "t1", title: "Carefree", artists: ["Kevin MacLeod"], album: "Calming", trackNumber: 1, year: 2014, durationMs: 206_000)
        let noMatchItem = MusicItem(id: "m1", track: track, format: .m4a, destinationRoot: "/tmp/Music", stage: .noMatch)
        let noMatchRow = noMatchItem.transferRow(missing: false)
        #expect(noMatchRow.state == .failed)
        #expect(noMatchRow.isMusic)
        #expect(TransferText.statusLine(noMatchRow) == "No match found")
        #expect(TransferText.compactStatus(noMatchRow) == "No match")
        #expect(TransferActions.canApply(.retry, to: noMatchRow))
        #expect(!TransferActions.canApply(.share, to: noMatchRow))

        let dlItem = MusicItem(id: "m2", track: track, format: .m4a, destinationRoot: "/tmp/Music", stage: .downloading, progress: 0.5)
        let dlRow = dlItem.transferRow(missing: false)
        #expect(dlRow.state == .downloading)
        #expect(dlRow.progress == 50)
        #expect(TransferText.statusLine(dlRow) == "Downloading audio… 50%")
        #expect(TransferActions.canApply(.pause, to: dlRow))
    }
}
