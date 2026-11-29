/// Display names for torlink's search sources, keyed by the id in the search document.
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

    public static func label(_ id: String) -> String { labels[id] ?? id }
}
