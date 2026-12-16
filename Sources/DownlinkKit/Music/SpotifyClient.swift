import Foundation

/// Fetches Spotify track, album, playlist, and artist metadata from unauthenticated public pages.
public struct SpotifyClient: Sendable {
    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    private static let desktopUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

    private let transport: Transport

    public init(transport: @escaping Transport = Self.defaultTransport) {
        self.transport = transport
    }

    public func fetchCollection(for link: SpotifyLink) async throws -> SpotifyCollection {
        let embedData = try await get(url: link.embedURL)
        let embedHTML = String(decoding: embedData, as: UTF8.self)
        let parsed = try SpotifyParser.parseEmbedHTML(embedHTML, kind: link.kind, id: link.id)

        // Best-effort supplementary fetch from open.spotify.com/<kind>/<id> to get
        // album name on single tracks, release year, and total track counts.
        let webMeta: WebPageMetadata? = await {
            guard let webData = try? await get(url: link.webURL) else { return nil }
            let webHTML = String(decoding: webData, as: UTF8.self)
            return SpotifyParser.parseWebPageHTML(webHTML, kind: link.kind, id: link.id)
        }()

        var collection = SpotifyParser.merge(embed: parsed.collection, web: webMeta)

        // For playlists, paginate through Pathfinder using the embed session token so
        // playlists > 100 tracks resolve completely and carry per-track album & cover art.
        if link.kind == .playlist, let token = parsed.accessToken, !token.isEmpty {
            if let paginated = await fetchAllPlaylistTracks(playlistID: link.id, token: token) {
                collection.totalCount = max(collection.totalCount, paginated.totalCount)
                if !paginated.tracks.isEmpty {
                    collection.tracks = paginated.tracks
                }
                if let warning = paginated.warning {
                    collection.warning = warning
                }
            } else if collection.totalCount > collection.tracks.count {
                collection.warning = "Showing first \(collection.tracks.count) of \(collection.totalCount) tracks (Spotify pagination unavailable)."
            }
        }

        guard !collection.tracks.isEmpty else {
            throw SpotifyParseError.emptyCollection
        }
        return collection
    }

    private func fetchAllPlaylistTracks(
        playlistID: String,
        token: String,
        maxTracks: Int = 2000
    ) async -> (tracks: [SpotifyTrack], totalCount: Int, warning: String?)? {
        var all: [SpotifyTrack] = []
        var offset = 0
        var totalCount = 0

        while offset < maxTracks {
            if Task.isCancelled { return nil }
            guard let body = try? SpotifyParser.pathfinderPlaylistRequestBody(playlistID: playlistID, offset: offset, limit: 100) else {
                break
            }
            var req = URLRequest(url: SpotifyParser.pathfinderURL, timeoutInterval: 20)
            req.httpMethod = "POST"
            req.httpBody = body
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue(Self.desktopUA, forHTTPHeaderField: "User-Agent")

            guard let (data, response) = try? await transport(req),
                  response.statusCode == 200,
                  let page = try? SpotifyParser.parsePathfinderPlaylist(data) else {
                if all.isEmpty { return nil }
                return (all, max(totalCount, all.count), "Loaded \(all.count) of \(totalCount) tracks before Spotify stopped responding.")
            }

            totalCount = max(totalCount, page.totalCount)
            all.append(contentsOf: page.tracks)
            guard let next = page.nextOffset else { break }
            offset = next
        }

        let warning: String? = if totalCount > all.count, all.count >= maxTracks {
            "Loaded first \(all.count) of \(totalCount) tracks."
        } else {
            nil
        }
        return (all, max(totalCount, all.count), warning)
    }

    private func get(url: URL) async throws -> Data {
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.setValue(Self.desktopUA, forHTTPHeaderField: "User-Agent")
        req.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        let (data, response) = try await transport(req)
        guard (200..<300).contains(response.statusCode) else {
            throw SpotifyParseError.httpError(response.statusCode)
        }
        return data
    }

    @Sendable public static func defaultTransport(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }
}
