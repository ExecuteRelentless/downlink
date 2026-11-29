import Foundation

/// One item as the volume watcher sees it: the folder the engine writes into and its state.
public struct VolumeItem: Equatable, Sendable {
    /// `finishing`: downloading with every byte in, waiting for torlink's last check and write.
    public enum State: Sendable { case active, finishing, paused, failed, seeding, finished }

    public var id: String
    public var dir: String
    public var state: State

    public init(id: String, dir: String, state: State) {
        (self.id, self.dir, self.state) = (id, dir, state)
    }
}

/// A mount path that changed ("Elements" came back as "Elements 1").
public struct PathRebase: Equatable, Hashable, Sendable {
    public var from: String
    public var to: String

    public init(from: String, to: String) {
        (self.from, self.to) = (from, to)
    }

    /// `path` moved to the new mount, or nil when it is not under the old one.
    public func apply(_ path: String) -> String? {
        DestinationClassifier.below(path, from).map { ([to] + $0).joined(separator: "/") }
    }
}

/// What to do about a volume coming or going. `pause` and `stopSeeding` are API calls at
/// run time and state-file edits at launch; `resume` and `startSeeding` run once the engine
/// is up; `repairFailed` and `rebase` need the engine stopped.
public struct VolumePlan: Equatable, Sendable {
    public var pause: Set<String> = []
    public var stopSeeding: Set<String> = []
    public var resume: Set<String> = []
    public var startSeeding: Set<String> = []
    public var repairFailed: Set<String> = []
    public var rebase: [PathRebase] = []
    /// The ledger with holds, sharing flags and mount paths updated.
    public var ledger: DestinationLedger
    /// The ledger the plan started from, so a hold can be put back.
    public var base: DestinationLedger

    init(ledger: DestinationLedger) { (self.ledger, self.base) = (ledger, ledger) }

    /// `current` with the old hold put back on each item whose resume or start-seed did not go
    /// through: the hold is the only record that the app paused it.
    public func restoringHolds(failed: Set<String>, onto current: DestinationLedger) -> DestinationLedger {
        var out = current
        for id in failed {
            guard let old = base[id], var entry = out[id] else { continue }
            (entry.hold, entry.wasSharing) = (old.hold, old.wasSharing)
            out[id] = entry
        }
        return out
    }

    public var needsRestart: Bool { !repairFailed.isEmpty || !rebase.isEmpty }
    public var edit: StateEdit { StateEdit(pause: pause, stopSeeding: stopSeeding, repairFailed: repairFailed, rebase: rebase) }
}

extension VolumeIdentity {
    /// The same disk: by UUID when both have one, else by remount URL when both have one.
    /// A name-only identity (inferred for an item added before drives) matches by name.
    public func matches(_ other: VolumeIdentity) -> Bool {
        if let a = uuid, let b = other.uuid { return a == b }
        if let a = remountURL, let b = other.remountURL { return a == b }
        if isNameOnly || other.isNameOnly { return name == other.name }
        return false
    }

    var isNameOnly: Bool { uuid == nil && remountURL == nil }
}

public enum VolumePlanner {
    /// Before every spawn, with the engine stopped.
    public static func launchPlan(items: [VolumeItem], ledger: DestinationLedger, mounted: [VolumeIdentity]) -> VolumePlan {
        var plan = VolumePlan(ledger: ledger)
        for item in items {
            guard let volume = volume(of: item, &plan.ledger) else { continue }
            if let current = mounted.first(where: { $0.matches(volume) }) {
                // A pause for eject stands while the drive is still there.
                cameBack(item, current, resumeEjecting: false, &plan)
            } else {
                wentAway(item, hold: .disconnected, &plan)
            }
        }
        return plan
    }

    /// `willUnmount` (`ejecting`) or `didUnmount` for the volume mounted at `mountPath`.
    public static func onUnmount(mountPath: String, items: [VolumeItem], ledger: DestinationLedger, ejecting: Bool) -> VolumePlan {
        var plan = VolumePlan(ledger: ledger)
        for item in items {
            guard let volume = volume(of: item, &plan.ledger), volume.mountPath == mountPath else { continue }
            wentAway(item, hold: ejecting ? .ejecting : .disconnected, &plan)
        }
        return plan
    }

    /// `didMount`, with the volume's identity and where it is mounted now.
    public static func onMount(_ mounted: VolumeIdentity, items: [VolumeItem], ledger: DestinationLedger) -> VolumePlan {
        var plan = VolumePlan(ledger: ledger)
        for item in items {
            guard let volume = volume(of: item, &plan.ledger), volume.matches(mounted) else { continue }
            cameBack(item, mounted, resumeEjecting: true, &plan)
        }
        return plan
    }

    /// The drive an item writes to, from its ledger entry or, for items added before drives,
    /// from a path under /Volumes (which then gets an entry so a hold can stick). Online
    /// items write to staging on this Mac, so they have none.
    private static func volume(of item: VolumeItem, _ ledger: inout DestinationLedger) -> VolumeIdentity? {
        if let entry = ledger[item.id] { return entry.kind == .internal || entry.kind.isOnline ? nil : entry.volume }
        guard let name = DestinationText.driveName(ofPath: item.dir), let mount = DestinationText.mountPath(ofPath: item.dir) else { return nil }
        let volume = VolumeIdentity(uuid: nil, remountURL: nil, name: name, mountPath: mount)
        ledger[item.id] = LedgerEntry(requestedDir: item.dir, engineDir: item.dir, kind: .external, driveName: name, volume: volume)
        return volume
    }

    private static func wentAway(_ item: VolumeItem, hold: Hold, _ plan: inout VolumePlan) {
        guard var entry = plan.ledger[item.id] else { return }
        switch item.state {
        case .finishing where hold == .ejecting:
            // Let torlink finish: a pause now freezes it at 100% with the last writes missing.
            return
        case .active, .finishing:
            plan.pause.insert(item.id)
            entry.hold = hold
        case .seeding:
            plan.stopSeeding.insert(item.id)
            entry.hold = hold
            entry.wasSharing = true
        case .failed where hold == .disconnected:
            entry.hold = hold
        case .paused where entry.hold == .ejecting && hold == .disconnected:
            entry.hold = hold
        case .finished where entry.wasSharing:
            entry.hold = hold
        default:
            return
        }
        plan.ledger[item.id] = entry
    }

    private static func cameBack(_ item: VolumeItem, _ current: VolumeIdentity, resumeEjecting: Bool, _ plan: inout VolumePlan) {
        guard var entry = plan.ledger[item.id] else { return }
        if entry.volume.isNameOnly {
            // Matched by name: from now on, by the disk's own identity.
            (entry.volume.uuid, entry.volume.remountURL) = (current.uuid, current.remountURL)
        }
        if entry.volume.mountPath != current.mountPath {
            let rebase = PathRebase(from: entry.volume.mountPath, to: current.mountPath)
            if !plan.rebase.contains(rebase) { plan.rebase.append(rebase) }
            entry.requestedDir = rebase.apply(entry.requestedDir) ?? entry.requestedDir
            entry.engineDir = rebase.apply(entry.engineDir) ?? entry.engineDir
            entry.volume.mountPath = current.mountPath
        }
        if entry.hold == .disconnected || (entry.hold == .ejecting && resumeEjecting) {
            switch item.state {
            case .failed:
                plan.repairFailed.insert(item.id)
                plan.resume.insert(item.id)
            case .paused:
                plan.resume.insert(item.id)
            case .finished where entry.wasSharing:
                plan.startSeeding.insert(item.id)
            default:
                break
            }
            entry.hold = nil
            entry.wasSharing = false
        }
        plan.ledger[item.id] = entry
    }
}
