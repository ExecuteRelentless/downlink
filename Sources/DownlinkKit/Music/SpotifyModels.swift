import Foundation

/// Spotify resource kinds supported by Music.
public enum SpotifyKind: String, Codable, Equatable, Sendable, CaseIterable {
    case track, album, playlist, artist

    public var title: String {
        switch self {
        case .track: "Track"
        case .album: "Album"
        case .playlist: "Playlist"
        case .artist: "Artist"
        }
    }
}

/// A parsed Spotify track, album, playlist, or artist reference.
public struct SpotifyLink: Equatable, Hashable, Sendable {
    public var kind: SpotifyKind
    public var id: String

    public init(kind: SpotifyKind, id: String) {
        self.kind = kind
        self.id = id
    }

    public var embedURL: URL {
        URL(string: "https://open.spotify.com/embed/\(kind.rawValue)/\(id)")!
    }

    public var webURL: URL {
        URL(string: "https://open.spotify.com/\(kind.rawValue)/\(id)")!
    }

    public var spotifyURI: String {
        "spotify:\(kind.rawValue):\(id)"
    }

    /// Parses an `open.spotify.com` URL (with optional scheme or `/intl-xx/` locale segment)
    /// or a `spotify:<kind>:<id>` URI.
    public static func parse(_ raw: String) -> SpotifyLink? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if let uriMatch = trimmed.wholeMatch(of: /spotify:(track|album|playlist|artist):([A-Za-z0-9]{15,30})/),
           let kind = SpotifyKind(rawValue: String(uriMatch.1)) {
            return SpotifyLink(kind: kind, id: String(uriMatch.2))
        }

        let candidate = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
        guard let components = URLComponents(string: candidate),
              let host = components.host?.lowercased(),
              host == "open.spotify.com" || host == "play.spotify.com" else {
            return nil
        }

        var segments = components.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        if segments.first?.hasPrefix("intl-") == true {
            segments.removeFirst()
        }
        if segments.first == "embed" {
            segments.removeFirst()
        }
        guard segments.count >= 2,
              let kind = SpotifyKind(rawValue: segments[0].lowercased()),
              segments[1].wholeMatch(of: /[A-Za-z0-9]{15,30}/) != nil else {
            return nil
        }
        return SpotifyLink(kind: kind, id: segments[1])
    }
}

/// One track resolved from Spotify's public pages.
public struct SpotifyTrack: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var artists: [String]
    public var album: String?
    public var trackNumber: Int?
    public var discNumber: Int?
    public var year: Int?
    public var durationMs: Int
    public var coverArtURL: URL?

    public init(
        id: String,
        title: String,
        artists: [String],
        album: String? = nil,
        trackNumber: Int? = nil,
        discNumber: Int? = nil,
        year: Int? = nil,
        durationMs: Int,
        coverArtURL: URL? = nil
    ) {
        self.id = id
        self.title = title
        self.artists = artists
        self.album = album
        self.trackNumber = trackNumber
        self.discNumber = discNumber
        self.year = year
        self.durationMs = durationMs
        self.coverArtURL = coverArtURL
    }

    public var primaryArtist: String {
        artists.first(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) ?? "Unknown Artist"
    }

    public var artistDisplay: String {
        let nonEmpty = artists.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        return nonEmpty.isEmpty ? "Unknown Artist" : nonEmpty.joined(separator: ", ")
    }

    public var durationSeconds: Double {
        Double(max(0, durationMs)) / 1000.0
    }

    public var searchQuery: String {
        let artist = primaryArtist == "Unknown Artist" ? "" : primaryArtist
        return [artist, title].filter { !$0.isEmpty }.joined(separator: " ")
    }
}

/// A resolved track, album, playlist, or artist top-tracks collection.
public struct SpotifyCollection: Codable, Equatable, Sendable {
    public var kind: SpotifyKind
    public var id: String
    public var title: String
    public var subtitle: String
    public var year: Int?
    public var coverArtURL: URL?
    public var tracks: [SpotifyTrack]
    public var totalCount: Int
    public var warning: String?

    public init(
        kind: SpotifyKind,
        id: String,
        title: String,
        subtitle: String,
        year: Int? = nil,
        coverArtURL: URL? = nil,
        tracks: [SpotifyTrack],
        totalCount: Int? = nil,
        warning: String? = nil
    ) {
        self.kind = kind
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.year = year
        self.coverArtURL = coverArtURL
        self.tracks = tracks
        self.totalCount = totalCount ?? tracks.count
        self.warning = warning
    }
}
