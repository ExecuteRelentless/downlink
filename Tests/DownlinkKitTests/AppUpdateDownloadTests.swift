import CryptoKit
import Foundation
import Testing
import DownlinkKit

/// `DownloadVerifier` on temp files: chunks in, a verified disk image (or nothing) out.
@Suite struct AppUpdateDownloadTests {
    let dir: TempDir
    init() throws { dir = try TempDir() }

    let body = Data((0..<3_000).map { UInt8($0 % 251) })
    var dmg: UpdateManifest.DMG {
        .init(name: "Downlink-1.2.1.dmg", size: Int64(body.count),
              sha256: SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined())
    }

    func stream(_ data: Data, chunk: Int = 1_000, thenFail: Error? = nil) -> AsyncThrowingStream<Data, Error> {
        AsyncThrowingStream { continuation in
            var offset = 0
            while offset < data.count {
                continuation.yield(data.subdata(in: offset..<min(offset + chunk, data.count)))
                offset += chunk
            }
            continuation.finish(throwing: thenFail)
        }
    }

    var contents: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: dir.url.path)) ?? []).sorted() }

    @Test func theRightBytesBecomeTheDiskImageWithProgress() async throws {
        let seen = Seen()
        let url = try await DownloadVerifier.download(stream(body), dmg, into: dir.url) { seen.add($0) }
        #expect(url == dir.path("Downlink-1.2.1.dmg"))
        #expect(try Data(contentsOf: url) == body)
        #expect(contents == ["Downlink-1.2.1.dmg"])
        #expect(seen.values == [1_000, 2_000, 3_000])
    }

    @Test func aShortFileIsRemoved() async throws {
        await #expect(throws: DownloadVerifier.Failure.mismatch) {
            try await DownloadVerifier.download(stream(body.prefix(2_999)), dmg, into: dir.url) { _ in }
        }
        #expect(contents.isEmpty)
    }

    @Test func aLongFileStopsAtTheFirstExtraByteAndIsRemoved() async throws {
        let seen = Seen()
        await #expect(throws: DownloadVerifier.Failure.mismatch) {
            try await DownloadVerifier.download(stream(body + Data(count: 5_000)), dmg, into: dir.url) { seen.add($0) }
        }
        #expect(contents.isEmpty)
        #expect(seen.values.last ?? 0 <= 3_000, "nothing past the declared size is written")
    }

    @Test func aWrongHashIsRemoved() async throws {
        var changed = body
        changed[10] ^= 0xFF
        await #expect(throws: DownloadVerifier.Failure.mismatch) {
            try await DownloadVerifier.download(stream(changed), dmg, into: dir.url) { _ in }
        }
        #expect(contents.isEmpty)
    }

    @Test func aBrokenConnectionLeavesNoPartFile() async throws {
        await #expect(throws: URLError.self) {
            try await DownloadVerifier.download(stream(body.prefix(1_500), thenFail: URLError(.networkConnectionLost)), dmg, into: dir.url) { _ in }
        }
        #expect(contents.isEmpty)
    }

    @Test func aVerifiedDiskImageAlreadyThereIsReusedAndABadOneIsNot() throws {
        #expect(DownloadVerifier.cached(dmg, in: dir.url) == nil)
        try body.write(to: dir.path("Downlink-1.2.1.dmg"))
        #expect(DownloadVerifier.cached(dmg, in: dir.url) == dir.path("Downlink-1.2.1.dmg"))
        try (body.prefix(2_000) + Data(count: 1_000)).write(to: dir.path("Downlink-1.2.1.dmg"))
        #expect(DownloadVerifier.cached(dmg, in: dir.url) == nil)
        #expect(contents.isEmpty, "a stale copy is removed so it can't be opened later")
    }

    @Test func aStalePartFileFromAnEarlierTryIsReplaced() async throws {
        try Data(repeating: 7, count: 2_000).write(to: dir.path("Downlink-1.2.1.dmg.part"))
        let url = try await DownloadVerifier.download(stream(body), dmg, into: dir.url) { _ in }
        #expect(try Data(contentsOf: url) == body)
        #expect(contents == ["Downlink-1.2.1.dmg"])
    }
}

final class Seen: @unchecked Sendable {
    private let lock = NSLock()
    private var _values: [Int64] = []
    func add(_ value: Int64) { lock.withLock { _values.append(value) } }
    var values: [Int64] { lock.withLock { _values } }
}
