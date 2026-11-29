import Foundation
import Testing
import DownlinkKit

@Suite struct DestinationClassifierTests {
    let home = "/Users/me"

    func facts(_ path: String, name: String? = "Macintosh HD", mount: String? = "/", inside: Bool? = true,
               removable: Bool? = false, ejectable: Bool? = false, local: Bool? = true, type: String? = "apfs",
               uuid: String? = "UUID-HD", remount: String? = nil, ubiquitous: Bool? = nil) -> VolumeFacts {
        VolumeFacts(resolvedPath: path, volumeName: name, mountPath: mount, uuid: uuid, remountURL: remount,
                    isInternal: inside, isRemovable: removable, isEjectable: ejectable, isLocal: local,
                    typeName: type, isUbiquitous: ubiquitous)
    }

    func classify(_ path: String, _ facts: VolumeFacts) -> DestinationInfo {
        DestinationClassifier.classify(path: path, home: URL(fileURLWithPath: home), facts: facts)
    }

    @Test func theHomeDiskIsInternalAndNamedByItsHomeRelativePath() {
        let info = classify("/Users/me/Downloads/Downlink", facts("/Users/me/Downloads/Downlink"))
        #expect(info.kind == .internal)
        #expect(info.driveName == "Macintosh HD")
        #expect(info.subpath == "Downloads/Downlink")
        #expect(info.volume == VolumeIdentity(uuid: "UUID-HD", remountURL: nil, name: "Macintosh HD", mountPath: "/"))
        #expect(!info.isStaged)
    }

    @Test func nilValuesCountAsInternal() {
        let info = classify("/Users/me/x", VolumeFacts(resolvedPath: "/Users/me/x"))
        #expect(info.kind == .internal)
        #expect(info.driveName == "Macintosh HD")
    }

    @Test func aUSBDiskIsExternalAndNamedByTheVolume() {
        for f in [facts("/Volumes/Elements/Movies", name: "Elements", mount: "/Volumes/Elements", inside: false),
                  facts("/Volumes/Elements/Movies", name: "Elements", mount: "/Volumes/Elements", removable: true),
                  facts("/Volumes/Elements/Movies", name: "Elements", mount: "/Volumes/Elements", ejectable: true)] {
            let info = classify("/Volumes/Elements/Movies", f)
            #expect(info.kind == .external)
            #expect(info.driveName == "Elements")
            #expect(info.subpath == "Movies")
            #expect(info.volume.mountPath == "/Volumes/Elements")
        }
    }

    @Test func aShareIsNetworkEvenWhenItAlsoLooksExternal() {
        let info = classify("/Volumes/NAS/Films", facts(
            "/Volumes/NAS/Films", name: "NAS", mount: "/Volumes/NAS", inside: false, local: false, type: "smbfs",
            uuid: nil, remount: "smb://nas.local/NAS"))
        #expect(info.kind == .network)
        #expect(info.volume.key == "smb://nas.local/NAS")
    }

    @Test func identityFallsBackFromUUIDToRemountURLToName() {
        #expect(VolumeIdentity(uuid: "U", remountURL: "smb://x", name: "N", mountPath: "/Volumes/N").key == "U")
        #expect(VolumeIdentity(uuid: nil, remountURL: "smb://x", name: "N", mountPath: "/Volumes/N").key == "smb://x")
        #expect(VolumeIdentity(uuid: nil, remountURL: nil, name: "N", mountPath: "/Volumes/N").key == "N")
    }

    @Test func aCloudStorageDomainIsOnlineAndNamedForTheProvider() {
        let cases: [(String, String)] = [
            ("GoogleDrive-me@example.com", "Google Drive"), ("OneDrive-Personal", "OneDrive"),
            ("Dropbox", "Dropbox"), ("Box-Box", "Box"), ("CloudMounter-S3", "CloudMounter-S3"),
        ]
        for (folder, name) in cases {
            let path = "/Users/me/Library/CloudStorage/\(folder)/My Drive/Movies"
            let info = classify(path, facts(path))
            #expect(info.kind == .online)
            #expect(info.driveName == name)
            #expect(info.subpath == "My Drive/Movies")
            #expect(info.isStaged)
            #expect(!info.isOnlineRoot)
        }
    }

    @Test func theCloudStorageRootItselfIsRefused() {
        let path = "/Users/me/Library/CloudStorage"
        let info = classify(path, facts(path))
        #expect(info.kind == .online)
        #expect(info.isOnlineRoot)
    }

    @Test func iCloudDriveByPathOrUbiquity() {
        let path = "/Users/me/Library/Mobile Documents/com~apple~CloudDocs/Movies"
        let byPath = classify(path, facts(path))
        #expect(byPath.kind == .iCloud)
        #expect(byPath.driveName == "iCloud Drive")
        #expect(byPath.subpath == "Movies")

        // Desktop and Documents in iCloud stay at their home path.
        let docs = classify("/Users/me/Documents/Films", facts("/Users/me/Documents/Films", ubiquitous: true))
        #expect(docs.kind == .iCloud)
        #expect(docs.driveName == "iCloud Drive")
        #expect(docs.subpath == "Documents/Films")
        #expect(docs.isStaged)
    }

    @Test func aSymlinkedDropboxFolderFollowsItsTarget() {
        let info = classify("/Users/me/Dropbox/Movies", facts("/Users/me/Library/CloudStorage/Dropbox/Movies"))
        #expect(info.kind == .online)
        #expect(info.driveName == "Dropbox")
        #expect(info.path == "/Users/me/Library/CloudStorage/Dropbox/Movies")
    }

    @Test func onlineWinsOverNetworkAndExternal() {
        let path = "/Users/me/Library/CloudStorage/Dropbox"
        let info = classify(path, facts(path, inside: false, local: false))
        #expect(info.kind == .online)
    }

    @Test func theAdapterReadsTheNearestExistingFolder() throws {
        let dir = try TempDir()
        let facts = VolumeFacts.read(dir.path("not/made/yet"))
        #expect(facts.resolvedPath.hasSuffix("/not/made/yet"))
        #expect(!facts.resolvedPath.contains("/../"))
        #expect(facts.volumeName?.isEmpty == false)
        #expect(facts.mountPath != nil)
        #expect(facts.isLocal == true)
        #expect(facts.isReadOnly == false)
        #expect(facts.typeName?.isEmpty == false)
        #expect((facts.available ?? 0) > 0)
        #expect(!FileManager.default.fileExists(atPath: dir.path("not").path), "reading facts creates nothing")
    }
}

@Suite struct DestinationLedgerTests {
    let entry = LedgerEntry(
        requestedDir: "/Volumes/Elements/Movies", engineDir: "/Volumes/Elements/Movies", kind: .external,
        driveName: "Elements", volume: VolumeIdentity(uuid: "U1", remountURL: nil, name: "Elements", mountPath: "/Volumes/Elements"),
        hold: .noSpace(need: 12, free: 3), wasSharing: true, relocation: .moved(path: "/x/y"), checked: true)

    @Test func roundTripsThroughItsFile() throws {
        let dir = try TempDir()
        let file = dir.path("state/destinations.json")
        var ledger = DestinationLedger()
        ledger["abc"] = entry
        try ledger.save(to: file)
        #expect(DestinationLedger.load(from: file) == ledger)
        #expect(DestinationLedger.load(from: file)["abc"]?.hold == .noSpace(need: 12, free: 3))
    }

    @Test func toleratesUnknownAndMissingFields() throws {
        let dir = try TempDir()
        let file = try dir.file("destinations.json", """
            {"entries": {"abc": {"requestedDir": "/a", "future": 1, "hold": {"kind": "meteor"}},
                         "def": {"requestedDir": "/b", "engineDir": "/s", "kind": "online", "driveName": "Dropbox",
                                 "relocation": {"kind": "failed", "message": "nope"}}},
             "version": 9}
            """)
        let ledger = DestinationLedger.load(from: file)
        let abc = try #require(ledger["abc"])
        #expect(abc.requestedDir == "/a")
        #expect(abc.engineDir == "/a")
        #expect(abc.kind == .internal)
        #expect(abc.hold == nil)
        #expect(!abc.wasSharing && !abc.checked)
        #expect(ledger["def"]?.relocation == .failed(message: "nope"))
        #expect(ledger["def"]?.kind == .online)
    }

    @Test func aCorruptFileGivesAnEmptyLedger() throws {
        let dir = try TempDir()
        #expect(DestinationLedger.load(from: try dir.file("destinations.json", "{not json")).isEmpty)
        #expect(DestinationLedger.load(from: dir.path("absent.json")).isEmpty)
    }

    @Test func everyHoldAndRelocationSurvivesAReload() throws {
        let dir = try TempDir()
        let file = dir.path("d.json")
        var ledger = DestinationLedger()
        let holds: [Hold] = [.disconnected, .ejecting, .noSpace(need: 1, free: 0), .fileTooLarge(name: "a.mkv", size: 5, limit: 4), .fileTooLarge(name: nil, size: 6, limit: 4)]
        let moves: [Relocation] = [.pending, .moving(target: "/t"), .moved(path: "/p"), .failed(message: "m")]
        for (i, hold) in holds.enumerated() { var e = entry; e.hold = hold; ledger["h\(i)"] = e }
        for (i, move) in moves.enumerated() { var e = entry; e.relocation = move; ledger["r\(i)"] = e }
        try ledger.save(to: file)
        #expect(DestinationLedger.load(from: file) == ledger)
    }
}
