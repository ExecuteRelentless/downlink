import Foundation

public enum MusicFormat: String, Codable, CaseIterable, Sendable {
    case m4a
    case mp3

    public var fileExtension: String { rawValue }

    public var title: String {
        switch self {
        case .m4a: "M4A (AAC)"
        case .mp3: "MP3"
        }
    }
}

public enum MusicPlacement: Codable, Equatable, Hashable, Sendable {
    case singleTrack
    case album(name: String)
    case playlist(name: String)
    case artist(name: String)

    public static func from(collection: SpotifyCollection?) -> MusicPlacement {
        guard let collection else { return .singleTrack }
        return switch collection.kind {
        case .track: .singleTrack
        case .album: .album(name: collection.title)
        case .playlist: .playlist(name: collection.title)
        case .artist: .artist(name: collection.title)
        }
    }
}

/// Safe filename and layout resolution inside the chosen Music folder.
public enum MusicPath {
    private static let maxFilenameUTF8Bytes = 255
    private static let reservedDuplicateSuffixBytes = 12
    private static let moveLock = NSLock()

    public static func sanitiseComponent(_ raw: String, fallback: String, maxUTF8Bytes: Int = 220) -> String {
        let invalid = CharacterSet(charactersIn: "/\\:?*\"<>|")
        var cleaned = raw.unicodeScalars.map { scalar -> String in
            if scalar.value <= 0x1F || invalid.contains(scalar) {
                return "-"
            }
            return String(scalar)
        }.joined()
        cleaned = cleaned.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        if cleaned.isEmpty || cleaned == "." || cleaned == ".." {
            return truncateUTF8(fallback, maxBytes: maxUTF8Bytes)
        }
        cleaned = truncateUTF8(cleaned, maxBytes: maxUTF8Bytes)
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        return cleaned.isEmpty ? truncateUTF8(fallback, maxBytes: maxUTF8Bytes) : cleaned
    }

    public static func destination(
        root: URL,
        track: SpotifyTrack,
        format: MusicFormat,
        placement: MusicPlacement = .singleTrack
    ) -> URL {
        let extPart = ".\(format.fileExtension)"
        let folder: URL
        let prefix: String

        switch placement {
        case .singleTrack:
            folder = root
            let artistPart = sanitiseComponent(track.primaryArtist, fallback: "Unknown Artist", maxUTF8Bytes: 80)
            prefix = "\(artistPart) - "
        case .playlist(let name):
            let folderName = sanitiseComponent(name, fallback: "Playlist", maxUTF8Bytes: 240)
            folder = root.appendingPathComponent(folderName, isDirectory: true)
            let artistPart = sanitiseComponent(track.primaryArtist, fallback: "Unknown Artist", maxUTF8Bytes: 80)
            prefix = "\(artistPart) - "
        case .artist(let name):
            let fallbackArtist = sanitiseComponent(track.primaryArtist, fallback: "Unknown Artist", maxUTF8Bytes: 240)
            let folderName = sanitiseComponent(name, fallback: fallbackArtist, maxUTF8Bytes: 240)
            folder = root.appendingPathComponent(folderName, isDirectory: true)
            let artistPart = sanitiseComponent(track.primaryArtist, fallback: "Unknown Artist", maxUTF8Bytes: 80)
            prefix = "\(artistPart) - "
        case .album(let name):
            let rawAlbum = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? (track.album ?? "Singles") : name
            let folderName = sanitiseComponent(rawAlbum, fallback: "Singles", maxUTF8Bytes: 240)
            folder = root.appendingPathComponent(folderName, isDirectory: true)
            prefix = (track.trackNumber.flatMap { $0 > 0 ? String(format: "%02d - ", $0) : nil }) ?? ""
        }

        let titleBudget = max(16, maxFilenameUTF8Bytes - prefix.utf8.count - extPart.utf8.count - reservedDuplicateSuffixBytes)
        let titlePart = sanitiseComponent(track.title, fallback: "Untitled Track", maxUTF8Bytes: titleBudget)
        return folder.appendingPathComponent("\(prefix)\(titlePart)\(extPart)", isDirectory: false)
    }

    public static func uniqueDestination(
        for target: URL,
        exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }
    ) -> URL {
        guard exists(target) else { return target }
        let dir = target.deletingLastPathComponent()
        let ext = target.pathExtension
        let extSuffix = ext.isEmpty ? "" : ".\(ext)"
        let stem = target.deletingPathExtension().lastPathComponent
        var n = 2
        while true {
            let numSuffix = " \(n)\(extSuffix)"
            let stemBudget = max(1, maxFilenameUTF8Bytes - numSuffix.utf8.count)
            let boundedStem = truncateUTF8(stem, maxBytes: stemBudget)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let finalStem = boundedStem.isEmpty ? "Track" : boundedStem
            let candidate = dir.appendingPathComponent("\(finalStem)\(numSuffix)")
            if !exists(candidate) { return candidate }
            n += 1
        }
    }

    /// Atomically picks an unused destination filename and moves `source` there, serializing in-process callers
    /// and retrying on `EEXIST` if a file appears between existence check and move.
    public static func moveToUniqueDestination(from source: URL, desired: URL) throws -> URL {
        try moveLock.withLock {
            var excluded = Set<String>()
            for _ in 0..<10_000 {
                let candidate = uniqueDestination(for: desired) { url in
                    excluded.contains(url.path) || FileManager.default.fileExists(atPath: url.path)
                }
                do {
                    try Relocator.move(source, to: candidate)
                    return candidate
                } catch where isFileExistsError(error) {
                    excluded.insert(candidate.path)
                }
            }
            let fallback = uniqueDestination(for: desired)
            try Relocator.move(source, to: fallback)
            return fallback
        }
    }

    private static func isFileExistsError(_ error: Error) -> Bool {
        var current: NSError? = error as NSError
        while let nsError = current {
            if nsError.domain == NSCocoaErrorDomain && nsError.code == NSFileWriteFileExistsError {
                return true
            }
            if nsError.domain == NSPOSIXErrorDomain && nsError.code == Int(EEXIST) {
                return true
            }
            current = nsError.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }

    private static func truncateUTF8(_ text: String, maxBytes: Int) -> String {
        guard text.utf8.count > maxBytes else { return text }
        var result = ""
        var usedBytes = 0
        for ch in text {
            let bytes = ch.utf8.count
            if usedBytes + bytes > maxBytes { break }
            result.append(ch)
            usedBytes += bytes
        }
        return result
    }

    /// Walks up from `url` until an existing directory is found (useful for opening folder choosers
    /// or inspecting drives when the target subfolder hasn't been created yet).
    public static func nearestExistingDirectory(_ url: URL) -> URL {
        var current = url.standardizedFileURL
        var isDir: ObjCBool = false
        while current.path != "/" {
            if FileManager.default.fileExists(atPath: current.path, isDirectory: &isDir), isDir.boolValue {
                return current
            }
            current = current.deletingLastPathComponent()
        }
        return URL(fileURLWithPath: "/", isDirectory: true)
    }
}
