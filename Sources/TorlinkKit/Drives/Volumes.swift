import Foundation

/// The mounted volumes, as paths. Not called by tests.
public enum Volumes {
    public static func mountedPaths() -> [String] {
        (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: []) ?? []).map(\.path)
    }
}
