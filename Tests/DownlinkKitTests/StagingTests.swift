import Foundation
import Testing
import DownlinkKit

@Suite struct StagingPlannerTests {
    let staging = URL(fileURLWithPath: "/state/Staging", isDirectory: true)

    func info(_ kind: DestinationKind, _ path: String) -> DestinationInfo {
        DestinationInfo(path: path, kind: kind, driveName: kind == .internal ? "Macintosh HD" : "Google Drive",
                        volume: VolumeIdentity(uuid: "HD", remountURL: nil, name: "Macintosh HD", mountPath: "/"),
                        subpath: "Movies", isOnlineRoot: false, facts: VolumeFacts(resolvedPath: path))
    }

    @Test func onlineDrivesDownloadIntoStagingAndNeverKeepSharing() {
        let plan = StagingPlanner.plan(info(.online, "/Users/me/Library/CloudStorage/GoogleDrive-x/Movies"), staging: staging, keepSharing: true)
        #expect(plan == WritePlan(engineDir: staging, finalDir: URL(fileURLWithPath: "/Users/me/Library/CloudStorage/GoogleDrive-x/Movies", isDirectory: true),
                                  staged: true, seedTime: "1s"))
        #expect(StagingPlanner.plan(info(.iCloud, "/Users/me/Documents"), staging: staging, keepSharing: false).engineDir == staging)
    }

    @Test func otherDrivesAreWrittenDirectlyWithTheUsualSeedTime() {
        let disk = info(.external, "/Volumes/Elements/Movies")
        #expect(StagingPlanner.plan(disk, staging: staging, keepSharing: true)
            == WritePlan(engineDir: URL(fileURLWithPath: "/Volumes/Elements/Movies", isDirectory: true),
                         finalDir: URL(fileURLWithPath: "/Volumes/Elements/Movies", isDirectory: true), staged: false, seedTime: nil))
        #expect(StagingPlanner.plan(disk, staging: staging, keepSharing: false).seedTime == "1s")
    }

    // Owner's test 2026-11-29: on an exFAT USB drive the counter reached 100% while almost
    // nothing landed. exFAT (and FAT) can't leave holes, so torrent pieces written out of order
    // make the drive zero-fill everything before them. Those drives get the online-drive path:
    // download on the Mac, then one sequential move.
    @Test func exFATAndFATDrivesDownloadOnTheMacFirstThenMove() {
        func drive(_ type: String) -> DestinationInfo {
            var d = info(.external, "/Volumes/Spare")
            d.facts = VolumeFacts(resolvedPath: "/Volumes/Spare", typeName: type)
            return d
        }
        #expect(StagingPlanner.plan(drive("exfat"), staging: staging, keepSharing: true).staged)
        #expect(StagingPlanner.plan(drive("msdos"), staging: staging, keepSharing: true).engineDir == staging)
        #expect(!StagingPlanner.plan(drive("apfs"), staging: staging, keepSharing: true).staged)
        // Owner 2026-11-30: HFS+ has no sparse files either, so a skipped file's stub could
        // take its full size there.
        #expect(StagingPlanner.plan(drive("hfs"), staging: staging, keepSharing: true).staged)

        let vol = VolumeIdentity(uuid: "SP", remountURL: nil, name: "Spare", mountPath: "/Volumes/Spare")
        let staged = LedgerEntry(requestedDir: "/Volumes/Spare", engineDir: "/state/Staging", kind: .external, driveName: "Spare", volume: vol)
        #expect(StagingPlanner.next(staged, rowState: .finished, seeding: false, sourceExists: true) == .move)
        let direct = LedgerEntry(requestedDir: "/Volumes/Spare", engineDir: "/Volumes/Spare", kind: .external, driveName: "Spare", volume: vol)
        #expect(StagingPlanner.next(direct, rowState: .finished, seeding: false, sourceExists: true) == .none)
    }

    func entry(_ relocation: Relocation? = nil, kind: DestinationKind = .online) -> LedgerEntry {
        LedgerEntry(requestedDir: "/cloud/Movies", engineDir: "/state/Staging", kind: kind, driveName: "Google Drive",
                    volume: VolumeIdentity(uuid: "HD", remountURL: nil, name: "Macintosh HD", mountPath: "/"), relocation: relocation)
    }

    @Test func waitsForTheDownloadThenStopsSharingThenMoves() {
        #expect(StagingPlanner.next(entry(), rowState: .downloading, seeding: false, sourceExists: true) == .wait)
        #expect(StagingPlanner.next(entry(), rowState: .paused, seeding: false, sourceExists: true) == .wait)
        #expect(StagingPlanner.next(entry(), rowState: .seeding, seeding: true, sourceExists: true) == .stopSharing)
        #expect(StagingPlanner.next(entry(), rowState: .finished, seeding: true, sourceExists: true) == .stopSharing,
                "never moves while the engine still shares it")
        #expect(StagingPlanner.next(entry(), rowState: .finished, seeding: false, sourceExists: true) == .move)
        #expect(StagingPlanner.next(entry(.pending), rowState: .finished, seeding: false, sourceExists: true) == .move)
    }

    @Test func movedIsDoneAndFailedWaitsForTryAgain() {
        #expect(StagingPlanner.next(entry(.moved(path: "/cloud/Movies/a")), rowState: .finished, seeding: false, sourceExists: false) == .done)
        #expect(StagingPlanner.next(entry(.failed(message: "x")), rowState: .finished, seeding: false, sourceExists: true) == .awaitRetry)
    }

    @Test func aMoveInterruptedByAQuitIsPickedUpAfterRelaunch() {
        let moving = entry(.moving(target: "/cloud/Movies/a"))
        #expect(StagingPlanner.next(moving, rowState: .finished, seeding: false, sourceExists: true) == .move)
        #expect(StagingPlanner.next(moving, rowState: .finished, seeding: false, sourceExists: false) == .markMoved(path: "/cloud/Movies/a"))
        #expect(StagingPlanner.next(moving, rowState: .missing, seeding: false, sourceExists: false) == .markMoved(path: "/cloud/Movies/a"))
    }

    @Test func directItemsNeedNothing() {
        // Direct = the engine writes straight into the chosen folder.
        var direct = entry(kind: .external)
        direct.engineDir = direct.requestedDir
        #expect(StagingPlanner.next(direct, rowState: .finished, seeding: false, sourceExists: true) == .none)
    }
}

@Suite(.serialized) struct RelocatorTests {
    @Test func movesAFileIntoAFolderItCreates() throws {
        let dir = try TempDir()
        let file = try dir.file("Staging/Film.mkv", "data")
        let moved = try Relocator.move(file, into: dir.path("cloud/Movies"))
        #expect(moved == dir.path("cloud/Movies/Film.mkv"))
        #expect(try String(contentsOf: moved, encoding: .utf8) == "data")
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func movesAFolderWithItsContents() throws {
        let dir = try TempDir()
        try dir.file("Staging/Show/e1.mkv", "1")
        let moved = try Relocator.move(dir.path("Staging/Show"), into: dir.path("cloud"))
        #expect(moved.path == dir.path("cloud/Show").path)
        #expect(FileManager.default.fileExists(atPath: dir.path("cloud/Show/e1.mkv").path))
    }

    @Test func collisionsGetFinderStyleNames() throws {
        let dir = try TempDir()
        try dir.file("cloud/Film.mkv", "old")
        try dir.file("cloud/Film 2.mkv", "old")
        try dir.file("cloud/Show/x", "old")
        #expect(try Relocator.move(try dir.file("s/Film.mkv", "new"), into: dir.path("cloud")) == dir.path("cloud/Film 3.mkv"))
        try dir.file("s/Show/y", "new")
        #expect(try Relocator.move(dir.path("s/Show"), into: dir.path("cloud")).path == dir.path("cloud/Show 2").path)
        #expect(try Relocator.move(try dir.file("s2/Film.mkv", "newer"), into: dir.path("cloud")) == dir.path("cloud/Film 4.mkv"))
    }

    /// A partial item: only the chosen files reach the drive, in their subfolders and with the
    /// names fs-chunk-store gave them on disk; the stubs of skipped files go with the staging folder.
    @Test func onlyTheChosenFilesOfAPartialItemMove() throws {
        let dir = try TempDir()
        try dir.file("Staging/Show/S1/e1.mkv", "one")
        try dir.file("Staging/Show/S1/e2.mkv", "stub")
        try dir.file("Staging/Show/Notes Part 2.txt", "notes")
        let target = dir.path("cloud/Show")
        try Relocator.moveChosen(dir.path("Staging/Show"), paths: ["Show/S1/e1.mkv", "Show/Notes: Part 2.txt"], to: target)
        #expect(try String(contentsOf: target.appendingPathComponent("S1/e1.mkv"), encoding: .utf8) == "one")
        #expect(try String(contentsOf: target.appendingPathComponent("Notes Part 2.txt"), encoding: .utf8) == "notes")
        #expect(!FileManager.default.fileExists(atPath: target.appendingPathComponent("S1/e2.mkv").path))
        #expect(!FileManager.default.fileExists(atPath: dir.path("Staging/Show").path))
    }

    @Test func aMissingChosenFileFailsTheMoveAndKeepsTheStagingFolder() throws {
        let dir = try TempDir()
        try dir.file("Staging/Show/e1.mkv", "one")
        #expect(throws: (any Error).self) {
            try Relocator.moveChosen(dir.path("Staging/Show"), paths: ["Show/e1.mkv", "Show/gone.mkv"], to: dir.path("cloud/Show"))
        }
        #expect(FileManager.default.fileExists(atPath: dir.path("Staging/Show").path))
    }

    /// Review finding: a move that fails partway puts back what it moved, so Try Again starts
    /// from a whole staging folder.
    @Test func aMoveThatFailsPartwayPutsTheMovedFilesBack() throws {
        let dir = try TempDir()
        try dir.file("Staging/Show/a.mkv", "a")
        try dir.file("Staging/Show/sub/b.mkv", "b")
        try dir.file("cloud/Show/sub", "a file where the folder must go")
        #expect(throws: (any Error).self) {
            try Relocator.moveChosen(dir.path("Staging/Show"), paths: ["Show/a.mkv", "Show/sub/b.mkv"], to: dir.path("cloud/Show"))
        }
        #expect(try String(contentsOf: dir.path("Staging/Show/a.mkv"), encoding: .utf8) == "a")
        #expect(FileManager.default.fileExists(atPath: dir.path("Staging/Show/sub/b.mkv").path))
        #expect(!FileManager.default.fileExists(atPath: dir.path("cloud/Show/a.mkv").path))
    }

    @Test func aMissingSourceThrows() throws {
        let dir = try TempDir()
        #expect(throws: (any Error).self) { try Relocator.move(dir.path("gone.mkv"), into: dir.path("cloud")) }
    }

    @Test func anUnwritableDestinationThrowsAndKeepsTheSource() throws {
        let dir = try TempDir()
        let file = try dir.file("Staging/Film.mkv", "data")
        let locked = dir.path("locked")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        #expect(throws: (any Error).self) { try Relocator.move(file, into: locked) }
        #expect(FileManager.default.fileExists(atPath: file.path))
    }
}

@Suite struct PlacementDecoratorTests {
    let cloud = VolumeIdentity(uuid: "HD", remountURL: nil, name: "Macintosh HD", mountPath: "/")

    func staged(_ relocation: Relocation?, hold: Hold? = nil) -> DestinationLedger {
        var ledger = DestinationLedger()
        ledger["a"] = LedgerEntry(requestedDir: "/Users/me/Library/CloudStorage/GoogleDrive-x/Movies", engineDir: "/state/Staging",
                                  kind: .online, driveName: "Google Drive", volume: cloud, hold: hold, relocation: relocation)
        return ledger
    }

    func row(_ state: TransferState, error: String? = nil) -> TransferRow {
        TransferRow(id: "a", name: "Film.mkv", state: state, progress: state == .downloading ? 40 : 100, totalBytes: 100,
                    error: error, magnet: "magnet:?xt=urn:btih:a", dir: "/state/Staging")
    }

    func decorate(_ row: TransferRow, _ ledger: DestinationLedger) -> TransferRow {
        PlacementDecorator.apply([row], ledger: ledger, mounted: ["/"])[0]
    }

    @Test func aStagedDownloadReadsNormallyUntilItFinishes() {
        let r = decorate(row(.downloading), staged(nil))
        #expect(r.placement?.staged == true)
        #expect(TransferText.statusLine(r) == "Finding peers…" || TransferText.statusLine(r).hasPrefix("Stalled"))
    }

    @Test func aFinishedStagedItemIsMoving() {
        for relocation: Relocation? in [nil, .pending, .moving(target: "/x/Film.mkv")] {
            for state: TransferState in [.finished, .seeding] {
                let r = decorate(row(state), staged(relocation))
                #expect(TransferText.statusLine(r) == "Moving to Google Drive…")
                #expect(TransferText.compactStatus(r) == "Moving…")
            }
        }
    }

    @Test func aMovedItemIsInItsDriveAndLocatedByItsFinalPath() {
        let r = decorate(row(.missing), staged(.moved(path: "/Users/me/Library/CloudStorage/GoogleDrive-x/Movies/Film 2.mkv")))
        #expect(r.state == .finished, "the staging copy is gone on purpose")
        #expect(r.placement?.finalPath == "/Users/me/Library/CloudStorage/GoogleDrive-x/Movies/Film 2.mkv")
        #expect(TransferText.statusLine(r) == "In Google Drive")
        #expect(TransferText.compactStatus(r) == "In Google Drive")
    }

    @Test func aMovedItemIsMissingWhenTheAppFoundItsFinalPathGone() {
        let ledger = staged(.moved(path: "/gone/Film.mkv"))
        let r = PlacementDecorator.apply([row(.missing)], ledger: ledger, mounted: ["/"], missingFinal: ["a"])[0]
        #expect(r.state == .missing)
        #expect(TransferText.statusLine(r) == "Files not found")
    }

    @Test func aFailedMoveSaysWhyAndOffersTryAgain() {
        let r = decorate(row(.finished), staged(.failed(message: "The folder is read-only")))
        #expect(TransferText.statusLine(r) == "Couldn't move to Google Drive – The folder is read-only")
        #expect(TransferText.compactStatus(r) == "Move failed")
        #expect(TransferActions.plan(.retry, rows: [r], keepSharing: false) == [.retryMove(id: "a")])
    }

    @Test func onlineItemsAreNeverShared() {
        for relocation: Relocation? in [nil, .moved(path: "/x/Film.mkv"), .failed(message: "m")] {
            let r = decorate(row(.finished), staged(relocation))
            #expect(TransferActions.plan(.share, rows: [r], keepSharing: true).isEmpty)
        }
        var plain = row(.finished)
        plain.dir = "/Users/me/Downloads"
        #expect(!TransferActions.plan(.share, rows: [decorate(plain, DestinationLedger())], keepSharing: false).isEmpty)
    }

    @Test func deletingAMovedItemForgetsItAndTrashesTheFinalCopy() {
        let r = decorate(row(.finished), staged(.moved(path: "/x/Film 2.mkv")))
        #expect(TransferActions.plan(.delete, rows: [r], keepSharing: false) == [.control(id: "a", .remove), .trash(path: "/x/Film 2.mkv")])
    }

    @Test func spaceAndSizeHoldsExplainThePause() {
        var ledger = DestinationLedger()
        let elements = VolumeIdentity(uuid: "U1", remountURL: nil, name: "Elements", mountPath: "/Volumes/Elements")
        ledger["a"] = LedgerEntry(requestedDir: "/Volumes/Elements/Movies", engineDir: "/Volumes/Elements/Movies", kind: .external,
                                  driveName: "Elements", volume: elements, hold: .noSpace(need: 13_314_398_618, free: 3_328_599_654))
        let space = PlacementDecorator.apply([row(.paused)], ledger: ledger, mounted: ["/", "/Volumes/Elements"])[0]
        #expect(TransferText.statusLine(space) == "Paused – not enough space on \u{201C}Elements\u{201D} (needs 12.4 GB, 3.1 GB free)")
        #expect(TransferText.compactStatus(space) == "Not enough space")

        ledger["a"]?.hold = .fileTooLarge(name: "Film.mkv", size: 5 << 30, limit: (4 << 30) - 1)
        let size = PlacementDecorator.apply([row(.paused)], ledger: ledger, mounted: ["/", "/Volumes/Elements"])[0]
        #expect(TransferText.statusLine(size) == "Paused – \u{201C}Elements\u{201D} can't hold files over 4 GB")
        #expect(TransferText.compactStatus(size) == "File too large")

        // Once resumed, the hold no longer speaks for the row.
        let resumed = PlacementDecorator.apply([row(.downloading)], ledger: ledger, mounted: ["/", "/Volumes/Elements"])[0]
        #expect(!TransferText.statusLine(resumed).hasPrefix("Paused"))
    }

    @Test func engineErrorsAreTranslatedForTheDrive() {
        var ledger = DestinationLedger()
        ledger["a"] = LedgerEntry(requestedDir: "/Volumes/E", engineDir: "/Volumes/E", kind: .external, driveName: "E",
                                  volume: VolumeIdentity(uuid: "U", remountURL: nil, name: "E", mountPath: "/Volumes/E"))
        let r = PlacementDecorator.apply([row(.failed, error: "EIO: i/o error, read")], ledger: ledger, mounted: ["/", "/Volumes/E"])[0]
        #expect(TransferText.statusLine(r) == "Error: The drive stopped responding")
        let legacy = PlacementDecorator.apply([row(.failed, error: "ENOSPC: no space left")], ledger: DestinationLedger(), mounted: ["/"])[0]
        #expect(legacy.error == "The drive is full")
    }
}

// Owner 2026-11-29: "How does a user know that the file is being moved?" The 5-minute copy to his
// USB drive showed static text, and the green bar and sound came before the file was on the drive.
@Suite struct MoveFeedbackTests {
    func row(_ state: TransferState, _ relocation: Relocation?, fraction: Double? = nil) -> TransferRow {
        var r = TransferRow(id: "a", name: "Film.mkv", state: state, progress: 100, totalBytes: 10, magnet: "magnet:?xt=urn:btih:a")
        r.placement = Placement(driveName: "Spare", kind: .external, connected: true, relocation: relocation,
                                requestedDir: "/Volumes/Spare", staged: true)
        r.moveFraction = fraction
        return r
    }

    @Test func aMoveShowsHowFarItHasGot() {
        let moving = row(.finished, .moving(target: "/Volumes/Spare/Film.mkv"), fraction: 0.45)
        #expect(moving.isMoving)
        #expect(moving.barFraction == 0.45)
        #expect(TransferText.statusLine(moving) == "Moving to Spare… 45%")
        #expect(TransferText.compactStatus(moving) == "Moving… 45%")
        #expect(!row(.finished, .moved(path: "/Volumes/Spare/Film.mkv")).isMoving)
    }

    @Test func aStagedDownloadIsAnnouncedWhenItLandsNotWhenItFinishesDownloading() {
        let downloading = row(.downloading, nil)
        let done = row(.finished, nil)
        let moving = row(.finished, .moving(target: "/Volumes/Spare/Film.mkv"))
        let moved = row(.finished, .moved(path: "/Volumes/Spare/Film.mkv"))
        #expect(Completion.newlyFinished(previous: [downloading], current: [done]).isEmpty)
        #expect(Completion.newlyFinished(previous: [moving], current: [moved]) == ["a"])
        #expect(Completion.newlyFinished(previous: [moved], current: [moved]).isEmpty)
    }

    @Test func movedBytesCountFilesAndFolders() throws {
        let dir = try TempDir()
        try dir.file("one.mkv", String(repeating: "x", count: 1000))
        try dir.file("Show/a.mkv", String(repeating: "y", count: 300))
        try dir.file("Show/b.nfo", String(repeating: "z", count: 20))
        #expect(MoveProgress.bytes(at: dir.path("one.mkv")) == 1000)
        #expect(MoveProgress.bytes(at: dir.path("Show")) == 320)
        #expect(MoveProgress.bytes(at: dir.path("missing")) == 0)
    }

    @Test func pausingForAnEjectWarnsAboutAFileStillMovingThere() {
        #expect(DestinationText.ejectNotice(paused: 0, finishing: 0, moving: 1, stoppedSharing: false, drive: "Spare")
                == "A file is still moving to \u{201C}Spare\u{201D}. Eject it once that shows In \u{201C}Spare\u{201D}.")
    }
}
