import Foundation

/// One candidate video returned by `yt-dlp --dump-json --flat-playlist ytsearchN:...`.
public struct YouTubeCandidate: Equatable, Sendable {
    public var id: String
    public var title: String
    public var channel: String?
    public var uploader: String?
    public var durationSeconds: Double?
    public var url: URL

    public init(
        id: String,
        title: String,
        channel: String? = nil,
        uploader: String? = nil,
        durationSeconds: Double? = nil,
        url: URL
    ) {
        self.id = id
        self.title = title
        self.channel = channel
        self.uploader = uploader
        self.durationSeconds = durationSeconds
        self.url = url
    }
}

public enum YouTubeMatch: Equatable, Sendable {
    case matched(YouTubeCandidate, score: Double)
    case noMatch
}

/// Pure matching, scoring, and `yt-dlp` output parsing.
public enum YouTubeMatcher {
    private static let penaltyTerms = [
        "cover", "live", "remix", "reaction", "karaoke", "instrumental",
        "slowed", "reverb", "nightcore", "8d audio", "sped up", "1 hour",
        "10 hours", "loop", "tutorial", "piano cover", "guitar cover",
    ]

    public static func parseSearchJSONLines(_ output: String) -> [YouTubeCandidate] {
        output
            .split(whereSeparator: \.isNewline)
            .compactMap { line -> YouTubeCandidate? in
                guard let data = line.data(using: .utf8),
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let id = json["id"] as? String, !id.isEmpty,
                      let title = json["title"] as? String, !title.isEmpty else {
                    return nil
                }
                let rawURL = (json["webpage_url"] as? String) ?? (json["url"] as? String)
                let url = rawURL.flatMap(URL.init(string:))
                    ?? URL(string: "https://www.youtube.com/watch?v=\(id)")!
                let duration: Double? = (json["duration"] as? Double)
                    ?? (json["duration"] as? Int).map(Double.init)
                return YouTubeCandidate(
                    id: id,
                    title: title,
                    channel: json["channel"] as? String,
                    uploader: json["uploader"] as? String,
                    durationSeconds: duration,
                    url: url
                )
            }
    }

    public static func pickBest(for track: SpotifyTrack, from candidates: [YouTubeCandidate]) -> YouTubeMatch {
        let targetDuration = track.durationSeconds
        var best: (candidate: YouTubeCandidate, score: Double)?

        for candidate in candidates {
            guard let candidateDuration = candidate.durationSeconds, candidateDuration > 0 else { continue }
            if targetDuration > 0 {
                let tolerance = max(30.0, targetDuration * 0.35)
                if abs(candidateDuration - targetDuration) > tolerance { continue }
            }

            let candidateScore = score(candidate, for: track)
            // Require at least minimal relevance so wildly unrelated videos with matching duration don't pass.
            guard candidateScore > 0 else { continue }
            if best == nil || candidateScore > best!.score {
                best = (candidate, candidateScore)
            }
        }

        if let best {
            return .matched(best.candidate, score: best.score)
        }
        return .noMatch
    }

    static func score(_ candidate: YouTubeCandidate, for track: SpotifyTrack) -> Double {
        let targetTitle = normalise(track.title)
        let targetArtist = normalise(track.primaryArtist)
        let candTitle = normalise(candidate.title)
        let candChannel = normalise(candidate.channel ?? candidate.uploader ?? "")

        var points = 0.0

        // 1. Duration closeness (up to +50 points)
        if track.durationSeconds > 0, let dur = candidate.durationSeconds {
            let diff = abs(dur - track.durationSeconds)
            let maxDiff = max(30.0, track.durationSeconds * 0.35)
            let closeness = max(0.0, 1.0 - (diff / maxDiff))
            points += closeness * 50.0
            if diff <= 3.0 { points += 15.0 }
        }

        // 2. "Topic" / official audio preference (up to +40 points)
        let rawChannel = (candidate.channel ?? candidate.uploader ?? "").lowercased()
        if rawChannel.hasSuffix("- topic") || rawChannel.hasSuffix("– topic") {
            points += 35.0
        }
        if !targetArtist.isEmpty && candChannel.contains(targetArtist) {
            points += 15.0
        }
        if candTitle.contains("official audio") || candTitle.contains("official track") {
            points += 12.0
        } else if candTitle.contains("official music video") || candTitle.contains("official video") {
            points += 4.0
        }

        // 3. Title token overlap (up to +30 points)
        let titleTokens = tokens(targetTitle)
        if !titleTokens.isEmpty {
            let candidateTokens = tokens(candTitle)
            let matches = titleTokens.filter { candidateTokens.contains($0) }.count
            points += (Double(matches) / Double(titleTokens.count)) * 30.0
            if matches == 0 { points -= 40.0 }
        }

        // 4. Artist presence in either title or channel
        if !targetArtist.isEmpty {
            if candChannel.contains(targetArtist) || candTitle.contains(targetArtist) {
                points += 10.0
            } else {
                points -= 15.0
            }
        }

        // 5. Penalize non-studio variants unless the Spotify track itself asks for them (whole-token/phrase match)
        for term in penaltyTerms where containsPhrase(term, in: candTitle) && !containsPhrase(term, in: targetTitle) {
            points -= 35.0
        }

        return points
    }

    /// Parses `[download]  63.1% of ...` lines emitted by `yt-dlp --newline` into `0...1`.
    public static func parseDownloadProgress(_ line: String) -> Double? {
        guard line.contains("[download]"),
              let match = line.firstMatch(of: /\[download\]\s+(\d+(?:\.\d+)?)%/) else {
            return nil
        }
        guard let percent = Double(match.1) else { return nil }
        return min(1.0, max(0.0, percent / 100.0))
    }

    private static func normalise(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .replacingOccurrences(of: #"[^\p{L}\p{N}\s]"#, with: " ", options: .regularExpression)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    private static func containsPhrase(_ phrase: String, in normalisedText: String) -> Bool {
        let normPhrase = normalise(phrase)
        guard !normPhrase.isEmpty, !normalisedText.isEmpty else { return false }
        return " \(normalisedText) ".contains(" \(normPhrase) ")
    }

    private static func tokens(_ normalised: String) -> Set<String> {
        Set(normalised.split(separator: " ").map(String.init).filter { $0.count > 1 })
    }
}
