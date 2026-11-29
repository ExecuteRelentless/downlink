import Foundation
import Testing
import DownlinkKit

@Suite struct FinishedItemLocatorTests {
    let dir: TempDir
    init() throws { dir = try TempDir() }

    var root: String { dir.url.path }

    func bytes(_ path: String, _ count: Int) throws {
        try dir.file(path, String(repeating: "x", count: count))
    }

    @Test func aSingleFileTorrent() throws {
        try bytes("downloads/Big Buck Bunny.mkv", 10)
        #expect(FinishedItemLocator.resolve(dir: root + "/downloads", name: "Big Buck Bunny.mkv")
            == .file(dir.path("downloads/Big Buck Bunny.mkv")))
    }

    @Test func aFolderOpensItsLargestMediaFile() throws {
        try bytes("downloads/Show/notes.nfo", 500)
        try bytes("downloads/Show/ep1.mkv", 10)
        try bytes("downloads/Show/Season 2/ep2.MP4", 30)
        let folder = dir.path("downloads/Show")
        #expect(FinishedItemLocator.resolve(dir: root + "/downloads", name: "Show")
            == .folder(folder, primaryMedia: dir.path("downloads/Show/Season 2/ep2.MP4")))
    }

    @Test func aFolderWithoutMedia() throws {
        try bytes("downloads/Game/setup.exe", 50)
        #expect(FinishedItemLocator.resolve(dir: root + "/downloads", name: "Game")
            == .folder(dir.path("downloads/Game"), primaryMedia: nil))
    }

    @Test func namesAreNormalisedLikePathJoin() throws {
        try bytes("downloads/b.mkv", 1)
        #expect(FinishedItemLocator.resolve(dir: root + "/downloads", name: "a/../b.mkv") == .file(dir.path("downloads/b.mkv")))
        #expect(FinishedItemLocator.resolve(dir: root + "/downloads", name: "./b.mkv") == .file(dir.path("downloads/b.mkv")))
    }

    @Test func aNameThatClimbsOutOfTheFolderIsRefused() throws {
        try bytes("escape.mkv", 1)
        try bytes("downloads/x", 1)
        #expect(FinishedItemLocator.resolve(dir: root + "/downloads", name: "../escape.mkv") == .missing)
        #expect(FinishedItemLocator.resolve(dir: root + "/downloads", name: "..") == .missing)
        #expect(FinishedItemLocator.resolve(dir: root + "/downloads", name: "") == .missing)
    }

    @Test func goneFromDisk() {
        #expect(FinishedItemLocator.resolve(dir: root + "/downloads", name: "Deleted.mkv") == .missing)
    }

    @Test func aFileNameWithReservedCharactersIsFoundWhereTheEngineWroteIt() throws {
        // fs-chunk-store strips < > : " / \ | ? * and control characters from each file's name.
        try bytes("downloads/Movie Part 2.mkv", 4)
        #expect(FinishedItemLocator.resolve(dir: root + "/downloads", name: "Movie: Part 2.mkv")
            == .file(dir.path("downloads/Movie Part 2.mkv")))
        // A root folder name is not sanitised, so a folder keeps its name.
        try bytes("downloads/What? Now/a.mkv", 4)
        #expect(FinishedItemLocator.resolve(dir: root + "/downloads", name: "What? Now")
            == .folder(dir.path("downloads/What? Now"), primaryMedia: dir.path("downloads/What? Now/a.mkv")))
    }

    @Test func aMovedItemIsResolvedByItsOwnPath() throws {
        try bytes("cloud/Film 2.mkv", 3)
        try bytes("cloud/Show/a.mkv", 3)
        #expect(FinishedItemLocator.resolve(url: dir.path("cloud/Film 2.mkv")) == .file(dir.path("cloud/Film 2.mkv")))
        #expect(FinishedItemLocator.resolve(url: dir.path("cloud/Show")) == .folder(dir.path("cloud/Show"), primaryMedia: dir.path("cloud/Show/a.mkv")))
        #expect(FinishedItemLocator.resolve(url: dir.path("cloud/gone.mkv")) == .missing)
    }
}
