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
        #expect(parsed.collection.tracks.allSatisfy { $0.coverArtURL == nil })
        let mergedPlaylist = SpotifyParser.merge(
            embed: parsed.collection,
            web: WebPageMetadata(coverArtURL: URL(string: "https://example.test/pl-web.jpg"), totalCount: 2)
        )
        #expect(mergedPlaylist.tracks.allSatisfy { $0.coverArtURL == nil })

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
        #expect(parsed.collection.coverArtURL != nil)
        #expect(parsed.collection.tracks.count == 1)
        #expect(parsed.collection.tracks[0].title == "Carefree Melody")
        #expect(parsed.collection.tracks[0].coverArtURL == nil)
    }

    @Test func webTrackAndDiscNumbersOverrideEmbedListPosition() throws {
        let embedHTML = try String(decoding: Fixture.data("spotify-embed-album.html"), as: UTF8.self)
        let parsed = try SpotifyParser.parseEmbedHTML(embedHTML, kind: .album, id: "5Z9iiGl2FcIfa3BMiv6OIw")
        // Embed assigns positional 1, 2 to trk1, trk2. Simulate disc 2 where web metadata says trk2 is disc 2 track 1.
        let payload: [String: Any] = [
            "entities": [
                "items": [
                    "spotify:album:5Z9iiGl2FcIfa3BMiv6OIw": [
                        "tracksV2": [
                            "totalCount": 2,
                            "items": [
                                ["track": ["uri": "spotify:track:track111111111111111111", "trackNumber": 12, "discNumber": 1]],
                                ["track": ["uri": "spotify:track:track222222222222222222", "trackNumber": 1, "discNumber": 2]],
                            ],
                        ],
                    ],
                ],
            ],
        ]
        let b64 = try JSONSerialization.data(withJSONObject: payload).base64EncodedString()
        let webHTML = "<html><script id=\"initialState\" type=\"text/plain\">\(b64)</script></html>"
        let webMeta = SpotifyParser.parseWebPageHTML(webHTML, kind: .album, id: "5Z9iiGl2FcIfa3BMiv6OIw")
        let merged = SpotifyParser.merge(embed: parsed.collection, web: webMeta)
        #expect(merged.tracks[0].trackNumber == 12)
        #expect(merged.tracks[0].discNumber == 1)
        #expect(merged.tracks[1].trackNumber == 1)
        #expect(merged.tracks[1].discNumber == 2)
    }

    @Test func unexpectedPageFormatThrowsClearError() {
        #expect(throws: SpotifyParseError.self) {
            try SpotifyParser.parseEmbedHTML("<html><body>Spotify updated</body></html>", kind: .track, id: "abc")
        }
    }

    @Test func parsesOEmbedThumbnailFallback() throws {
        let json = Data(#"{"title":"Song","thumbnail_url":"https://i.scdn.co/image/thumb123"}"#.utf8)
        #expect(SpotifyParser.parseOEmbedThumbnailURL(json)?.absoluteString == "https://i.scdn.co/image/thumb123")
        #expect(SpotifyParser.parseOEmbedThumbnailURL(Data("{}".utf8)) == nil)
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

    @Test func avoidsSubstringPenaltyForWordsLikeOliverAndDiscover() {
        let track = SpotifyTrack(
            id: "od1",
            title: "Oliver Discover",
            artists: ["Independent"],
            album: "Singles",
            trackNumber: 1,
            year: 2024,
            durationMs: 200_000,
            coverArtURL: nil
        )
        let candidate = YouTubeCandidate(
            id: "od-yt",
            title: "Oliver Discover",
            channel: "Independent",
            uploader: "Independent",
            durationSeconds: 235,
            url: URL(string: "https://www.youtube.com/watch?v=od-yt")!
        )
        guard case .matched(let best, _) = YouTubeMatcher.pickBest(for: track, from: [candidate]) else {
            Issue.record("Expected Oliver Discover not to trigger live/cover substring penalties")
            return
        }
        #expect(best.id == "od-yt")
    }

    @Test func parsesYtDlpDownloadProgressLines() {
        #expect(YouTubeMatcher.parseDownloadProgress("[download]   0.0% of    3.17MiB at  229.89KiB/s ETA 00:14") == 0.0)
        #expect(YouTubeMatcher.parseDownloadProgress("[download]  63.1% of    3.17MiB at    4.75MiB/s ETA 00:00") == 0.631)
        #expect(YouTubeMatcher.parseDownloadProgress("[download] 100% of    3.17MiB in 00:00:02 at 1.46MiB/s") == 1.0)
        #expect(YouTubeMatcher.parseDownloadProgress("[youtube] Extracting URL:") == nil)
    }
}

@Suite struct MusicPathAndFFmpegTests {
    @Test func buildsPathsForSingleTrackPlaylistAlbumAndArtist() {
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

        #expect(
            MusicPath.destination(root: root, track: track, format: .m4a, placement: .singleTrack).path
            == "/tmp/Downloads/Downlink/Music/AC-DC - Hello - World- Pt. 1-.m4a"
        )
        #expect(
            MusicPath.destination(root: root, track: track, format: .m4a, placement: .playlist(name: "Road: Trip / Mix")).path
            == "/tmp/Downloads/Downlink/Music/Road- Trip - Mix/AC-DC - Hello - World- Pt. 1-.m4a"
        )
        #expect(
            MusicPath.destination(root: root, track: track, format: .m4a, placement: .album(name: "Back: In *Black*")).path
            == "/tmp/Downloads/Downlink/Music/Back- In -Black-/03 - Hello - World- Pt. 1-.m4a"
        )
        #expect(
            MusicPath.destination(root: root, track: track, format: .m4a, placement: .artist(name: "AC/DC")).path
            == "/tmp/Downloads/Downlink/Music/AC-DC/AC-DC - Hello - World- Pt. 1-.m4a"
        )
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
        let url = MusicPath.destination(root: root, track: track, format: .mp3, placement: .singleTrack)
        #expect(url.path == "/tmp/Music/Unknown Artist - Untitled Track.mp3")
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

        let discTrack = SpotifyTrack(
            id: "t-disc",
            title: "Opening",
            artists: ["Composer"],
            album: "Double LP",
            trackNumber: 1,
            discNumber: 2,
            year: 2022,
            durationMs: 180_000,
            coverArtURL: nil
        )
        let discArgs = FFmpegCommand.arguments(inputAudio: inputM4a, coverArt: nil, output: outM4a, track: discTrack, format: .m4a)
        #expect(discArgs.contains("disc=2"))
    }

    @Test func truncatesMultibyteTitlesWithin255UTF8BytesIncludingPrefixSuffixAndExt() {
        let root = URL(fileURLWithPath: "/tmp/Music", isDirectory: true)
        let cjkTitle = String(repeating: "東京", count: 55) // 110 chars, 330 UTF-8 bytes
        let cjkAlbum = String(repeating: "夢", count: 100)  // 100 chars, 300 UTF-8 bytes
        let track = SpotifyTrack(
            id: "cjk1",
            title: cjkTitle,
            artists: [String(repeating: "歌", count: 100)],
            album: cjkAlbum,
            trackNumber: 1,
            year: 2025,
            durationMs: 200_000
        )
        let albumDest = MusicPath.destination(root: root, track: track, format: .m4a, placement: .album(name: cjkAlbum))
        for component in albumDest.pathComponents.suffix(2) {
            #expect(component.utf8.count <= 255, "\(component) is \(component.utf8.count) UTF-8 bytes")
        }
        let playlistDest = MusicPath.destination(root: root, track: track, format: .m4a, placement: .playlist(name: cjkAlbum))
        for component in playlistDest.pathComponents.suffix(2) {
            #expect(component.utf8.count <= 255, "\(component) is \(component.utf8.count) UTF-8 bytes")
        }
        let unique = MusicPath.uniqueDestination(for: playlistDest, exists: { $0 == playlistDest })
        #expect(unique.lastPathComponent.utf8.count <= 255)
        #expect(unique.lastPathComponent.hasSuffix(".m4a"))
    }

    @Test func musicRunnerCommandsIgnoreUserYtDlpConfigFirst() {
        let track = SpotifyTrack(id: "t1", title: "Song", artists: ["Artist"], durationMs: 180_000)
        let tools = MusicTools(
            ytDlp: URL(fileURLWithPath: "/opt/bin/yt-dlp"),
            ffmpeg: URL(fileURLWithPath: "/opt/bin/ffmpeg"),
            node: URL(fileURLWithPath: "/opt/bin/node")
        )
        let searchArgs = MusicRunner.searchArguments(track: track, tools: tools)
        #expect(searchArgs.first == "--ignore-config")
        let dlArgs = MusicRunner.downloadArguments(
            url: URL(string: "https://www.youtube.com/watch?v=abc")!,
            stagingDir: URL(fileURLWithPath: "/tmp/staging"),
            tools: tools
        )
        #expect(dlArgs.first == "--ignore-config")
    }
}
