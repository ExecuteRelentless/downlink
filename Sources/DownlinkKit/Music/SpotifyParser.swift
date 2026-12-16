import Foundation

public enum SpotifyParseError: Error, Equatable, LocalizedError, Sendable {
    case unexpectedFormat(String)
    case emptyCollection
    case httpError(Int)

    public var errorDescription: String? {
        switch self {
        case .unexpectedFormat(let detail):
            "Spotify's public page format changed or didn't include track data (\(detail))."
        case .emptyCollection:
            "This Spotify link doesn't contain any downloadable tracks."
        case .httpError(let code):
            "Spotify returned HTTP \(code) while loading that link."
        }
    }
}

/// Additional metadata recovered from `open.spotify.com/{kind}/{id}` (`initialState` + OpenGraph),
/// filling in fields that `/embed/` omits (such as a single track's album name, track number, and year).
public struct WebPageMetadata: Equatable, Sendable {
    public var album: String?
    public var year: Int?
    public var trackNumber: Int?
    public var discNumber: Int?
    public var coverArtURL: URL?
    public var totalCount: Int?
    public var trackNumbersByID: [String: Int]
    public var discNumbersByID: [String: Int]

    public init(
        album: String? = nil,
        year: Int? = nil,
        trackNumber: Int? = nil,
        discNumber: Int? = nil,
        coverArtURL: URL? = nil,
        totalCount: Int? = nil,
        trackNumbersByID: [String: Int] = [:],
        discNumbersByID: [String: Int] = [:]
    ) {
        self.album = album
        self.year = year
        self.trackNumber = trackNumber
        self.discNumber = discNumber
        self.coverArtURL = coverArtURL
        self.totalCount = totalCount
        self.trackNumbersByID = trackNumbersByID
        self.discNumbersByID = discNumbersByID
    }
}

public struct PathfinderPlaylistPage: Equatable, Sendable {
    public var totalCount: Int
    public var tracks: [SpotifyTrack]
    public var nextOffset: Int?

    public init(totalCount: Int, tracks: [SpotifyTrack], nextOffset: Int?) {
        self.totalCount = totalCount
        self.tracks = tracks
        self.nextOffset = nextOffset
    }
}

/// Pure HTML and JSON parsers for Spotify's unauthenticated public pages and Pathfinder playlist pagination.
public enum SpotifyParser {
    public static let pathfinderURL = URL(string: "https://api-partner.spotify.com/pathfinder/v1/query")!
    public static let playlistContentsQueryHash = "19ff1327c29e99c208c86d7a9d8f1929cfdf3d3202a0ff4253c821f1901aa94d"

    public static func parseEmbedHTML(
        _ html: String,
        kind: SpotifyKind,
        id: String
    ) throws -> (collection: SpotifyCollection, accessToken: String?) {
        guard let nextData = extractScriptBody(id: "__NEXT_DATA__", from: html) else {
            throw SpotifyParseError.unexpectedFormat("missing __NEXT_DATA__")
        }
        guard let root = try? JSONSerialization.jsonObject(with: Data(nextData.utf8)) as? [String: Any],
              let props = root["props"] as? [String: Any],
              let pageProps = props["pageProps"] as? [String: Any],
              let state = pageProps["state"] as? [String: Any],
              let data = state["data"] as? [String: Any],
              let entity = data["entity"] as? [String: Any],
              !entity.isEmpty else {
            throw SpotifyParseError.unexpectedFormat("missing entity payload")
        }
        if let entityType = string(entity["type"]), entityType != kind.rawValue {
            throw SpotifyParseError.unexpectedFormat("expected \(kind.rawValue), got \(entityType)")
        }

        let token = ((state["settings"] as? [String: Any])?["session"] as? [String: Any])?["accessToken"] as? String
        let title = string(entity["title"]) ?? string(entity["name"]) ?? "Untitled"
        let year = parseYear((entity["releaseDate"] as? [String: Any])?["isoString"] as? String)
        let coverURL = largestImageURL(in: entity)

        if kind == .track {
            let artists = (entity["artists"] as? [[String: Any]] ?? []).compactMap { string($0["name"]) }
            let duration = int(entity["duration"]) ?? 0
            let track = SpotifyTrack(
                id: string(entity["id"]) ?? id,
                title: title,
                artists: artists,
                album: nil,
                trackNumber: nil,
                year: year,
                durationMs: duration,
                coverArtURL: coverURL
            )
            let collection = SpotifyCollection(
                kind: .track,
                id: id,
                title: title,
                subtitle: track.artistDisplay,
                year: year,
                coverArtURL: coverURL,
                tracks: [track],
                totalCount: 1
            )
            return (collection, token)
        }

        let rawTracks = entity["trackList"] as? [[String: Any]] ?? []
        let subtitle = string(entity["subtitle"])
            ?? ((entity["authors"] as? [[String: Any]])?.compactMap { string($0["name"]) }.joined(separator: ", "))
            ?? ""

        let trackCoverURL: URL? = (kind == .track || kind == .album) ? coverURL : nil
        var tracks: [SpotifyTrack] = []
        tracks.reserveCapacity(rawTracks.count)
        for (index, item) in rawTracks.enumerated() {
            let itemID = extractSpotifyID(from: string(item["uri"])) ?? "\(id)-\(index + 1)"
            let trackTitle = string(item["title"]) ?? "Untitled Track"
            let artists = splitArtists(string(item["subtitle"]))
            let duration = int(item["duration"]) ?? 0
            tracks.append(SpotifyTrack(
                id: itemID,
                title: trackTitle,
                artists: artists.isEmpty ? (subtitle.isEmpty ? [] : [subtitle]) : artists,
                album: kind == .album ? title : nil,
                trackNumber: kind == .album ? (index + 1) : nil,
                year: year,
                durationMs: duration,
                coverArtURL: trackCoverURL
            ))
        }

        guard !tracks.isEmpty else {
            throw SpotifyParseError.emptyCollection
        }

        let collection = SpotifyCollection(
            kind: kind,
            id: id,
            title: title,
            subtitle: subtitle,
            year: year,
            coverArtURL: coverURL,
            tracks: tracks,
            totalCount: tracks.count
        )
        return (collection, token)
    }

    public static func parseWebPageHTML(_ html: String, kind: SpotifyKind, id: String) -> WebPageMetadata? {
        var meta = WebPageMetadata()

        // OpenGraph description for track: "Artist · Album · Song · 1987"
        if kind == .track, let ogDesc = extractMetaContent(property: "og:description", from: html) {
            let parts = decodeHTMLEntities(ogDesc)
                .components(separatedBy: " · ")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            if parts.count >= 4, let year = Int(parts.last ?? ""), (1900...2100).contains(year) {
                meta.year = year
            }
            if parts.count >= 2, !parts[1].isEmpty {
                meta.album = parts[1]
            }
        }

        guard let encoded = extractScriptBody(id: "initialState", from: html),
              let data = Data(base64Encoded: encoded.trimmingCharacters(in: .whitespacesAndNewlines)),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = (root["entities"] as? [String: Any])?["items"] as? [String: Any] else {
            return (meta.album != nil || meta.year != nil) ? meta : nil
        }

        let key = "spotify:\(kind.rawValue):\(id)"
        guard let entity = (items[key] as? [String: Any]) ?? items.values.compactMap({ $0 as? [String: Any] }).first else {
            return (meta.album != nil || meta.year != nil) ? meta : nil
        }

        switch kind {
        case .track:
            if let albumObj = entity["albumOfTrack"] as? [String: Any] {
                if let albumName = string(albumObj["name"]) { meta.album = albumName }
                meta.coverArtURL = largestCoverSourceURL(albumObj["coverArt"] as? [String: Any])
            }
            meta.trackNumber = int(entity["trackNumber"])
            meta.discNumber = int(entity["discNumber"])
        case .album:
            if let dateObj = entity["date"] as? [String: Any] {
                meta.year = int(dateObj["year"]) ?? meta.year
            }
            meta.coverArtURL = largestCoverSourceURL(entity["coverArt"] as? [String: Any])
            if let tracksV2 = entity["tracksV2"] as? [String: Any] {
                meta.totalCount = int(tracksV2["totalCount"])
                for wrapper in tracksV2["items"] as? [[String: Any]] ?? [] {
                    guard let tr = wrapper["track"] as? [String: Any],
                          let tid = string(tr["id"]) ?? extractSpotifyID(from: string(tr["uri"])) else { continue }
                    if let num = int(tr["trackNumber"]) {
                        meta.trackNumbersByID[tid] = num
                    }
                    if let disc = int(tr["discNumber"]) {
                        meta.discNumbersByID[tid] = disc
                    }
                }
            }
        case .playlist:
            if let content = entity["content"] as? [String: Any] {
                meta.totalCount = int(content["totalCount"])
            }
        case .artist:
            if let visuals = entity["visuals"] as? [String: Any],
               let avatar = visuals["avatarImage"] as? [String: Any] {
                meta.coverArtURL = largestCoverSourceURL(avatar)
            }
        }

        return meta
    }

    public static func merge(embed: SpotifyCollection, web: WebPageMetadata?) -> SpotifyCollection {
        guard let web else { return embed }
        var copy = embed
        copy.year = copy.year ?? web.year
        copy.coverArtURL = copy.coverArtURL ?? web.coverArtURL
        if let total = web.totalCount, total > copy.totalCount {
            copy.totalCount = total
        }
        copy.tracks = copy.tracks.map { track in
            var updated = track
            updated.album = updated.album ?? web.album
            updated.year = updated.year ?? web.year
            if embed.kind == .track || embed.kind == .album {
                updated.coverArtURL = updated.coverArtURL ?? web.coverArtURL
            }
            // Web per-track numbering and disc numbers come from album metadata (accurate across multi-disc sets),
            // whereas embed only has list position (`index + 1`).
            if let explicitTrack = web.trackNumbersByID[track.id] ?? (embed.kind == .track ? web.trackNumber : nil) {
                updated.trackNumber = explicitTrack
            }
            if let explicitDisc = web.discNumbersByID[track.id] ?? (embed.kind == .track ? web.discNumber : nil) {
                updated.discNumber = explicitDisc
            }
            return updated
        }
        return copy
    }

    public static func parseOEmbedThumbnailURL(_ data: Data) -> URL? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let raw = string(obj["thumbnail_url"]) else {
            return nil
        }
        return URL(string: raw)
    }

    public static func parsePathfinderPlaylist(_ data: Data) throws -> PathfinderPlaylistPage {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let dataObj = root["data"] as? [String: Any],
              let playlist = dataObj["playlistV2"] as? [String: Any],
              let content = playlist["content"] as? [String: Any] else {
            throw SpotifyParseError.unexpectedFormat("missing playlistV2.content")
        }

        let totalCount = int(content["totalCount"]) ?? 0
        let rawItems = content["items"] as? [[String: Any]] ?? []
        let paging = content["pagingInfo"] as? [String: Any]
        let offset = int(paging?["offset"]) ?? 0

        var tracks: [SpotifyTrack] = []
        tracks.reserveCapacity(rawItems.count)
        for item in rawItems {
            guard let wrapper = item["itemV2"] as? [String: Any],
                  let track = wrapper["data"] as? [String: Any],
                  (track["__typename"] as? String) == nil || (track["__typename"] as? String) == "Track" else {
                continue
            }
            guard let title = string(track["name"]),
                  let id = extractSpotifyID(from: string(track["uri"])) else {
                continue
            }
            let artistItems = (track["artists"] as? [String: Any])?["items"] as? [[String: Any]] ?? []
            let artists = artistItems.compactMap { string(($0["profile"] as? [String: Any])?["name"]) }
            let albumObj = track["albumOfTrack"] as? [String: Any]
            let albumName = string(albumObj?["name"])
            let coverURL = largestCoverSourceURL(albumObj?["coverArt"] as? [String: Any])
            let durationMs = int((track["trackDuration"] as? [String: Any])?["totalMilliseconds"]) ?? 0
            let trackNumber = int(track["trackNumber"])
            let discNumber = int(track["discNumber"])

            tracks.append(SpotifyTrack(
                id: id,
                title: title,
                artists: artists,
                album: albumName,
                trackNumber: trackNumber,
                discNumber: discNumber,
                year: nil,
                durationMs: durationMs,
                coverArtURL: coverURL
            ))
        }

        let next = offset + rawItems.count
        let nextOffset = (!rawItems.isEmpty && next < totalCount) ? next : nil
        return PathfinderPlaylistPage(totalCount: totalCount, tracks: tracks, nextOffset: nextOffset)
    }

    public static func pathfinderPlaylistRequestBody(playlistID: String, offset: Int, limit: Int = 100) throws -> Data {
        let payload: [String: Any] = [
            "variables": [
                "uri": "spotify:playlist:\(playlistID)",
                "offset": offset,
                "limit": limit,
            ],
            "operationName": "fetchPlaylistContents",
            "extensions": [
                "persistedQuery": [
                    "version": 1,
                    "sha256Hash": playlistContentsQueryHash,
                ],
            ],
        ]
        return try JSONSerialization.data(withJSONObject: payload)
    }

    // MARK: - Helpers

    private static func extractScriptBody(id: String, from html: String) -> String? {
        let escapedID = NSRegularExpression.escapedPattern(for: id)
        let pattern = "<script[^>]*\\bid=[\"']\(escapedID)[\"'][^>]*>(.*?)</script>"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators, .caseInsensitive]),
              let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
              let range = Range(match.range(at: 1), in: html) else {
            return nil
        }
        return String(html[range])
    }

    private static func extractMetaContent(property: String, from html: String) -> String? {
        let escaped = NSRegularExpression.escapedPattern(for: property)
        let patterns = [
            "<meta[^>]*property=[\"']\(escaped)[\"'][^>]*content=[\"']([^\"']*)[\"']",
            "<meta[^>]*content=[\"']([^\"']*)[\"'][^>]*property=[\"']\(escaped)[\"']",
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
                  let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
                  let range = Range(match.range(at: 1), in: html) else {
                continue
            }
            return String(html[range])
        }
        return nil
    }

    private static func decodeHTMLEntities(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&#x27;", with: "'")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
    }

    private static func largestImageURL(in entity: [String: Any]) -> URL? {
        if let visual = entity["visualIdentity"] as? [String: Any],
           let images = visual["image"] as? [[String: Any]],
           let best = images.max(by: { (int($0["maxWidth"]) ?? 0) < (int($1["maxWidth"]) ?? 0) }),
           let url = string(best["url"]).flatMap(URL.init(string:)) {
            return url
        }
        return largestCoverSourceURL(entity["coverArt"] as? [String: Any])
    }

    private static func largestCoverSourceURL(_ coverArt: [String: Any]?) -> URL? {
        guard let sources = coverArt?["sources"] as? [[String: Any]] else { return nil }
        let best = sources.max(by: { (int($0["width"]) ?? 0) < (int($1["width"]) ?? 0) })
        return best.flatMap { string($0["url"]) }.flatMap(URL.init(string:))
    }

    private static func extractSpotifyID(from uri: String?) -> String? {
        guard let uri else { return nil }
        let parts = uri.split(separator: ":")
        guard parts.count >= 3 else { return nil }
        return String(parts.last!)
    }

    private static func splitArtists(_ subtitle: String?) -> [String] {
        guard let subtitle else { return [] }
        return subtitle
            .replacingOccurrences(of: "\u{00a0}", with: " ")
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private static func parseYear(_ iso: String?) -> Int? {
        guard let iso, iso.count >= 4, let year = Int(iso.prefix(4)), (1900...2100).contains(year) else {
            return nil
        }
        return year
    }

    private static func string(_ value: Any?) -> String? {
        guard let str = value as? String else { return nil }
        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func int(_ value: Any?) -> Int? {
        if let i = value as? Int { return i }
        if let d = value as? Double { return Int(d) }
        if let s = value as? String { return Int(s) }
        return nil
    }
}
