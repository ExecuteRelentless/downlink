import Foundation

/// Where a transfer lives and what the app is doing about it, from the ledger.
public struct Placement: Equatable, Sendable {
    public var driveName: String
    public var kind: DestinationKind
    /// Its drive is mounted.
    public var connected: Bool
    public var hold: Hold?
    public var relocation: Relocation?
    public var requestedDir: String
    /// Set once an online-drive item has been moved there.
    public var finalPath: String?

    public init(driveName: String, kind: DestinationKind, connected: Bool, hold: Hold? = nil, relocation: Relocation? = nil,
                requestedDir: String, finalPath: String? = nil, staged: Bool? = nil) {
        (self.driveName, self.kind, self.connected, self.hold) = (driveName, kind, connected, hold)
        (self.relocation, self.requestedDir, self.finalPath) = (relocation, requestedDir, finalPath)
        self.staged = staged ?? kind.isOnline
    }

    /// Written to the staging folder, then moved.
    public var staged: Bool
}

extension Hold {
    /// Space and file size: only the user can fix these (Resume checks again).
    public var isUserFixable: Bool {
        switch self {
        case .noSpace, .fileTooLarge: true
        case .disconnected, .ejecting: false
        }
    }
}

extension TransferRow {
    /// Finished, bound for an online drive, and the move out of staging failed.
    public var moveFailed: Bool {
        guard state == .finished, case .failed? = placement?.relocation else { return false }
        return true
    }

    /// Finished or sharing and bound for an online drive: no Share, at most Try Again.
    public var isStagedAndDone: Bool {
        placement?.staged == true && (state == .finished || state == .seeding)
    }

    /// Failed, missing, held for space or file size, or a failed move: the row shows a
    /// caution badge and a coloured status.
    public var needsAttention: Bool {
        state == .failed || state == .missing || moveFailed
            || (state == .paused && placement?.hold?.isUserFixable == true)
    }
}

public enum PlacementDecorator {
    /// Adds `placement` to each row with a ledger entry (or on a drive under /Volumes) and
    /// translates engine errors. `missingFinal` holds moved items whose final copy the app
    /// found gone.
    public static func apply(_ rows: [TransferRow], ledger: DestinationLedger, mounted: [String],
                             missingFinal: Set<String> = []) -> [TransferRow] {
        rows.map { row in
            var row = row
            row.placement = placement(row, ledger[row.id], mounted: mounted)
            if let error = row.error { row.error = EngineErrorText.plain(error, kind: row.placement?.kind ?? .internal) }
            if let placement = row.placement, row.state == .missing || row.state == .finished {
                if placement.finalPath != nil {
                    // The staging copy is gone on purpose; what counts is the moved one.
                    row.state = missingFinal.contains(row.id) ? .missing : .finished
                } else if !placement.connected {
                    // Not gone, just on a drive that isn't plugged in.
                    row.state = .finished
                }
            }
            return row
        }
    }

    static func placement(_ row: TransferRow, _ entry: LedgerEntry?, mounted: [String]) -> Placement? {
        if let entry {
            var finalPath: String?
            if case .moved(let path)? = entry.relocation { finalPath = path }
            let checked = finalPath ?? entry.engineDir
            return Placement(
                driveName: entry.driveName, kind: entry.kind, connected: EngineDirResolver.isReachable(checked, mounted: mounted),
                hold: entry.hold, relocation: entry.relocation, requestedDir: entry.requestedDir, finalPath: finalPath,
                staged: entry.isStaged)
        }
        // Added before drives: direct, with the drive inferred from the path.
        guard let dir = row.dir, let drive = DestinationText.driveName(ofPath: dir) else { return nil }
        return Placement(driveName: drive, kind: .external, connected: EngineDirResolver.isReachable(dir, mounted: mounted), requestedDir: dir)
    }
}
