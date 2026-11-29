import Foundation

/// Changes to torlink's state files, made only while the engine is stopped.
public struct StateEdit: Equatable, Sendable {
    /// `downloading` and `queued` become `paused`.
    public var pause: Set<String>
    /// `seeds.json` records that are `seeding` become `paused`.
    public var stopSeeding: Set<String>
    /// `failed` becomes `paused` and its `error` goes, so Resume works again.
    public var repairFailed: Set<String>
    public var rebase: [PathRebase]

    public init(pause: Set<String> = [], stopSeeding: Set<String> = [], repairFailed: Set<String> = [], rebase: [PathRebase] = []) {
        (self.pause, self.stopSeeding, self.repairFailed, self.rebase) = (pause, stopSeeding, repairFailed, rebase)
    }
}

/// Rewrites `queue.json`, `history.json` and `seeds.json` as plain JSON objects, so keys this
/// app doesn't know are kept. A file that doesn't parse is left alone; one with nothing to
/// change is not rewritten.
public enum StateFileEditor {
    /// True when any file changed.
    @discardableResult
    public static func apply(_ edit: StateEdit, dataDir: URL) -> Bool {
        let queue = rewrite(dataDir.appendingPathComponent("queue.json")) { item in
            let id = item["id"] as? String ?? ""
            let status = item["status"] as? String
            if edit.pause.contains(id), status == "downloading" || status == "queued" { item["status"] = "paused" }
            if edit.repairFailed.contains(id), status == "failed" {
                item["status"] = "paused"
                item["error"] = nil
            }
            rebase(&item, edit.rebase)
        }
        let history = rewrite(dataDir.appendingPathComponent("history.json")) { rebase(&$0, edit.rebase) }
        let seeds = rewrite(dataDir.appendingPathComponent("seeds.json")) { item in
            if edit.stopSeeding.contains(item["id"] as? String ?? ""), item["status"] as? String == "seeding" { item["status"] = "paused" }
        }
        return queue || history || seeds
    }

    private static func rebase(_ item: inout [String: Any], _ rebases: [PathRebase]) {
        guard let dir = item["dir"] as? String else { return }
        for rebase in rebases {
            if let moved = rebase.apply(dir) { item["dir"] = moved; return }
        }
    }

    private static func rewrite(_ url: URL, _ change: (inout [String: Any]) -> Void) -> Bool {
        guard let data = try? Data(contentsOf: url),
              let items = (try? JSONSerialization.jsonObject(with: data)) as? [Any] else { return false }
        var changed = false
        let edited: [Any] = items.map { element in
            guard var item = element as? [String: Any] else { return element }
            let before = item as NSDictionary
            change(&item)
            if !before.isEqual(to: item) { changed = true }
            return item
        }
        guard changed, let out = try? JSONSerialization.data(withJSONObject: edited, options: [.prettyPrinted, .withoutEscapingSlashes]) else {
            return false
        }
        return (try? out.write(to: url, options: .atomic)) != nil
    }
}

/// The launch repair (D7): after the orphan sweep and before every spawn, pause what is on a
/// drive that is gone, repair and rebase what came back, and say what to resume after.
public enum LaunchRepair {
    public static func run(dataDir: URL, ledger: DestinationLedger, mounted: [VolumeIdentity]) -> VolumePlan {
        let plan = VolumePlanner.launchPlan(items: items(dataDir: dataDir), ledger: ledger, mounted: mounted)
        StateFileEditor.apply(plan.edit, dataDir: dataDir)
        return plan
    }

    /// Every queue and history item with its folder, from the state files.
    static func items(dataDir: URL) -> [VolumeItem] {
        let read = { (name: String) in (try? Data(contentsOf: dataDir.appendingPathComponent(name))) ?? Data() }
        let seeding = Set(((try? JSONSerialization.jsonObject(with: read("seeds.json"))) as? [[String: Any]] ?? [])
            .filter { $0["status"] as? String == "seeding" }.compactMap { $0["id"] as? String })
        let queue = StateFiles.decodeQueue(read("queue.json")).compactMap { q -> VolumeItem? in
            guard let dir = q.dir else { return nil }
            let state: VolumeItem.State = switch q.status {
            case "downloading", "queued": .active
            case "failed": .failed
            default: .paused
            }
            return VolumeItem(id: q.id, dir: dir, state: state)
        }
        let inQueue = Set(queue.map(\.id))
        let history = StateFiles.decodeHistory(read("history.json")).compactMap { h -> VolumeItem? in
            guard let dir = h.dir, !inQueue.contains(h.id) else { return nil }
            return VolumeItem(id: h.id, dir: dir, state: seeding.contains(h.id) ? .seeding : .finished)
        }
        return queue + history
    }
}
