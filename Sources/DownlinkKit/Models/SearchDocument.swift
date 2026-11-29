import Foundation

/// The JSON document `torlnk search` prints (src/cli/search.ts).
public struct SearchDocument: Decodable, Sendable, Equatable {
    public var query: String
    public var category: String
    public var count: Int
    public var sources: [String: SourceOutcome]
    public var results: [SearchResult]

    init(query: String, category: String, count: Int, sources: [String: SourceOutcome], results: [SearchResult]) {
        (self.query, self.category, self.count, self.sources, self.results) = (query, category, count, sources, results)
    }

    public static func decode(_ data: Data) throws -> SearchDocument {
        try JSONDecoder().decode(SearchDocument.self, from: data)
    }

    /// Several category searches as one: a source counts as answered if it answered anywhere,
    /// and each torrent appears once (its best-seeded copy), most seeders first.
    public static func merged(_ docs: [SearchDocument], query: String, category: String = "all") -> SearchDocument {
        var sources: [String: SourceOutcome] = [:]
        var best: [String: SearchResult] = [:]
        var order: [String] = []
        for doc in docs {
            for (key, outcome) in doc.sources where sources[key]?.ok != true { sources[key] = outcome }
            for r in doc.results {
                if let old = best[r.id] { if r.seeders > old.seeders { best[r.id] = r } }
                else { best[r.id] = r; order.append(r.id) }
            }
        }
        let results = order.enumerated().compactMap { i, id in best[id].map { (i, $0) } }
            .sorted { $0.1.seeders != $1.1.seeders ? $0.1.seeders > $1.1.seeders : $0.0 < $1.0 }
            .map(\.1)
        return SearchDocument(query: query, category: category, count: results.count, sources: sources, results: results)
    }

    /// True when sources were asked and none answered (torlnk exits 1 in that case).
    public var allSourcesFailed: Bool {
        !sources.isEmpty && !sources.values.contains(where: \.ok)
    }

    enum CodingKeys: String, CodingKey { case query, category, count, sources, results }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        query = c.string(.query) ?? ""
        category = c.string(.category) ?? "all"
        sources = (try? c.decode([String: SourceOutcome].self, forKey: .sources)) ?? [:]
        results = try c.decode(LossyArray<SearchResult>.self, forKey: .results).elements
        count = c.int64(.count).map(Int.init) ?? results.count
    }
}

public struct SourceOutcome: Decodable, Sendable, Equatable {
    public var ok: Bool
    public var count: Int
    public var error: String?
    public var code: String?

    enum CodingKeys: String, CodingKey { case ok, count, error, code }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = (try? c.decode(Bool.self, forKey: .ok)) ?? false
        count = c.int64(.count).map(Int.init) ?? 0
        error = c.string(.error)
        code = c.string(.code)
    }
}

public struct SearchResult: Decodable, Sendable, Equatable, Identifiable {
    /// Lowercase info hash: the engine's id for the torrent.
    public var id: String
    public var name: String
    public var sizeBytes: Int64
    public var seeders: Int
    public var leechers: Int
    public var numFiles: Int?
    public var source: String
    public var magnet: String
    /// Unix seconds; fractional for some feeds.
    public var added: Double?

    enum CodingKeys: String, CodingKey {
        case infoHash, name, sizeBytes, seeders, leechers, numFiles, source, magnet, added
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .infoHash).lowercased()
        magnet = try c.decode(String.self, forKey: .magnet)
        name = c.string(.name) ?? id
        sizeBytes = max(0, c.int64(.sizeBytes) ?? 0)
        seeders = max(0, c.int64(.seeders).map(Int.init) ?? 0)
        leechers = max(0, c.int64(.leechers).map(Int.init) ?? 0)
        numFiles = c.int64(.numFiles).map(Int.init)
        source = c.string(.source) ?? ""
        added = c.number(.added)
    }
}
