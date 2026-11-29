import Foundation

/// Removes what the bundled engine never loads, by pattern only: never by folder name like
/// `test` or `docs`, which some packages load from. Licence files always stay.
public enum Prune {
    public struct Report: Sendable {
        public var removed: Int
        public var bytes: Int64
    }

    static let keptPrebuilds: Set<String> = ["darwin-arm64", "darwin-x64"]
    static let fileSuffixes = [".bare", ".map", ".d.ts", ".d.mts", ".d.cts"]

    public static func run(_ root: URL) throws -> Report {
        var doomed: [URL] = []
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey]
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys) else {
            return Report(removed: 0, bytes: 0)
        }
        for case let url as URL in walker {
            let values = try url.resourceValues(forKeys: Set(keys))
            let isDir = values.isDirectory == true && values.isSymbolicLink != true
            if shouldRemove(url, isDirectory: isDir) {
                doomed.append(url)
                if isDir { walker.skipDescendants() }
            }
        }
        var bytes: Int64 = 0
        for url in doomed {
            bytes += size(url)
            try FileManager.default.removeItem(at: url)
        }
        return Report(removed: doomed.count, bytes: bytes)
    }

    static func shouldRemove(_ url: URL, isDirectory: Bool) -> Bool {
        let name = url.lastPathComponent
        let parent = url.deletingLastPathComponent()
        if isDirectory {
            switch parent.lastPathComponent {
            case "node_modules": return name == "node-datachannel" || name == ".bin"
            case "prebuilds": return !keptPrebuilds.contains(name)
            case "torlnk": return name == "preview" && parent.deletingLastPathComponent().lastPathComponent == "node_modules"
            default: return false
            }
        }
        if Licence.isLicenceFile(name) { return false }
        return fileSuffixes.contains { name.hasSuffix($0) }
    }

    private static func size(_ url: URL) -> Int64 {
        guard let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.totalFileAllocatedSizeKey]) else {
            return Int64((try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize) ?? 0)
        }
        var total = Int64((try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize) ?? 0)
        for case let child as URL in walker {
            total += Int64((try? child.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize) ?? 0)
        }
        return total
    }
}
