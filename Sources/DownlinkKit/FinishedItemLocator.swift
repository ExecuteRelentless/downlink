import Foundation

public enum FinishedItem: Equatable, Sendable {
    case file(URL)
    /// `primaryMedia` is the largest video or audio file inside, if there is one.
    case folder(URL, primaryMedia: URL?)
    case missing
}

/// Where a finished torrent's data is. webtorrent writes every file to
/// `path.join(dir, file.path)` and parse-torrent builds file.path from the torrent's name, so
/// the item is `dir/<name>`: a file for a single-file torrent, a folder otherwise. One
/// exception: fs-chunk-store strips reserved characters from each file's own name (not from
/// folder names), so a single file "Movie: Part 2.mkv" is on disk as "Movie Part 2.mkv".
public enum FinishedItemLocator {
    static let mediaExtensions: Set<String> = [
        "mkv", "mp4", "m4v", "mov", "avi", "wmv", "webm", "mpg", "mpeg", "ts", "m2ts", "ogv",
        "mp3", "m4a", "m4b", "flac", "wav", "aac", "ogg", "opus",
    ]

    /// `chosen`: for an item that downloaded only some files, their paths inside the item's
    /// folder; the media file opened is then one of those, never a skipped file's stub.
    public static func resolve(dir: String, name: String, chosen: Set<String>? = nil) -> FinishedItem {
        guard let url = path(dir: dir, name: name) else { return .missing }
        return resolve(url: url, chosen: chosen)
    }

    /// An item at a known path, such as one the app moved into an online drive. A plain
    /// existence check, so a file the provider evicted (dataless) still counts.
    public static func resolve(url: URL, chosen: Set<String>? = nil) -> FinishedItem {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return .missing }
        return isDirectory.boolValue ? .folder(url, primaryMedia: largestMedia(in: url, chosen: chosen)) : .file(url)
    }

    /// The chosen files' paths inside the item's folder, as `resolve` takes them: each torrent
    /// path without the torrent's name, also with the file name as fs-chunk-store writes it.
    public static func chosenPaths(_ files: [TorrentFile], selected: [Int]?) -> Set<String>? {
        guard let selected else { return nil }
        var paths = Set<String>()
        for index in selected where files.indices.contains(index) {
            let inside = files[index].path.split(separator: "/").dropFirst().map(String.init)
            guard let name = inside.last else { continue }
            let folder = inside.dropLast()
            paths.insert((folder + [name]).joined(separator: "/"))
            paths.insert((folder + [sanitised(name)]).joined(separator: "/"))
        }
        return paths
    }

    /// The item's location when it exists inside `dir`; a cheap check for list rows.
    public static func path(dir: String, name: String) -> URL? {
        // Normalise the way path.join does: drop empty and "." segments, resolve "..", and
        // refuse anything that climbs out of the download folder.
        var parts: [String] = []
        for segment in name.split(separator: "/", omittingEmptySubsequences: true) {
            switch segment {
            case ".": continue
            case "..":
                guard !parts.isEmpty else { return nil }
                parts.removeLast()
            default: parts.append(String(segment))
            }
        }
        guard !parts.isEmpty else { return nil }
        let url = parts.reduce(URL(fileURLWithPath: dir, isDirectory: true)) { $0.appendingPathComponent($1) }
        if FileManager.default.fileExists(atPath: url.path) { return url }
        let stripped = sanitised(parts[parts.count - 1])
        guard !stripped.isEmpty, stripped != parts[parts.count - 1] else { return nil }
        let fallback = url.deletingLastPathComponent().appendingPathComponent(stripped)
        return FileManager.default.fileExists(atPath: fallback.path) ? fallback : nil
    }

    /// fs-chunk-store's `filename-reserved-regex`: `[<>:"/\\|?*\u0000-\u001F]`.
    static func sanitised(_ name: String) -> String {
        String(name.unicodeScalars.filter { !"<>:\"/\\|?*".unicodeScalars.contains($0) && $0.value > 0x1F }.map(Character.init))
    }

    static func largestMedia(in folder: URL, chosen: Set<String>? = nil) -> URL? {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .isRegularFileKey]
        // Relative paths keep the folder's own spelling (no /private prefix from symlinks).
        guard let paths = FileManager.default.enumerator(atPath: folder.path) else { return nil }
        var best: (url: URL, size: Int)?
        for case let path as String in paths where mediaExtensions.contains((path as NSString).pathExtension.lowercased())
            && chosen?.contains(path) != false {
            let file = folder.appendingPathComponent(path)
            let values = try? file.resourceValues(forKeys: keys)
            guard values?.isRegularFile == true, let size = values?.fileSize else { continue }
            if size > (best?.size ?? -1) { best = (file, size) }
        }
        return best?.url
    }
}
