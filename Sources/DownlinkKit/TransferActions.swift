import Foundation

/// What a button, menu item or key asks for. "Pause All" and friends are the same action
/// over every row.
public enum TransferAction: Sendable, CaseIterable {
    case pause, resume, retry, share, stopSharing, remove, delete
}

/// One request to `torlnk serve`.
public enum EngineCall: Equatable, Sendable {
    case control(id: String, ControlAction)
    case setSeedTime(id: String, SeedLimit)
    case add(magnet: String, seedTime: String?)
    /// Not an engine call: the app moves an online-drive item out of staging again.
    case retryMove(id: String)
    /// Not an engine call: the app moves this path to the Trash.
    case trash(path: String)
}

/// A confirmation to show before an action runs.
public struct Prompt: Equatable, Sendable {
    public var title: String
    public var message: String
    public var confirm: String
    public var destructive: Bool

    public init(title: String, message: String, confirm: String, destructive: Bool) {
        (self.title, self.message, self.confirm, self.destructive) = (title, message, confirm, destructive)
    }
}

public enum TransferActions {
    /// The seed limit that stops sharing as soon as torlink's reaper looks (about every 30 s).
    public static let stopSharingSoon = "1s"

    /// The calls for `action` over `rows`, skipping rows it doesn't apply to; an empty plan
    /// means the action is unavailable. Resume never starts sharing (sharing is off by
    /// default), and Pause also stops sharing.
    public static func plan(_ action: TransferAction, rows: [TransferRow], keepSharing: Bool) -> [EngineCall] {
        rows.filter { !$0.isMusic }.flatMap { calls(action, $0, keepSharing: keepSharing) }
    }

    /// Whether `action` applies to `row` (torrents or music).
    public static func canApply(_ action: TransferAction, to row: TransferRow) -> Bool {
        guard let music = row.music else {
            return !plan(action, rows: [row], keepSharing: false).isEmpty
        }
        return switch action {
        case .pause: music.stage.isActive
        case .resume, .retry: [.failed, .noMatch, .cancelled].contains(music.stage)
        case .remove: true
        case .delete: music.outputPath != nil && music.stage != .missing
        case .share, .stopSharing: false
        }
    }

    private static func calls(_ action: TransferAction, _ row: TransferRow, keepSharing: Bool) -> [EngineCall] {
        if let placement = row.placement {
            switch action {
            // Items for an online drive are never shared from here.
            case .share where placement.staged: return []
            // On a drive that isn't connected there is nothing to share or delete.
            case .share where !placement.connected, .delete where !placement.connected && row.state == .finished: return []
            case .retry where row.state == .finished:
                if case .failed? = placement.relocation { return [.retryMove(id: row.id)] }
            // The engine's copy is gone: forget it there and trash the moved one.
            case .delete where placement.finalPath != nil: return [.control(id: row.id, .remove), .trash(path: placement.finalPath!)]
            default: break
            }
        }
        return switch (action, row.state) {
        case (.pause, .downloading), (.pause, .queued): [.control(id: row.id, .pause)]
        case (.pause, .seeding), (.stopSharing, .seeding): [.control(id: row.id, .stopSeed)]
        case (.resume, .paused): [.control(id: row.id, .resume)]
        case (.resume, .failed), (.retry, .failed):
            // torlink has no retry and re-adding a failed id is a duplicate, so remove, then
            // add the magnet from queue.json again.
            row.magnet.map { [.control(id: row.id, .remove), .add(magnet: $0, seedTime: keepSharing ? nil : stopSharingSoon)] } ?? []
        case (.share, .finished):
            // Clear any "1s" limit first, or the reaper stops the seed again within 30 s.
            [.setSeedTime(id: row.id, .never), .control(id: row.id, .startSeed)]
        case (.remove, _): [.control(id: row.id, .remove)]
        case (.delete, _): [.control(id: row.id, .delete)]
        default: []
        }
    }

    /// Remove asks only when something selected is still moving; deleting files always asks.
    public static func removePrompt(rows: [TransferRow], deleteFiles: Bool) -> Prompt? {
        guard let first = rows.first else { return nil }
        let subject = rows.count == 1 ? "\u{201C}\(first.name)\u{201D}" : "\(rows.count) transfers"
        if deleteFiles {
            // Items moved into an online drive go to the Trash (the app moves them, not torlink).
            if rows.allSatisfy({ $0.placement?.finalPath != nil || $0.isMusic }) {
                return Prompt(title: "Delete the files for \(subject)?", message: "They are moved to the Trash.",
                              confirm: "Delete Files", destructive: true)
            }
            return Prompt(
                title: "Delete the files for \(subject)?",
                message: "They are deleted from disk, not moved to the Trash. This can't be undone.",
                confirm: "Delete Files", destructive: true)
        }
        guard rows.contains(where: { [.downloading, .queued, .seeding].contains($0.state) }) else { return nil }
        return Prompt(
            title: "Remove \(subject) from the list?",
            message: (rows.count == 1 ? "It is" : "At least one is") + " still active. Files already downloaded stay on disk.",
            confirm: "Remove", destructive: false)
    }
}
