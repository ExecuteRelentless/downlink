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

    /// Up to five folders chosen for single downloads, newest first; never the default.
    public var recentDestinations: [URL] {
        get { (defaults.stringArray(forKey: "recentDestinations") ?? []).map { URL(fileURLWithPath: $0, isDirectory: true) } }
        nonmutating set { defaults.set(newValue.map(\.path), forKey: "recentDestinations") }
    }

    /// The engine's last `--to`, kept until an add needs another folder.
    public var lastEngineDir: URL? {
        get { defaults.string(forKey: "lastEngineDir").map { URL(fileURLWithPath: $0, isDirectory: true) } }
        nonmutating set { defaults.set(newValue?.path, forKey: "lastEngineDir") }
    }

    /// Owner decision: off by default, so a finished download stops sharing.
    public var keepSharing: Bool {
        get { defaults.bool(forKey: "keepSharing") }
        nonmutating set { defaults.set(newValue, forKey: "keepSharing") }
    }

    /// Play a sound when a download finishes; on unless turned off.
    public var completionSound: Bool {
        get { defaults.object(forKey: "completionSound") as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: "completionSound") }
    }

    /// Download and upload rates drawn on the Dock icon; on unless turned off.
    public var dockBadge: Bool {
        get { defaults.object(forKey: "dockBadge") as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: "dockBadge") }
    }

    public var lastUpdateCheck: Date? {
        get { defaults.object(forKey: "lastUpdateCheck") as? Date }
        nonmutating set { defaults.set(newValue, forKey: "lastUpdateCheck") }
    }

    /// The newest torlnk the registry reported, so the offer survives relaunches between checks.
    public var latestKnownTorlnk: SemVer? {
        get { defaults.string(forKey: "latestKnownTorlnk").flatMap(SemVer.init(parsing:)) }
        nonmutating set { defaults.set(newValue?.description, forKey: "latestKnownTorlnk") }
    }

    /// That release's `engines.node`, for the Node gate when the Update button is pressed.
    public var latestKnownNodeRange: String? {
        get { defaults.string(forKey: "latestKnownNodeRange") }
        nonmutating set { defaults.set(newValue, forKey: "latestKnownNodeRange") }
    }

    /// The torlnk version that last started, so a newer one's first start backs up the state.
    public var lastStartedTorlnk: SemVer? {
        get { defaults.string(forKey: "lastStartedTorlnk").flatMap(SemVer.init(parsing:)) }
        nonmutating set { defaults.set(newValue?.description, forKey: "lastStartedTorlnk") }
    }

    /// Settings' "Check for Downlink updates automatically"; on unless turned off.
    public var autoCheckAppUpdates: Bool {
        get { defaults.object(forKey: "autoCheckAppUpdates") as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: "autoCheckAppUpdates") }
    }

    /// The last Downlink update check, automatic or by hand.
    public var lastAppUpdateCheck: Date? {
        get { defaults.object(forKey: "lastAppUpdateCheck") as? Date }
        nonmutating set { defaults.set(newValue, forKey: "lastAppUpdateCheck") }
    }

    /// Music output format: `.m4a` (default) or `.mp3`.
    public var musicFormat: MusicFormat {
        get { defaults.string(forKey: "musicFormat").flatMap(MusicFormat.init(rawValue:)) ?? .m4a }
        nonmutating set { defaults.set(newValue.rawValue, forKey: "musicFormat") }
    }

    /// Chosen destination folder for Music downloads; `nil` means default `downloadDir/Music`.
    public var musicDestination: URL? {
        get { defaults.string(forKey: "musicDestination").map { URL(fileURLWithPath: $0, isDirectory: true) } }
        nonmutating set { defaults.set(newValue?.standardizedFileURL.path, forKey: "musicDestination") }
    }

    public var lastYtDlpUpdateCheck: Date? {
        get { defaults.object(forKey: "lastYtDlpUpdateCheck") as? Date }
        nonmutating set { defaults.set(newValue, forKey: "lastYtDlpUpdateCheck") }
    }

    public var latestKnownYtDlp: YtDlpVersion? {
        get { defaults.string(forKey: "latestKnownYtDlp").flatMap(YtDlpVersion.init(parsing:)) }
        nonmutating set { defaults.set(newValue?.description, forKey: "latestKnownYtDlp") }
    }
}
