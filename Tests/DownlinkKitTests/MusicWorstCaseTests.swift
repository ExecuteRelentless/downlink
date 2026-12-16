import Foundation
import Testing
import DownlinkKit

@Suite struct MusicWorstCaseTests {
    @Test func handlesZeroOneAndThousandTracksWithWorstCaseStrings() {
        let root = URL(fileURLWithPath: "/tmp/Music", isDirectory: true)
        let worstTracks: [SpotifyTrack] = [
            SpotifyTrack(id: "w1", title: "Aleksandra Wiśniewska-Kowalczyk — Live Acoustic", artists: ["Đặng Thị Ngọc Hân"], album: "Benachrichtigungseinstellungen", trackNumber: 1, year: 2025, durationMs: 215_000),
            SpotifyTrack(id: "w2", title: "نور الهدى عبد الرحمن", artists: ["👩🏽‍💻 Priya", "🦊 Fox"], album: "王秀英", trackNumber: 2, year: nil, durationMs: 0),
            SpotifyTrack(id: "w3", title: "J", artists: [""], album: nil, trackNumber: nil, year: nil, durationMs: 4_622_400_000),
            SpotifyTrack(id: "w4", title: String(repeating: "long-track-title-", count: 20), artists: ["Christopher Alexander Montgomery III"], album: "Paramètres de confidentialité et de sécurité", trackNumber: 999, year: 1999, durationMs: 120_000),
        ]

        for track in worstTracks {
            let dest = MusicPath.destination(root: root, track: track, format: .m4a)
            #expect(dest.path.hasPrefix("/tmp/Music/"))
            #expect(dest.lastPathComponent.utf8.count <= 255)

            let item = MusicItem(
                id: MusicItem.makeID(trackID: track.id, format: .m4a),
                track: track,
                format: .m4a,
                destinationRoot: root.path,
                stage: .downloading,
                progress: 1.42
            )
            let row = item.transferRow(missing: false)
            #expect(row.progress == 100)
            #expect(!TransferText.progressLine(row).isEmpty)
            #expect(!TransferText.statusLine(row).isEmpty)
            #expect(!TransferText.compactStatus(row).isEmpty)
        }

        // 1,000-track collection scales cleanly through TransferRow & TransferQuery
        let thousand: [TransferRow] = (1...1000).map { i in
            let t = SpotifyTrack(id: "bulk-\(i)", title: "Track \(i)", artists: ["Artist \(i % 20)"], album: "Big Playlist", trackNumber: i, durationMs: 180_000)
            return MusicItem(id: "m-\(i)", track: t, format: .m4a, destinationRoot: root.path, stage: .finished, progress: 1.0, outputPath: "/tmp/Music/\(i).m4a").transferRow(missing: false)
        }
        let filtered = TransferQuery.apply(thousand, filter: .finished, text: "Track 999", sort: .name, reversed: false)
        #expect(filtered.map(\.name) == ["Track 999"])
    }
}
