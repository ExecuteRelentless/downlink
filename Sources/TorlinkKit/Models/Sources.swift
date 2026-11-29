/// Display names for torlink's search sources, keyed by the id in the search document.
/// The list of sources belongs to whichever torlnk is installed; this table only makes the
/// known ones read nicely, and any other id still gets a readable label.
public enum Sources {
    static let labels: [String: String] = [
        "fitgirl": "FitGirl",
        "yts": "YTS",
        "tpb-movies": "TPB Movies",
        "tpb-tv": "TPB TV",
        "eztv": "EZTV",
        "nyaa": "Nyaa",
        "subsplease": "SubsPlease",
        "bittorrented": "BitTorrented",
    ]

    /// Feeds that report no swarm health: a 0 there means unknown, not dead.
    public static let healthUnknown: Set<String> = ["fitgirl", "subsplease"]

    /// "tpb-movies" -> "TPB Movies"; an unknown "fresh-feed" -> "Fresh Feed".
    public static func label(_ id: String) -> String {
        labels[id] ?? id.split(whereSeparator: { $0 == "-" || $0 == "_" })
            .map { $0.prefix(1).uppercased() + $0.dropFirst() }
            .joined(separator: " ")
    }

    /// False when a 0 seed count only means the feed doesn't report it (shown as "–").
    public static func seedsKnown(_ result: SearchResult) -> Bool {
        !(healthUnknown.contains(result.source) && result.seeders == 0)
    }
}
