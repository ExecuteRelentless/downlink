import Foundation
import Testing
import DownlinkKit

@Suite struct VolumePlannerTests {
    let elements = VolumeIdentity(uuid: "U-ELEMENTS", remountURL: nil, name: "Elements", mountPath: "/Volumes/Elements")

    func ledger(_ ids: [String], hold: Hold? = nil, wasSharing: Bool = false, volume: VolumeIdentity? = nil) -> DestinationLedger {
        var ledger = DestinationLedger()
        let volume = volume ?? elements
        for id in ids {
            ledger[id] = LedgerEntry(requestedDir: volume.mountPath + "/Movies", engineDir: volume.mountPath + "/Movies", kind: .external,
                                     driveName: volume.name, volume: volume, hold: hold, wasSharing: wasSharing)
        }
        return ledger
    }

    func item(_ id: String, _ state: VolumeItem.State, _ dir: String = "/Volumes/Elements/Movies") -> VolumeItem {
        VolumeItem(id: id, dir: dir, state: state)
    }

    @Test func atLaunchItemsOnAMissingDrivePauseWithAHold() {
        let items = [item("a", .active), item("s", .seeding), item("f", .failed), item("u", .paused), item("d", .finished)]
        let plan = VolumePlanner.launchPlan(items: items, ledger: ledger(["a", "s", "f", "u", "d"]), mounted: [])
        #expect(plan.pause == ["a"])
        #expect(plan.stopSeeding == ["s"])
        #expect(plan.resume.isEmpty && plan.rebase.isEmpty && plan.repairFailed.isEmpty)
        #expect(plan.ledger["a"]?.hold == .disconnected)
        #expect(plan.ledger["s"]?.hold == .disconnected && plan.ledger["s"]?.wasSharing == true)
        #expect(plan.ledger["f"]?.hold == .disconnected, "failed items are tagged too")
        #expect(plan.ledger["u"]?.hold == nil, "a user's pause is left alone")
        #expect(plan.ledger["d"]?.hold == nil)
    }

    @Test func itemsAddedBeforeDrivesAreFoundByTheirPath() {
        let plan = VolumePlanner.launchPlan(items: [item("old", .active, "/Volumes/Gone/x"), item("home", .active, "/Users/me/Downloads")],
                                            ledger: DestinationLedger(), mounted: [])
        #expect(plan.pause == ["old"])
        #expect(plan.ledger["old"]?.hold == .disconnected)
        #expect(plan.ledger["old"]?.driveName == "Gone")
        #expect(plan.ledger["home"] == nil)
    }

    @Test func identityMatchesByUUIDNotName() {
        let impostor = VolumeIdentity(uuid: "U-OTHER", remountURL: nil, name: "Elements", mountPath: "/Volumes/Elements")
        let plan = VolumePlanner.launchPlan(items: [item("a", .active)], ledger: ledger(["a"]), mounted: [impostor])
        #expect(plan.pause == ["a"], "another disk with the same name is not this one")
        #expect(VolumePlanner.onMount(impostor, items: [item("a", .paused)], ledger: ledger(["a"], hold: .disconnected)).resume.isEmpty)
    }

    @Test func aRemountAtANewPathIsRebasedOnTheNextStart() {
        let moved = VolumeIdentity(uuid: "U-ELEMENTS", remountURL: nil, name: "Elements", mountPath: "/Volumes/Elements 1")
        let plan = VolumePlanner.onMount(moved, items: [item("a", .paused), item("f", .failed)],
                                         ledger: ledger(["a", "f"], hold: .disconnected))
        #expect(plan.rebase == [PathRebase(from: "/Volumes/Elements", to: "/Volumes/Elements 1")])
        #expect(plan.repairFailed == ["f"])
        #expect(plan.resume == ["a", "f"])
        #expect(plan.needsRestart)
        #expect(plan.ledger["a"]?.hold == nil)
        #expect(plan.ledger["a"]?.engineDir == "/Volumes/Elements 1/Movies")
        #expect(plan.ledger["a"]?.volume.mountPath == "/Volumes/Elements 1")
    }

    @Test func aRemountAtTheSamePathOnlyResumesWhatTheAppHeld() {
        var l = ledger(["a", "s"], hold: .disconnected)
        l["s"]?.wasSharing = true
        l["u"] = ledger(["u"])["u"]
        let plan = VolumePlanner.onMount(elements, items: [item("a", .paused), item("s", .finished), item("u", .paused)], ledger: l)
        #expect(plan.resume == ["a"])
        #expect(plan.startSeeding == ["s"])
        #expect(!plan.needsRestart)
        #expect(plan.ledger["s"]?.wasSharing == false && plan.ledger["s"]?.hold == nil)
        #expect(plan.ledger["u"]?.hold == nil)
    }

    @Test func ejectingPausesSoFinderCanEjectThenUnmountMarksItDisconnected() {
        let items = [item("a", .active), item("s", .seeding), item("u", .paused), item("x", .active, "/Volumes/Elements 2/x")]
        let eject = VolumePlanner.onUnmount(mountPath: "/Volumes/Elements", items: items, ledger: ledger(["a", "s", "u"]), ejecting: true)
        #expect(eject.pause == ["a"])
        #expect(eject.stopSeeding == ["s"])
        #expect(eject.ledger["a"]?.hold == .ejecting)
        #expect(eject.ledger["u"]?.hold == nil)

        let after = [item("a", .paused), item("s", .finished), item("u", .paused), item("f", .failed)]
        var l = eject.ledger
        l["f"] = ledger(["f"])["f"]
        let gone = VolumePlanner.onUnmount(mountPath: "/Volumes/Elements", items: after, ledger: l, ejecting: false)
        #expect(gone.pause.isEmpty)
        #expect(gone.ledger["a"]?.hold == .disconnected)
        #expect(gone.ledger["s"]?.hold == .disconnected && gone.ledger["s"]?.wasSharing == true)
        #expect(gone.ledger["f"]?.hold == .disconnected)
        #expect(gone.ledger["u"]?.hold == nil)
    }

    // Owner's test 2026-11-29: an eject in the moment between "all bytes in" and torlink's
    // done froze the item at 100% Paused with a damaged file. Let it finish instead.
    @Test func anEjectDoesNotPauseADownloadThatHasAllItsBytes() {
        let items = [item("f", .finishing), item("a", .active)]
        let eject = VolumePlanner.onUnmount(mountPath: "/Volumes/Elements", items: items, ledger: ledger(["f", "a"]), ejecting: true)
        #expect(eject.pause == ["a"])
        #expect(eject.ledger["f"]?.hold == nil)
        // Pulled out for real: nothing left to finish there, so it is held like any download.
        let gone = VolumePlanner.onUnmount(mountPath: "/Volumes/Elements", items: items, ledger: ledger(["f", "a"]), ejecting: false)
        #expect(gone.pause == ["f", "a"])
        #expect(gone.ledger["f"]?.hold == .disconnected)
    }

    // The hold is the only memory that the app paused it: clear it only once the resume went through.
    @Test func aHoldStaysWhenItsResumeDidNotGoThrough() {
        let plan = VolumePlanner.onMount(elements,
                                         items: [item("a", .paused), item("b", .paused)], ledger: ledger(["a", "b"], hold: .disconnected))
        #expect(plan.resume == ["a", "b"])
        // The plan's ledger is saved first; afterwards only the failed resumes get their hold back,
        // on top of whatever the ledger holds by then (here "c" changed meanwhile).
        var current = plan.ledger
        current["c"] = ledger(["c"], hold: .ejecting)["c"]
        let after = plan.restoringHolds(failed: ["a"], onto: current)
        #expect(after["a"]?.hold == .disconnected)
        #expect(after["b"]?.hold == nil)
        #expect(after["c"]?.hold == .ejecting)
    }

    @Test func pausingForAnEjectSaysWhenADownloadIsStillFinishing() {
        #expect(DestinationText.ejectNotice(paused: 2, finishing: 0, stoppedSharing: false, drive: "Spare")
                == "Paused 2 downloads on \u{201C}Spare\u{201D}. You can eject it now.")
        #expect(DestinationText.ejectNotice(paused: 0, finishing: 1, stoppedSharing: false, drive: "Spare")
                == "1 download on \u{201C}Spare\u{201D} is finishing. Eject it once that shows Finished.")
        #expect(DestinationText.ejectNotice(paused: 0, finishing: 0, stoppedSharing: true, drive: "Spare")
                == "Stopped sharing on \u{201C}Spare\u{201D}. You can eject it now.")
    }

    @Test func aNetworkShareWithoutAUUIDMatchesByItsURL() {
        let share = VolumeIdentity(uuid: nil, remountURL: "smb://nas/Films", name: "Films", mountPath: "/Volumes/Films")
        let other = VolumeIdentity(uuid: nil, remountURL: "smb://other/Films", name: "Films", mountPath: "/Volumes/Films")
        let held = ledger(["a"], hold: .disconnected, volume: share)
        #expect(VolumePlanner.onMount(share, items: [item("a", .paused, "/Volumes/Films/Movies")], ledger: held).resume == ["a"])
        #expect(VolumePlanner.onMount(other, items: [item("a", .paused, "/Volumes/Films/Movies")], ledger: held).resume.isEmpty)
    }

    @Test func onlineItemsInStagingAreNotOnTheDrive() {
        var l = DestinationLedger()
        l["c"] = LedgerEntry(requestedDir: "/Volumes/Elements/cloud", engineDir: "/state/Staging", kind: .online, driveName: "Dropbox", volume: elements)
        #expect(VolumePlanner.launchPlan(items: [item("c", .active, "/state/Staging")], ledger: l, mounted: []).pause.isEmpty)
    }
}

@Suite struct StateFileEditorTests {
    let queue = """
        [
          {
            "id": "a",
            "magnet": "magnet:?xt=urn:btih:a",
            "dir": "/Volumes/Elements/Movies",
            "status": "downloading",
            "future": {"kept": true}
          },
          {
            "id": "f",
            "magnet": "magnet:?xt=urn:btih:f",
            "dir": "/Volumes/Elements",
            "status": "failed",
            "error": "EACCES"
          },
          {
            "id": "z",
            "magnet": "magnet:?xt=urn:btih:z",
            "dir": "/Volumes/Elements 2/x",
            "status": "queued"
          }
        ]
        """

    func files(_ dir: TempDir) throws -> URL {
        try dir.file("data/queue.json", queue)
        try dir.file("data/history.json", #"[{"id": "h", "dir": "/Volumes/Elements/Done", "name": "H"}]"#)
        try dir.file("data/seeds.json", #"[{"id": "h", "status": "seeding"}, {"id": "q", "status": "seeding"}]"#)
        return dir.path("data")
    }

    func object(_ url: URL) throws -> [[String: Any]] {
        try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [[String: Any]]
    }

    @Test func editsStatusesRepairsFailuresAndRebasesOnComponentBoundaries() throws {
        let dir = try TempDir()
        let data = try files(dir)
        let edit = StateEdit(pause: ["a", "z"], stopSeeding: ["h"], repairFailed: ["f"],
                             rebase: [PathRebase(from: "/Volumes/Elements", to: "/Volumes/Elements 1")])
        #expect(StateFileEditor.apply(edit, dataDir: data))

        let q = try object(data.appendingPathComponent("queue.json"))
        #expect(q[0]["status"] as? String == "paused")
        #expect(q[0]["dir"] as? String == "/Volumes/Elements 1/Movies")
        #expect((q[0]["future"] as? [String: Any])?["kept"] as? Bool == true, "unknown keys survive")
        #expect(q[1]["status"] as? String == "paused" && q[1]["error"] == nil)
        #expect(q[1]["dir"] as? String == "/Volumes/Elements 1")
        #expect(q[2]["status"] as? String == "paused")
        #expect(q[2]["dir"] as? String == "/Volumes/Elements 2/x", "only whole path components are rebased")
        #expect(try object(data.appendingPathComponent("history.json"))[0]["dir"] as? String == "/Volumes/Elements 1/Done")
        let seeds = try object(data.appendingPathComponent("seeds.json"))
        #expect(seeds.map { $0["status"] as? String } == ["paused", "seeding"])

        let decoded = StateFiles.decodeQueue(try Data(contentsOf: data.appendingPathComponent("queue.json")))
        #expect(decoded.map(\.status) == ["paused", "paused", "paused"])
        #expect(decoded.map(\.error) == [nil, nil, nil])
    }

    @Test func nothingToChangeWritesNothing() throws {
        let dir = try TempDir()
        let data = try files(dir)
        let before = try FileManager.default.attributesOfItem(atPath: data.appendingPathComponent("queue.json").path)[.systemFileNumber] as? Int
        #expect(!StateFileEditor.apply(StateEdit(pause: ["nobody"]), dataDir: data))
        #expect(!StateFileEditor.apply(StateEdit(pause: ["f"]), dataDir: data), "a failed item is not paused, only repaired")
        let after = try FileManager.default.attributesOfItem(atPath: data.appendingPathComponent("queue.json").path)[.systemFileNumber] as? Int
        #expect(before == after)
    }

    @Test func aMalformedFileIsLeftUntouched() throws {
        let dir = try TempDir()
        try dir.file("data/queue.json", "[{oops")
        #expect(!StateFileEditor.apply(StateEdit(pause: ["a"]), dataDir: dir.path("data")))
        #expect(try String(contentsOf: dir.path("data/queue.json"), encoding: .utf8) == "[{oops")
    }
}

@Suite(.serialized, .enabled(if: InstalledTools.available, "torlnk is not installed"))
struct LaunchRepairEngineTests {
    static let id = "b9df29de659e590a8ad3cb084407be38ec2ce4f2"

    /// Without the repair, serve would start this download (and the network) into a folder
    /// whose drive is gone. The drive is a ledger entry for a volume nobody has mounted.
    @Test(.timeLimit(.minutes(1)))
    func anItemOnAMissingDriveComesBackPaused() async throws {
        let sandbox = try await EngineSandbox.make()
        let first = EngineProcess(config: sandbox.config(downloadDir: sandbox.dir.path("A")))
        _ = try await first.start()
        #expect(await first.stop() == .exited(code: 0))

        let gone = sandbox.dir.path("GoneDrive/Movies").path
        let data = sandbox.stateDir.appendingPathComponent("data")
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        try """
            [{"id": "\(Self.id)", "name": "Away", "magnet": "magnet:?xt=urn:btih:\(Self.id)", "dir": "\(gone)",
              "status": "downloading", "progress": 0, "totalBytes": 0, "downloadedBytes": 0, "speed": 0, "peers": 0, "addedAt": 1}]
            """.write(to: data.appendingPathComponent("queue.json"), atomically: true, encoding: .utf8)
        var ledger = DestinationLedger()
        ledger[Self.id] = LedgerEntry(
            requestedDir: gone, engineDir: gone, kind: .external, driveName: "GoneDrive",
            volume: VolumeIdentity(uuid: "NOT-MOUNTED", remountURL: nil, name: "GoneDrive", mountPath: sandbox.dir.path("GoneDrive").path))

        let repair = LaunchRepair.run(dataDir: data, ledger: ledger, mounted: [])
        #expect(repair.ledger[Self.id]?.hold == .disconnected)

        let second = EngineProcess(config: sandbox.config(downloadDir: sandbox.dir.path("B")))
        let endpoint = try await second.start()
        let snapshot = try await DownlinkAPI(endpoint: endpoint).downloads()
        #expect(snapshot.downloads.map(\.status) == [.paused])
        #expect(await second.stop() == .exited(code: 0))
        #expect(!FileManager.default.fileExists(atPath: gone), "nothing was written for the missing drive")
    }
}

@Suite struct PlacementDisconnectTests {
    func entry(hold: Hold? = nil) -> DestinationLedger {
        var ledger = DestinationLedger()
        ledger["a"] = LedgerEntry(requestedDir: "/Volumes/Elements/Movies", engineDir: "/Volumes/Elements/Movies", kind: .external,
                                  driveName: "Elements",
                                  volume: VolumeIdentity(uuid: "U", remountURL: nil, name: "Elements", mountPath: "/Volumes/Elements"),
                                  hold: hold)
        return ledger
    }

    func row(_ state: TransferState) -> TransferRow {
        TransferRow(id: "a", name: "Film.mkv", state: state, progress: 50, totalBytes: 10, magnet: "magnet:?xt=urn:btih:a",
                    dir: "/Volumes/Elements/Movies")
    }

    // A pause that landed after every byte arrived: say how to finish it, not a bare "Paused".
    @Test func aDownloadPausedAtFullProgressSaysResumeFinishesIt() {
        var r = row(.paused)
        r.progress = 100
        #expect(TransferText.statusLine(r) == "Paused before its final check – Resume to finish")
        #expect(TransferText.compactStatus(r) == "Resume to finish")
        #expect(TransferText.statusLine(row(.paused)) == "Paused")
    }

    @Test func aDisconnectedDriveExplainsThePause() {
        let r = PlacementDecorator.apply([row(.paused)], ledger: entry(hold: .disconnected), mounted: ["/"])[0]
        #expect(TransferText.statusLine(r) == "Paused – \u{201C}Elements\u{201D} isn't connected")
        #expect(TransferText.compactStatus(r) == "Drive not connected")
        let failed = PlacementDecorator.apply([row(.failed)], ledger: entry(hold: .disconnected), mounted: ["/"])[0]
        #expect(TransferText.statusLine(failed) == "\u{201C}Elements\u{201D} isn't connected")
    }

    @Test func ejectingSaysItIsSafe() {
        let r = PlacementDecorator.apply([row(.paused)], ledger: entry(hold: .ejecting), mounted: ["/", "/Volumes/Elements"])[0]
        #expect(TransferText.statusLine(r) == "Paused – safe to eject \u{201C}Elements\u{201D}")
        #expect(TransferText.compactStatus(r) == "Paused")
    }

    @Test func aFinishedItemOnAMissingDriveIsNotMissing() {
        for state: TransferState in [.finished, .missing] {
            let r = PlacementDecorator.apply([row(state)], ledger: entry(), mounted: ["/"])[0]
            #expect(r.state == .finished)
            #expect(r.placement?.connected == false)
            #expect(TransferText.statusLine(r) == "On \u{201C}Elements\u{201D} – not connected")
            #expect(TransferText.compactStatus(r) == "Not connected")
            #expect(TransferActions.plan(.delete, rows: [r], keepSharing: false).isEmpty, "nothing there to delete")
            #expect(TransferActions.plan(.share, rows: [r], keepSharing: false).isEmpty)
            #expect(!TransferActions.plan(.remove, rows: [r], keepSharing: false).isEmpty)
        }
        let back = PlacementDecorator.apply([row(.missing)], ledger: entry(), mounted: ["/", "/Volumes/Elements"])[0]
        #expect(back.state == .missing)
    }
}

@Suite struct VerifyingTextTests {
    @Test func afterARestartAStalledRowIsCheckingItsData() {
        var row = TransferRow(id: "a", name: "Film.mkv", state: .downloading, progress: 40, totalBytes: 100)
        #expect(TransferText.statusLine(row) == "Stalled – no peers connected")
        row.verifying = true
        #expect(TransferText.statusLine(row) == "Checking downloaded data…")
        #expect(TransferText.compactStatus(row) == "Checking…")
        row.peers = 3
        #expect(TransferText.statusLine(row).hasPrefix("Downloading from 3 peers"), "peers mean the check is over")
    }
}

@Suite struct ReviewFindingTests {
    let elements = VolumeIdentity(uuid: "U-ELEMENTS", remountURL: nil, name: "Elements", mountPath: "/Volumes/Elements")

    @Test func itemsAddedBeforeDrivesMatchTheirMountedDiskByNameAndAdoptItsUUID() {
        let plan = VolumePlanner.launchPlan(items: [VolumeItem(id: "old", dir: "/Volumes/Elements/x", state: .active)],
                                            ledger: DestinationLedger(), mounted: [elements])
        #expect(plan.pause.isEmpty)
        #expect(plan.ledger["old"]?.hold == nil)
        #expect(plan.ledger["old"]?.volume.uuid == "U-ELEMENTS")
    }

    @Test func launchRepairKeepsAPauseForEjectWhileTheDriveIsStillThere() {
        var ledger = DestinationLedger()
        ledger["a"] = LedgerEntry(requestedDir: "/Volumes/Elements/M", engineDir: "/Volumes/Elements/M", kind: .external,
                                  driveName: "Elements", volume: elements, hold: .ejecting)
        let item = VolumeItem(id: "a", dir: "/Volumes/Elements/M", state: .paused)
        let launch = VolumePlanner.launchPlan(items: [item], ledger: ledger, mounted: [elements])
        #expect(launch.resume.isEmpty)
        #expect(launch.ledger["a"]?.hold == .ejecting)
        // A real remount (or a failed eject) still carries on.
        #expect(VolumePlanner.onMount(elements, items: [item], ledger: ledger).resume == ["a"])
    }

    func moved() -> TransferRow {
        var ledger = DestinationLedger()
        ledger["a"] = LedgerEntry(requestedDir: "/cloud", engineDir: "/state/Staging", kind: .online, driveName: "Dropbox",
                                  volume: elements, relocation: .moved(path: "/cloud/Film.mkv"))
        return PlacementDecorator.apply([TransferRow(id: "a", name: "Film.mkv", state: .finished)], ledger: ledger, mounted: ["/"])[0]
    }

    @Test func deletingAMovedItemSaysItGoesToTheTrash() {
        let prompt = TransferActions.removePrompt(rows: [moved()], deleteFiles: true)
        #expect(prompt?.message == "They are moved to the Trash.")
        #expect(prompt?.destructive == true)
    }

    @Test func rowsNeedAttentionForHoldsTheUserMustFixAndFailedMoves() {
        var row = TransferRow(id: "a", name: "x", state: .paused)
        #expect(!row.needsAttention)
        row.placement = Placement(driveName: "E", kind: .external, connected: true, hold: .noSpace(need: 1, free: 0), requestedDir: "/V")
        #expect(row.needsAttention)
        row.placement?.hold = .disconnected
        #expect(!row.needsAttention)
        row = TransferRow(id: "a", name: "x", state: .finished,
                          placement: Placement(driveName: "D", kind: .online, connected: true, relocation: .failed(message: "m"), requestedDir: "/c"))
        #expect(row.needsAttention && row.moveFailed)
        #expect(TransferRow(id: "b", name: "y", state: .failed).needsAttention)
    }
}
