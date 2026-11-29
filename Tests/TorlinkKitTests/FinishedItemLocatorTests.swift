import Foundation
import Testing
import TorlinkKit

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
}
