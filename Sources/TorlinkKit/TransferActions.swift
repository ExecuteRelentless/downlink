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
        rows.flatMap { calls(action, $0, keepSharing: keepSharing) }
    }

    private static func calls(_ action: TransferAction, _ row: TransferRow, keepSharing: Bool) -> [EngineCall] {
        switch (action, row.state) {
        case (.pause, .downloading), (.pause, .queued), (.pause, .unknown): [.control(id: row.id, .pause)]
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
