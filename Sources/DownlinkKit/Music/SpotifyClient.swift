import Foundation

/// Fetches Spotify track, album, playlist, and artist metadata from unauthenticated public pages.
public struct SpotifyClient: Sendable {
    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    private static let desktopUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
    private static let crawlerUA = "facebookexternalhit/1.1"

    /// `api-partner.spotify.com` closes Apple's default TLS 1.3 ClientHello (`CFNetwork -9816`);
    /// capping this session to TLS 1.2 completes the handshake cleanly and returns HTTP/2 200.
    public static let pathfinderSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.tlsMinimumSupportedProtocolVersion = .TLSv12
        cfg.tlsMaximumSupportedProtocolVersion = .TLSv12
        return URLSession(configuration: cfg)
    }()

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
        let webUA = link.kind == .track ? Self.crawlerUA : Self.desktopUA
        let webMeta: WebPageMetadata? = await {
            guard let webData = try? await get(url: link.webURL, userAgent: webUA) else { return nil }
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

    /// Resolves a single track's album artwork URL from `/embed/track/<id>` with an oEmbed thumbnail fallback.
    /// Returns `nil` when Spotify has no cover for the track (callers embed nothing rather than a wrong cover).
    public func fetchTrackCoverArtURL(forTrackID trackID: String) async throws -> URL? {
        try Task.checkCancellation()
        guard !trackID.isEmpty, !trackID.contains("-") else { return nil }

        if let embedURL = URL(string: "https://open.spotify.com/embed/track/\(trackID)") {
            do {
                let data = try await get(url: embedURL, timeout: 8)
                let html = String(decoding: data, as: UTF8.self)
                if let parsed = try? SpotifyParser.parseEmbedHTML(html, kind: .track, id: trackID),
                   let cover = parsed.collection.tracks.first?.coverArtURL {
                    return cover
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Fall through to oEmbed fallback below.
            }
        }

        try Task.checkCancellation()
        var components = URLComponents(string: "https://open.spotify.com/oembed")
        components?.queryItems = [URLQueryItem(name: "url", value: "https://open.spotify.com/track/\(trackID)")]
        if let oembedURL = components?.url {
            do {
                let data = try await get(url: oembedURL, timeout: 8)
                return SpotifyParser.parseOEmbedThumbnailURL(data)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                return nil
            }
        }
        return nil
    }

    /// Lazily resolves missing per-track cover art URLs with bounded concurrency, an overall deadline,
    /// and cooperative cancellation, delivering batches as they complete.
    public func enrichMissingTrackArtworkMap(
        in tracks: [SpotifyTrack],
        maxLookups: Int = 50,
        timeBudget: Duration = .seconds(12),
        onBatch: (@Sendable ([Int: URL]) async -> Void)? = nil
    ) async throws -> [Int: URL] {
        let missingIndices = tracks.indices.filter { tracks[$0].coverArtURL == nil && !tracks[$0].id.contains("-") }
        guard !missingIndices.isEmpty else { return [:] }
        let limitedIndices = Array(missingIndices.prefix(maxLookups))
        let deadline = ContinuousClock.now + timeBudget

        var resolved: [Int: URL] = [:]
        let maxConcurrent = 5

        try await withThrowingTaskGroup(of: (Int, URL?).self) { group in
            group.addTask {
                try? await Task.sleep(for: timeBudget)
                return (-1, URL?.none)
            }

            var nextPos = 0
            func enqueueNext() {
                guard !Task.isCancelled, ContinuousClock.now < deadline, nextPos < limitedIndices.count else { return }
                let idx = limitedIndices[nextPos]
                nextPos += 1
                let trackID = tracks[idx].id
                group.addTask {
                    guard ContinuousClock.now < deadline else { return (idx, nil) }
                    let cover = try await fetchTrackCoverArtURL(forTrackID: trackID)
                    return (idx, cover)
                }
            }

            for _ in 0..<min(maxConcurrent, limitedIndices.count) {
                enqueueNext()
            }

            var batch: [Int: URL] = [:]
            var inflight = min(maxConcurrent, limitedIndices.count)
            while inflight > 0 {
                try Task.checkCancellation()
                guard let (idx, cover) = try await group.next() else { break }
                if idx == -1 {
                    // Time budget expired: cancel remaining fetches cleanly and return what we already got.
                    group.cancelAll()
                    break
                }
                inflight -= 1
                if let cover {
                    resolved[idx] = cover
                    batch[idx] = cover
                    if batch.count >= 5 {
                        if let onBatch { await onBatch(batch) }
                        batch.removeAll()
                    }
                }
                if !Task.isCancelled, ContinuousClock.now < deadline, nextPos < limitedIndices.count {
                    enqueueNext()
                    inflight += 1
                }
            }
            group.cancelAll()
            if !batch.isEmpty, let onBatch {
                await onBatch(batch)
            }
        }

        try Task.checkCancellation()
        return resolved
    }

    public func enrichMissingTrackArtwork(
        in tracks: [SpotifyTrack],
        maxLookups: Int = 50,
        timeBudget: Duration = .seconds(12)
    ) async throws -> [SpotifyTrack] {
        let map = try await enrichMissingTrackArtworkMap(in: tracks, maxLookups: maxLookups, timeBudget: timeBudget)
        var updated = tracks
        for (idx, cover) in map {
            updated[idx].coverArtURL = cover
        }
        return updated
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
            req.assumesHTTP3Capable = false
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            req.setValue("https://open.spotify.com/", forHTTPHeaderField: "Referer")
            req.setValue("https://open.spotify.com", forHTTPHeaderField: "Origin")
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

    private func get(url: URL, userAgent: String = Self.desktopUA, timeout: TimeInterval = 20) async throws -> Data {
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        let (data, response) = try await transport(req)
        guard (200..<300).contains(response.statusCode) else {
            throw SpotifyParseError.httpError(response.statusCode)
        }
        return data
    }

    @Sendable public static func defaultTransport(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let session = request.url?.host == "api-partner.spotify.com" ? pathfinderSession : URLSession.shared
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }
}
