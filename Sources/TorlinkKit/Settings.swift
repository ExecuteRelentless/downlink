import Foundation

/// The app's few preferences, in UserDefaults.
public struct Settings {
    let defaults: UserDefaults
    let defaultDownloadDir: URL

    public init(defaults: UserDefaults, defaultDownloadDir: URL) {
        self.defaults = defaults
        self.defaultDownloadDir = defaultDownloadDir
    }

    public var downloadDir: URL {
        get { defaults.string(forKey: "downloadDir").map { URL(fileURLWithPath: $0) } ?? defaultDownloadDir }
        nonmutating set { defaults.set(newValue.path, forKey: "downloadDir") }
    }

    /// Owner decision: off by default, so a finished download stops sharing.
    public var keepSharing: Bool {
        get { defaults.bool(forKey: "keepSharing") }
        nonmutating set { defaults.set(newValue, forKey: "keepSharing") }
    }

    public var torlnkOverride: URL? {
        get { defaults.string(forKey: "torlnkOverride").map { URL(fileURLWithPath: $0) } }
        nonmutating set { defaults.set(newValue?.path, forKey: "torlnkOverride") }
    }
}
