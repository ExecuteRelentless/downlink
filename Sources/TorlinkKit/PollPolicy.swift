/// How often to ask serve for a snapshot: 1 s while something downloads and the window is
/// visible, 5 s while only sharing or hidden, never while nothing is active. Callers also
/// poll once after every user action and when the window comes back.
public enum PollPolicy {
    public static func interval(_ snapshot: Snapshot, windowVisible: Bool) -> Duration? {
        let downloading = snapshot.downloads.contains { $0.status == .downloading || $0.status == .queued }
        let sharing = snapshot.seeds.contains { $0.status == .seeding }
        if downloading { return windowVisible ? .seconds(1) : .seconds(5) }
        return sharing ? .seconds(5) : nil
    }
}
