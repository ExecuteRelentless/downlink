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

/// Safe filename and `<root>/<Artist>/<Album>/<NN> - <Title>.<ext>` destination resolution.
public enum MusicPath {
    public static func sanitiseComponent(_ raw: String, fallback: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\:?*\"<>|")
        var cleaned = raw.unicodeScalars.map { scalar -> String in
            if scalar.value <= 0x1F || invalid.contains(scalar) {
                return "-"
            }
            return String(scalar)
        }.joined()
        cleaned = cleaned.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        if cleaned.isEmpty || cleaned == "." || cleaned == ".." {
            return fallback
        }
        // Keep path components safely under HFS+/APFS 255-byte limit.
        if cleaned.count > 120 {
            cleaned = String(cleaned.prefix(120)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return cleaned.isEmpty ? fallback : cleaned
    }

    public static func destination(root: URL, track: SpotifyTrack, format: MusicFormat) -> URL {
        let artistFolder = sanitiseComponent(track.primaryArtist, fallback: "Unknown Artist")
        let albumFolder = sanitiseComponent(track.album ?? "Singles", fallback: "Singles")
        let titlePart = sanitiseComponent(track.title, fallback: "Untitled Track")
        let fileStem: String = if let number = track.trackNumber, number > 0 {
            String(format: "%02d - %@", number, titlePart)
        } else {
            titlePart
        }
        return root
            .appendingPathComponent(artistFolder, isDirectory: true)
            .appendingPathComponent(albumFolder, isDirectory: true)
            .appendingPathComponent("\(fileStem).\(format.fileExtension)", isDirectory: false)
    }

    public static func uniqueDestination(
        for target: URL,
        exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }
    ) -> URL {
        guard exists(target) else { return target }
        let dir = target.deletingLastPathComponent()
        let ext = target.pathExtension
        let stem = target.deletingPathExtension().lastPathComponent
        var n = 2
        while true {
            let candidate = dir.appendingPathComponent(ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)")
            if !exists(candidate) { return candidate }
            n += 1
        }
    }
}
