import Foundation

public struct WritePlan: Equatable, Sendable {
    /// The engine's `--to` for this add.
    public var engineDir: URL
    /// Where the item ends up.
    public var finalDir: URL
    public var staged: Bool
    /// The add's seed limit: "1s" to stop sharing soon, nil to inherit.
    public var seedTime: String?

    public init(engineDir: URL, finalDir: URL, staged: Bool, seedTime: String?) {
        (self.engineDir, self.finalDir, self.staged, self.seedTime) = (engineDir, finalDir, staged, seedTime)
    }
}

/// What the relocation driver does next for an online-drive item.
public enum StagingStep: Equatable, Sendable {
    /// Not an online-drive item.
    case none
    /// Still downloading.
    case wait
    /// Finished but the engine still shares it (and holds its files).
    case stopSharing
    case move
    /// A move finished before the app last quit; record it.
    case markMoved(path: String)
    case done
    /// The move failed; the user's Try Again restarts it.
    case awaitRetry
}

/// Online drives are written on this Mac first (one shared folder, so switching between them
/// never restarts the engine), then moved once the engine lets go.
public enum StagingPlanner {
    public static func plan(_ info: DestinationInfo, staging: URL, keepSharing: Bool) -> WritePlan {
        let final = URL(fileURLWithPath: info.path, isDirectory: true)
        if info.isStaged { return WritePlan(engineDir: staging, finalDir: final, staged: true, seedTime: TransferActions.stopSharingSoon) }
        return WritePlan(engineDir: final, finalDir: final, staged: false, seedTime: keepSharing ? nil : TransferActions.stopSharingSoon)
    }

    /// `sourceExists`: the item is still in the staging folder.
    public static func next(_ entry: LedgerEntry, rowState: TransferState, seeding: Bool, sourceExists: Bool) -> StagingStep {
        guard entry.isStaged else { return .none }
        switch entry.relocation {
        case .moved?: return .done
        case .failed?: return .awaitRetry
        case .moving(let target)? where !sourceExists: return .markMoved(path: target)
        default: break
        }
        guard [.finished, .seeding, .missing].contains(rowState) else { return .wait }
        if seeding || rowState == .seeding { return .stopSharing }
        return sourceExists ? .move : .wait
    }
}

/// Moves a finished item out of staging, Finder-style: "Name 2", "Name 2.mkv".
public enum Relocator {
    public static func move(_ item: URL, into dir: URL) throws -> URL {
        guard FileManager.default.fileExists(atPath: item.path) else { throw CocoaError(.fileNoSuchFile) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let destination = target(for: item, into: dir)
        try move(item, to: destination)
        return destination
    }

    /// The first free name for `item` inside `dir`.
    public static func target(for item: URL, into dir: URL) -> URL {
        var isFolder: ObjCBool = false
        FileManager.default.fileExists(atPath: item.path, isDirectory: &isFolder)
        let name = item.lastPathComponent
        let ext = isFolder.boolValue ? "" : (name as NSString).pathExtension
        let stem = ext.isEmpty ? name : (name as NSString).deletingPathExtension
        var candidate = dir.appendingPathComponent(name)
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = dir.appendingPathComponent(ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)")
            n += 1
        }
        return candidate
    }

    /// A partial item: only the chosen files (`paths` as the torrent lists them, under its
    /// name) go to `destination`, which takes the item's place, keeping their subfolders and
    /// the names they have on disk. The staging folder, with the skipped files' stubs, is
    /// deleted afterwards. Every chosen file is found before anything moves, so a missing one
    /// fails the move with the staging folder intact, and a move that fails partway puts back
    /// what it had moved.
    public static func moveChosen(_ item: URL, paths: [String], to destination: URL) throws {
        let moves = try paths.map { path -> (URL, URL) in
            let inside = TorrentFile.inside(path)
            guard let name = inside.last else { throw CocoaError(.fileNoSuchFile) }
            let folder = inside.dropLast().reduce(item) { $0.appendingPathComponent($1) }
            // fs-chunk-store strips reserved characters from each file's own name.
            let onDisk = [name, FinishedItemLocator.sanitised(name)].first {
                FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path)
            }
            guard let onDisk else { throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: folder.appendingPathComponent(name).path]) }
            let target = inside.dropLast().reduce(destination) { $0.appendingPathComponent($1) }.appendingPathComponent(onDisk)
            return (folder.appendingPathComponent(onDisk), target)
        }
        var done: [(URL, URL)] = []
        do {
            for (source, target) in moves {
                try move(source, to: target)
                done.append((source, target))
            }
        } catch {
            for (source, target) in done.reversed() { try? FileManager.default.moveItem(at: target, to: source) }
            throw error
        }
        try FileManager.default.removeItem(at: item)
    }

    /// A rename on one volume; a copy then delete across volumes (FileManager's choice).
    public static func move(_ item: URL, to destination: URL) throws {
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: item, to: destination)
    }
}
