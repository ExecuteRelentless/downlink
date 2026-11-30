import Foundation
import Testing
import DownlinkKit

/// Builds bencode for fixtures: strings, integers, lists and dictionaries (keys sorted).
indirect enum B {
    case s(String), i(Int64), l([B]), d([(String, B)]), raw(String)

    var text: String {
        switch self {
        case .s(let v): "\(v.utf8.count):\(v)"
        case .i(let v): "i\(v)e"
        case .l(let v): "l" + v.map(\.text).joined() + "e"
        case .d(let v): "d" + v.sorted { $0.0 < $1.0 }.map { B.s($0.0).text + $0.1.text }.joined() + "e"
        case .raw(let v): v
        }
    }

    var data: Data { Data(text.utf8) }
}

@Suite struct TorrentMetaReaderTests {
    @Test func aSingleFileTorrent() {
        let torrent = B.d([("announce", .s("udp://x")), ("info", .d([
            ("length", .i(1000)), ("name", .s("Movie: Part 2.mkv")), ("piece length", .i(16384)), ("pieces", .s("01234567890123456789")),
        ]))])
        #expect(TorrentMetaReader.read(torrent.data) == TorrentFacts(
            name: "Movie: Part 2.mkv", files: [TorrentFile(path: "Movie: Part 2.mkv", length: 1000)], totalBytes: 1000))
    }

    @Test func aMultiFileTorrentListsItsFilesUnderTheName() {
        let torrent = B.d([("info", .d([
            ("name", .s("Show")),
            ("files", .l([
                .d([("length", .i(5)), ("path", .l([.s("S1"), .s("e1.mkv")]))]),
                .d([("length", .i(7)), ("path", .l([.s("notes.txt")]))]),
            ])),
        ]))])
        #expect(TorrentMetaReader.read(torrent.data) == TorrentFacts(
            name: "Show", files: [TorrentFile(path: "Show/S1/e1.mkv", length: 5), TorrentFile(path: "Show/notes.txt", length: 7)],
            totalBytes: 12))
    }

    @Test func malformedInputIsNil() {
        for text in ["", "d", "d4:infoe", "d4:infod4:name1:xee", "i12e", "d4:infod6:lengthi-5e4:name1:xee",
                     "d4:infod6:lengthi10e4:name99:xee", "l" + String(repeating: "l", count: 5000)] {
            #expect(TorrentMetaReader.read(Data(text.utf8)) == nil, "\(text.prefix(30))")
        }
    }

    @Test func lengthsThatOverflowAreRejected() {
        let huge = Int64.max
        let torrent = B.d([("info", .d([("name", .s("x")), ("files", .l([
            .d([("length", .i(huge)), ("path", .l([.s("a")]))]),
            .d([("length", .i(huge)), ("path", .l([.s("b")]))]),
        ]))]))])
        #expect(TorrentMetaReader.read(torrent.data) == nil)
        #expect(TorrentMetaReader.read(Data("d4:infod6:lengthi99999999999999999999999e4:name1:xee".utf8)) == nil)
    }

    @Test func aV2OnlyTorrentIsNil() {
        let torrent = B.d([("info", .d([("name", .s("x")), ("meta version", .i(2)), ("file tree", .d([("x", .d([]))]))]))])
        #expect(TorrentMetaReader.read(torrent.data) == nil)
    }
}

@Suite struct DestinationChecksTests {
    static let gb: Int64 = 1 << 30
    static let mb: Int64 = 1 << 20

    func drive(_ kind: DestinationKind = .external, name: String = "Elements", type: String? = "apfs", important: Int64? = nil,
               available: Int64? = 100 * gb, readOnly: Bool? = false, maxFile: Int64? = nil, key: String = "U1") -> DestinationInfo {
        DestinationInfo(
            path: "/Volumes/\(name)/Movies", kind: kind, driveName: name,
            volume: VolumeIdentity(uuid: key, remountURL: nil, name: name, mountPath: "/Volumes/\(name)"),
            subpath: "Movies", isOnlineRoot: false,
            facts: VolumeFacts(resolvedPath: "/Volumes/\(name)/Movies", isReadOnly: readOnly, typeName: type,
                               availableForImportantUsage: important, available: available, maxFileSize: maxFile))
    }

    func facts(total: Int64?, files: [(String, Int64)] = [], name: String = "Film") -> TorrentFacts {
        TorrentFacts(name: name, files: files.map { TorrentFile(path: $0.0, length: $0.1) }, totalBytes: total)
    }

    /// With files picked, the checks see only those: the space they need and the largest of them.
    @Test func onlyTheChosenFilesAreChecked() {
        let pack = facts(total: 9 * Self.gb, files: [("Pack/big.mkv", 5 * Self.gb), ("Pack/a.mkv", 3 * Self.gb), ("Pack/b.srt", Self.gb)])
        let chosen = pack.choosing([1, 2])
        #expect(chosen.totalBytes == 4 * Self.gb)
        #expect(chosen.files.map(\.path) == ["Pack/a.mkv", "Pack/b.srt"])
        #expect(pack.choosing(nil) == pack)
        #expect(pack.choosing([7]) == pack, "a choice naming no real file means every file")

        let small = drive(available: 6 * Self.gb)
        #expect(DestinationChecks.preAdd(small, facts: pack).first?.isRefusal == true)
        #expect(DestinationChecks.preAdd(small, facts: chosen).isEmpty)
        let fat = drive(type: "msdos")
        #expect(DestinationChecks.preAdd(fat, facts: pack).contains { if case .fileTooLarge = $0 { true } else { false } })
        #expect(!DestinationChecks.preAdd(fat, facts: chosen).contains { if case .fileTooLarge = $0 { true } else { false } })
        // No file list (a bare magnet): nothing to narrow.
        #expect(facts(total: 9 * Self.gb).choosing([0]) == facts(total: 9 * Self.gb))
    }

    @Test func spaceKeepsTwoHundredMegabytesOfHeadroom() {
        let free = 10 * Self.gb
        let fits = 10 * Self.gb - DestinationChecks.headroom
        #expect(DestinationChecks.preAdd(drive(available: free), facts: facts(total: fits)).isEmpty)
        #expect(DestinationChecks.preAdd(drive(available: free), facts: facts(total: fits + 1))
            == [.noSpace(drive: "Elements", need: fits + 1, free: free)])
    }

    @Test func otherDownloadsOnTheDriveCountAsReserved() {
        let result = DestinationChecks.preAdd(drive(available: 10 * Self.gb), facts: facts(total: 5 * Self.gb), reserved: 5 * Self.gb)
        #expect(result == [.noSpace(drive: "Elements", need: 5 * Self.gb, free: 5 * Self.gb)])
    }

    @Test func importantUsageCapacityWinsWhenReported() {
        #expect(DestinationChecks.preAdd(drive(important: 50 * Self.gb, available: 1 * Self.gb), facts: facts(total: 20 * Self.gb)).isEmpty)
        #expect(DestinationChecks.preAdd(drive(important: 0, available: 1 * Self.gb), facts: facts(total: 20 * Self.gb))
            == [.noSpace(drive: "Elements", need: 20 * Self.gb, free: 1 * Self.gb)])
    }

    @Test func unknownCapacityOnlyWarns() {
        let result = DestinationChecks.preAdd(drive(.network, name: "NAS", available: nil), facts: facts(total: 1))
        #expect(result == [.spaceUnknown(drive: "NAS")])
        #expect(!result[0].isRefusal)
        #expect(DestinationChecks.preAdd(drive(available: 1 * Self.gb), facts: facts(total: nil)).isEmpty, "no size, no space check")
    }

    @Test func fat32HoldsFilesUpToFourGigabytesLessOneByte() {
        let limit = 4 * Self.gb - 1
        let stick = drive(type: "msdos", available: 100 * Self.gb)
        #expect(DestinationChecks.preAdd(stick, facts: facts(total: limit, files: [("Film.mkv", limit)])).isEmpty)
        #expect(DestinationChecks.preAdd(stick, facts: facts(total: limit + 1, files: [("Film.mkv", limit + 1)]))
            == [.fileTooLarge(drive: "Elements", name: "Film.mkv", size: limit + 1, limit: limit, fat32: true)])
    }

    @Test func aReportedMaximumWinsAndOnlyTheLargestFileCounts() {
        let small = drive(maxFile: 100)
        let multi = facts(total: 250, files: [("Film/a", 90), ("Film/b", 150), ("Film/c", 10)])
        #expect(DestinationChecks.preAdd(small, facts: multi)
            == [.fileTooLarge(drive: "Elements", name: "Film/b", size: 150, limit: 100, fat32: false)])
        #expect(DestinationChecks.preAdd(small, facts: facts(total: 5000)).isEmpty, "unknown files, no per-file check")
    }

    @Test func aReadOnlyDriveIsRefusedAndNTFSSaysWhy() {
        #expect(DestinationChecks.preAdd(drive(type: "ntfs", readOnly: true), facts: facts(total: 1)) == [.readOnly(drive: "Elements", ntfs: true)])
        #expect(DestinationChecks.preAdd(drive(readOnly: true), facts: facts(total: 1)) == [.readOnly(drive: "Elements", ntfs: false)])
    }

    @Test func reservedCharactersWarnOnFATAndExFATOnly() {
        let named = facts(total: 1, files: [("What? Now/a.mkv", 1)], name: "What? Now")
        #expect(DestinationChecks.preAdd(drive(type: "exfat"), facts: named) == [.reservedNames(drive: "Elements")])
        #expect(DestinationChecks.preAdd(drive(type: "msdos"), facts: facts(total: 1, name: "A: B")) == [.reservedNames(drive: "Elements")])
        #expect(DestinationChecks.preAdd(drive(type: "apfs"), facts: named).isEmpty)
    }

    @Test func aStagedAddNeedsSpaceOnBothVolumes() {
        let cloud = drive(.online, name: "Google Drive", available: 1 * Self.gb, key: "CLOUDVOL")
        let staging = drive(.internal, name: "Macintosh HD", available: 100 * Self.gb, key: "HD")
        #expect(DestinationChecks.preAdd(cloud, facts: facts(total: 5 * Self.gb), staging: staging)
            == [.noSpace(drive: "Google Drive", need: 5 * Self.gb, free: 1 * Self.gb)])
        let tightStaging = drive(.internal, name: "Macintosh HD", available: 1 * Self.gb, key: "HD")
        let roomyCloud = drive(.online, name: "Google Drive", available: 100 * Self.gb, key: "CLOUDVOL")
        #expect(DestinationChecks.preAdd(roomyCloud, facts: facts(total: 5 * Self.gb), staging: tightStaging)
            == [.noSpace(drive: "Macintosh HD", need: 5 * Self.gb, free: 1 * Self.gb)])
        // Same volume: checked once.
        let sameVolume = drive(.online, name: "Google Drive", available: 1 * Self.gb, key: "HD")
        #expect(DestinationChecks.preAdd(sameVolume, facts: facts(total: 5 * Self.gb), staging: staging).count == 1)
    }

    @Test func afterMetadataOnlyHoldsAreReturned() {
        let stick = drive(type: "msdos", available: 1 * Self.gb)
        let results = DestinationChecks.postMetadata(stick, facts: facts(total: 5 * Self.gb, files: [("Film: x.mkv", 5 * Self.gb)]))
        #expect(results.map(\.hold) == [.noSpace(need: 5 * Self.gb, free: 1 * Self.gb), .fileTooLarge(name: "Film: x.mkv", size: 5 * Self.gb, limit: 4 * Self.gb - 1)])
    }

    @Test func refusalsAndWarningsReadAsThePlanSays() {
        #expect(CheckResult.noSpace(drive: "Elements", need: 13_314_398_618, free: 3_328_599_654).alert.title
            == "Not enough space on \u{201C}Elements\u{201D}.")
        #expect(CheckResult.noSpace(drive: "Elements", need: 13_314_398_618, free: 3_328_599_654).alert.message
            == "This download needs 12.4 GB and 3.1 GB is free.")
        #expect(CheckResult.fileTooLarge(drive: "Elements", name: nil, size: 5 * Self.gb, limit: 4 * Self.gb - 1, fat32: true).alert.message
            == "It's formatted as MS-DOS (FAT32). Choose another drive, or reformat it as ExFAT in Disk Utility.")
        #expect(CheckResult.fileTooLarge(drive: "Elements", name: nil, size: 5 * Self.gb, limit: 4 * Self.gb - 1, fat32: true).alert.title
            == "\u{201C}Elements\u{201D} can't hold files larger than 4 GB.")
        #expect(CheckResult.readOnly(drive: "Elements", ntfs: true).alert.message == "Macs can't write to Windows NTFS drives.")
        #expect(CheckResult.reservedNames(drive: "Elements").alert.buttons == [.downloadAnyway, .cancel])
        #expect(CheckResult.spaceUnknown(drive: "NAS").alert.title == "Couldn't tell how much space is free on \u{201C}NAS\u{201D}.")
    }
}

@Suite struct EngineErrorTextTests {
    @Test func codesBecomeSentences() {
        let blocked = DrivePrompts.blocked(appName: AppInfo.name)
        #expect(EngineErrorText.plain("ENOSPC: no space left on device, write", kind: .external) == "The drive is full")
        #expect(EngineErrorText.plain("EFBIG: file too large, write", kind: .external) == "A file is too large for this drive")
        #expect(EngineErrorText.plain("EROFS: read-only file system, open '/Volumes/X/a'", kind: .external) == "The drive is read-only")
        #expect(EngineErrorText.plain("EACCES: permission denied, mkdir '/Volumes/X'", kind: .external) == blocked)
        #expect(EngineErrorText.plain("EPERM: operation not permitted, open", kind: .internal) == blocked)
        #expect(EngineErrorText.plain("EIO: i/o error, read", kind: .network) == "The drive stopped responding")
        #expect(EngineErrorText.plain("ENXIO: no such device", kind: .external) == "The drive stopped responding")
    }

    @Test func otherwiseTheRawTextStays() {
        #expect(EngineErrorText.plain("ENOENT: no such file or directory, open '/x'", kind: .internal) == "ENOENT: no such file or directory, open '/x'")
        #expect(EngineErrorText.plain("tracker said no", kind: .external) == "tracker said no")
        #expect(EngineErrorText.plain("SENOSPCX", kind: .external) == "SENOSPCX", "codes match as whole words")
    }
}
