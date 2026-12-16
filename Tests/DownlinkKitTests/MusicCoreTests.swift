import Foundation
import Testing
import DownlinkKit

@Suite struct SpotifyLinkTests {
    @Test(arguments: [
        ("https://open.spotify.com/track/4cOdK2wGLETKBW3PvgPWqT?si=abc123", SpotifyKind.track, "4cOdK2wGLETKBW3PvgPWqT"),
        ("https://open.spotify.com/intl-fr/album/5Z9iiGl2FcIfa3BMiv6OIw", SpotifyKind.album, "5Z9iiGl2FcIfa3BMiv6OIw"),
        ("open.spotify.com/playlist/37i9dQZF1DX4UtSsGT1Sbe", SpotifyKind.playlist, "37i9dQZF1DX4UtSsGT1Sbe"),
        ("spotify:artist:4fSMtiyC6lF5BUO1tUMWMs", SpotifyKind.artist, "4fSMtiyC6lF5BUO1tUMWMs"),
    ])
    func parsesValidLinks(_ input: String, kind: SpotifyKind, id: String) throws {
        let link = try #require(SpotifyLink.parse(input))
        #expect(link.kind == kind)
        #expect(link.id == id)
        #expect(link.embedURL.absoluteString == "https://open.spotify.com/embed/\(kind.rawValue)/\(id)")
        #expect(link.webURL.absoluteString == "https://open.spotify.com/\(kind.rawValue)/\(id)")
        #expect(link.spotifyURI == "spotify:\(kind.rawValue):\(id)")
    }

    @Test(arguments: [
        "",
        "https://open.spotify.com/episode/4cOdK2wGLETKBW3PvgPWqT",
        "https://example.com/track/4cOdK2wGLETKBW3PvgPWqT",
        "https://open.spotify.com/track/not-valid",
        "magnet:?xt=urn:btih:a9df29de659e590a8ad3cb084407be38ec2ce4f2",
    ])
    func rejectsInvalidLinks(_ input: String) {
        #expect(SpotifyLink.parse(input) == nil)
    }
}

@Suite struct SpotifyParserTests {
    @Test func parsesTrackEmbedAndMergesWebMetadata() throws {
        let embedHTML = try String(decoding: Fixture.data("spotify-embed-track.html"), as: UTF8.self)
        let webHTML = try String(decoding: Fixture.data("spotify-web-track.html"), as: UTF8.self)

        let parsed = try SpotifyParser.parseEmbedHTML(embedHTML, kind: .track, id: "4cOdK2wGLETKBW3PvgPWqT")
        #expect(parsed.accessToken == "anon-embed-token-123")
        #expect(parsed.collection.tracks.count == 1)
        #expect(parsed.collection.tracks[0].title == "Sample Track")
        #expect(parsed.collection.tracks[0].artists == ["Sample Artist", "Featured Artist"])
        #expect(parsed.collection.tracks[0].year == 1987)
        #expect(parsed.collection.tracks[0].durationMs == 213_560)
        #expect(parsed.collection.tracks[0].coverArtURL?.absoluteString == "https://example.test/cover-640.jpg")

        let webMeta = SpotifyParser.parseWebPageHTML(webHTML, kind: .track, id: "4cOdK2wGLETKBW3PvgPWqT")
        let merged = SpotifyParser.merge(embed: parsed.collection, web: webMeta)
        #expect(merged.tracks[0].album == "Sample Album")
        #expect(merged.tracks[0].trackNumber == 7)
        #expect(merged.tracks[0].year == 1987)
    }

    @Test func parsesAlbumEmbedWithTrackNumbers() throws {
        let html = try String(decoding: Fixture.data("spotify-embed-album.html"), as: UTF8.self)
        let parsed = try SpotifyParser.parseEmbedHTML(html, kind: .album, id: "5Z9iiGl2FcIfa3BMiv6OIw")
        #expect(parsed.accessToken == "anon-album-token")
        #expect(parsed.collection.kind == .album)
        #expect(parsed.collection.title == "Sample Album")
        #expect(parsed.collection.subtitle == "Sample Artist")
        #expect(parsed.collection.tracks.count == 2)
        #expect(parsed.collection.tracks[0].album == "Sample Album")
        #expect(parsed.collection.tracks[0].trackNumber == 1)
        #expect(parsed.collection.tracks[1].trackNumber == 2)
        #expect(parsed.collection.tracks[1].artists == ["Sample Artist", "Guest Artist"])
    }

    @Test func parsesPlaylistEmbedAndPathfinderPaginationPage() throws {
        let html = try String(decoding: Fixture.data("spotify-embed-playlist.html"), as: UTF8.self)
        let parsed = try SpotifyParser.parseEmbedHTML(html, kind: .playlist, id: "37i9dQZF1DX4UtSsGT1Sbe")
        #expect(parsed.collection.kind == .playlist)
        #expect(parsed.collection.title == "Road Trip Mix")
        #expect(parsed.collection.tracks.count == 2)
        #expect(parsed.collection.coverArtURL?.absoluteString == "https://example.test/pl-300.jpg")

        let pfData = try Fixture.data("spotify-pathfinder-playlist.json")
        let page = try SpotifyParser.parsePathfinderPlaylist(pfData)
        #expect(page.totalCount == 3)
        #expect(page.tracks.count == 1) // skips non-track Episode item
        let track = page.tracks[0]
        #expect(track.id == "pf11111111111111111111")
        #expect(track.title == "Hungry Like the Wolf - 2009 Remaster")
        #expect(track.artists == ["Duran Duran"])
        #expect(track.album == "Rio (Collector's Edition)")
        #expect(track.trackNumber == 4)
        #expect(track.coverArtURL?.absoluteString == "https://example.test/rio-640.jpg")
    }

    @Test func parsesArtistEmbedTopTracks() throws {
        let html = try String(decoding: Fixture.data("spotify-embed-artist.html"), as: UTF8.self)
        let parsed = try SpotifyParser.parseEmbedHTML(html, kind: .artist, id: "4fSMtiyC6lF5BUO1tUMWMs")
        #expect(parsed.collection.kind == .artist)
        #expect(parsed.collection.title == "Acoustic Studio")
        #expect(parsed.collection.tracks.count == 1)
        #expect(parsed.collection.tracks[0].title == "Carefree Melody")
    }

    @Test func unexpectedPageFormatThrowsClearError() {
        #expect(throws: SpotifyParseError.self) {
            try SpotifyParser.parseEmbedHTML("<html><body>Spotify updated</body></html>", kind: .track, id: "abc")
        }
    }
}

@Suite struct YouTubeMatcherTests {
    let target = SpotifyTrack(
        id: "t1",
        title: "Sample Song",
        artists: ["Sample Artist"],
        album: "Sample Album",
        trackNumber: 1,
        year: 2020,
        durationMs: 213_000,
        coverArtURL: nil
    )

    @Test func parsesJsonLinesAndPrefersTopicAndCloseDuration() throws {
        let raw = try String(decoding: Fixture.data("yt-dlp-search.jsonl"), as: UTF8.self)
        let candidates = YouTubeMatcher.parseSearchJSONLines(raw)
        #expect(candidates.count == 4)

        let match = YouTubeMatcher.pickBest(for: target, from: candidates)
        guard case .matched(let best, _) = match else {
            Issue.record("Expected match, got \(match)")
            return
        }
        #expect(best.id == "topic1")
    }

    @Test func rejectsFarOffDurations() {
        let tooLong = YouTubeCandidate(
            id: "long",
            title: "Sample Song",
            channel: "Sample Artist - Topic",
            uploader: "Sample Artist - Topic",
            durationSeconds: 3600,
            url: URL(string: "https://www.youtube.com/watch?v=long")!
        )
        let tooShort = YouTubeCandidate(
            id: "short",
            title: "Sample Song",
            channel: "Sample Artist - Topic",
            uploader: "Sample Artist - Topic",
            durationSeconds: 30,
            url: URL(string: "https://www.youtube.com/watch?v=short")!
        )
        #expect(YouTubeMatcher.pickBest(for: target, from: [tooLong, tooShort]) == .noMatch)
    }

    @Test func keepsLiveOrRemixWhenSpotifyTitleRequestsIt() {
        let liveTarget = SpotifyTrack(
            id: "t2",
            title: "Sample Song (Live)",
            artists: ["Sample Artist"],
            album: "Live Album",
            trackNumber: 1,
            year: 2021,
            durationMs: 214_000,
            coverArtURL: nil
        )
        let liveCandidate = YouTubeCandidate(
            id: "live1",
            title: "Sample Song (Live at Stadium)",
            channel: "Sample Artist",
            uploader: "Sample Artist",
            durationSeconds: 214,
            url: URL(string: "https://www.youtube.com/watch?v=live1")!
        )
        guard case .matched(let best, _) = YouTubeMatcher.pickBest(for: liveTarget, from: [liveCandidate]) else {
            Issue.record("Expected match for live track")
            return
        }
        #expect(best.id == "live1")
    }

    @Test func parsesYtDlpDownloadProgressLines() {
        #expect(YouTubeMatcher.parseDownloadProgress("[download]   0.0% of    3.17MiB at  229.89KiB/s ETA 00:14") == 0.0)
        #expect(YouTubeMatcher.parseDownloadProgress("[download]  63.1% of    3.17MiB at    4.75MiB/s ETA 00:00") == 0.631)
        #expect(YouTubeMatcher.parseDownloadProgress("[download] 100% of    3.17MiB in 00:00:02 at 1.46MiB/s") == 1.0)
        #expect(YouTubeMatcher.parseDownloadProgress("[youtube] Extracting URL:") == nil)
    }
}

@Suite struct MusicPathAndFFmpegTests {
    @Test func buildsSanitisedArtistAlbumTrackPath() {
        let root = URL(fileURLWithPath: "/tmp/Downloads/Downlink/Music", isDirectory: true)
        let track = SpotifyTrack(
            id: "t1",
            title: "Hello / World: Pt. 1?",
            artists: ["AC/DC"],
            album: "Back: In *Black*",
            trackNumber: 3,
            year: 1980,
            durationMs: 200_000,
            coverArtURL: nil
        )
        let url = MusicPath.destination(root: root, track: track, format: .m4a)
        #expect(url.path == "/tmp/Downloads/Downlink/Music/AC-DC/Back- In -Black-/03 - Hello - World- Pt. 1-.m4a")
    }

    @Test func fallsBackWhenFieldsAreEmptyOrTraversal() {
        let root = URL(fileURLWithPath: "/tmp/Music", isDirectory: true)
        let track = SpotifyTrack(
            id: "t2",
            title: "..",
            artists: ["   "],
            album: nil,
            trackNumber: nil,
            year: nil,
            durationMs: 120_000,
            coverArtURL: nil
        )
        let url = MusicPath.destination(root: root, track: track, format: .mp3)
        #expect(url.path == "/tmp/Music/Unknown Artist/Singles/Untitled Track.mp3")
    }

    @Test func buildsCopyAACAndMP3FFmpegCommands() {
        let track = SpotifyTrack(
            id: "t1",
            title: "Carefree",
            artists: ["Kevin MacLeod"],
            album: "Calming",
            trackNumber: 1,
            year: 2014,
            durationMs: 206_000,
            coverArtURL: nil
        )
        let inputM4a = URL(fileURLWithPath: "/tmp/in.m4a")
        let cover = URL(fileURLWithPath: "/tmp/cover.jpg")
        let outM4a = URL(fileURLWithPath: "/tmp/out.m4a")

        let m4aArgs = FFmpegCommand.arguments(inputAudio: inputM4a, coverArt: cover, output: outM4a, track: track, format: .m4a)
        #expect(m4aArgs.contains("-c:a"))
        if let idx = m4aArgs.firstIndex(of: "-c:a") {
            #expect(m4aArgs[idx + 1] == "copy")
        }
        #expect(m4aArgs.contains("attached_pic"))
        #expect(m4aArgs.contains("title=Carefree"))
        #expect(m4aArgs.contains("album=Calming"))
        #expect(m4aArgs.contains("track=1"))
        #expect(m4aArgs.contains("date=2014"))

        let outMP3 = URL(fileURLWithPath: "/tmp/out.mp3")
        let mp3Args = FFmpegCommand.arguments(inputAudio: inputM4a, coverArt: cover, output: outMP3, track: track, format: .mp3)
        if let idx = mp3Args.firstIndex(of: "-c:a") {
            #expect(mp3Args[idx + 1] == "libmp3lame")
        }
        #expect(mp3Args.contains("-id3v2_version"))
    }
}
