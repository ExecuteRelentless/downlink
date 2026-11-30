import CryptoKit
import Foundation

/// Streams the disk image into `app-updates/<name>.part`, never past the signed size, then
/// keeps it only when the exact size and SHA-256 match. Anything else leaves no file behind.
public enum DownloadVerifier {
    public enum Failure: Error, Equatable, Sendable {
        /// Short, long or changed: "The download was incomplete or changed".
        case mismatch
    }

    /// A disk image already in `dir` with the right size and hash. A wrong one is deleted.
    public static func cached(_ dmg: UpdateManifest.DMG, in dir: URL) -> URL? {
        let url = dir.appendingPathComponent(dmg.name)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        if let digest = try? digest(url), digest == (dmg.size, dmg.sha256.lowercased()) { return url }
        try? FileManager.default.removeItem(at: url)
        return nil
    }

    /// `progress` gets the bytes written so far after each chunk.
    public static func download<Chunks: AsyncSequence>(
        _ chunks: Chunks, _ dmg: UpdateManifest.DMG, into dir: URL, progress: @Sendable (Int64) -> Void
    ) async throws -> URL where Chunks.Element == Data {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let part = dir.appendingPathComponent(dmg.name + ".part")
        let target = dir.appendingPathComponent(dmg.name)
        try? FileManager.default.removeItem(at: part)
        guard FileManager.default.createFile(atPath: part.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        do {
            let handle = try FileHandle(forWritingTo: part)
            defer { try? handle.close() }
            var hasher = SHA256()
            var received: Int64 = 0
            for try await chunk in chunks {
                guard received + Int64(chunk.count) <= dmg.size else { throw Failure.mismatch }
                try handle.write(contentsOf: chunk)
                hasher.update(data: chunk)
                received += Int64(chunk.count)
                progress(received)
            }
            let sha = hasher.finalize().map { String(format: "%02x", $0) }.joined()
            guard received == dmg.size, sha == dmg.sha256.lowercased() else { throw Failure.mismatch }
            try? FileManager.default.removeItem(at: target)
            try FileManager.default.moveItem(at: part, to: target)
            return target
        } catch {
            try? FileManager.default.removeItem(at: part)
            throw error
        }
    }

    /// Size and lowercase hex SHA-256, read in 1 MB pieces.
    public static func digest(_ file: URL) throws -> (Int64, String) {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        var size: Int64 = 0
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
            size += Int64(chunk.count)
        }
        return (size, hasher.finalize().map { String(format: "%02x", $0) }.joined())
    }
}
