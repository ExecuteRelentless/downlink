import Foundation

/// Where the app keeps things. Tests and verification runs point every path at temp dirs.
public struct AppEnvironment: Sendable {
    public var home: URL
    /// App-owned state: `engine/` (TORLINK_STATE_DIR for torlnk) and `engine.pid`.
    public var stateRoot: URL
    public var defaultDownloadDir: URL
    /// `Contents/Helpers/node`, or `DOWNLINK_NODE`.
    public var node: URL?
    /// `Contents/Resources/engine`, or `DOWNLINK_ENGINE` (any folder holding
    /// `node_modules/torlnk`, for `swift run` and tests).
    public var bundledEngine: URL?
    /// `Contents/Resources/npm`, which installs engine updates.
    public var npm: URL?
    /// `Contents/Resources/licenses`.
    public var licenses: URL?
    /// `DOWNLINK_ENGINE` is set: run that engine as it is, never an update.
    public var developerOverride: Bool
    /// npm's cache while an update installs; emptied afterwards.
    public var npmCache: URL
    /// The running `.app`, when there is one (not under `swift run`).
    public var appBundle: URL?
    /// That bundle's `CFBundleIdentifier`.
    public var bundleID: String?
    /// That bundle's `CFBundleShortVersionString`.
    public var appVersion: SemVer?
    /// `DOWNLINK_UPDATE_BASE`: where a rehearsal reads `update.json` and the disk image.
    public var updateBase: URL?
    /// `Contents/Helpers/yt-dlp`, or `DOWNLINK_YTDLP`.
    public var ytDlp: URL?
    /// `Contents/Helpers/ffmpeg`, or `DOWNLINK_FFMPEG`.
    public var ffmpeg: URL?
    /// `Contents/Resources/music`, or `DOWNLINK_MUSIC_DIR`.
    public var bundledMusicDir: URL?
    /// `DOWNLINK_YTDLP` is set: run that binary as-is, without self-updates.
    public var ytDlpDeveloperOverride: Bool

    public init(home: URL, stateRoot: URL, defaultDownloadDir: URL, node: URL? = nil, bundledEngine: URL? = nil,
                npm: URL? = nil, licenses: URL? = nil, developerOverride: Bool = false, npmCache: URL? = nil,
                appBundle: URL? = nil, bundleID: String? = nil, appVersion: SemVer? = nil, updateBase: URL? = nil,
                ytDlp: URL? = nil, ffmpeg: URL? = nil, bundledMusicDir: URL? = nil, ytDlpDeveloperOverride: Bool = false) {
        self.home = home
        self.stateRoot = stateRoot
        self.defaultDownloadDir = defaultDownloadDir
        self.node = node
        self.bundledEngine = bundledEngine
        self.npm = npm
        self.licenses = licenses
        self.developerOverride = developerOverride
        self.npmCache = npmCache ?? stateRoot.appendingPathComponent("npm-cache", isDirectory: true)
        self.appBundle = appBundle
        self.bundleID = bundleID
        self.appVersion = appVersion
        self.updateBase = updateBase
        self.ytDlp = ytDlp
        self.ffmpeg = ffmpeg
        self.bundledMusicDir = bundledMusicDir
        self.ytDlpDeveloperOverride = ytDlpDeveloperOverride
    }

    public var engineStateDir: URL { stateRoot.appendingPathComponent("engine", isDirectory: true) }
    public var pidFile: URL { stateRoot.appendingPathComponent("engine.pid") }
    /// Where online-drive downloads are written before they move to the chosen folder.
    public var stagingDir: URL { stateRoot.appendingPathComponent("Staging", isDirectory: true) }
    /// The app's own record of each item's destination (`DestinationLedger`).
    public var ledgerFile: URL { stateRoot.appendingPathComponent("destinations.json") }
    /// Engines installed by the Update button (`EngineStore`).
    public var engineUpdates: URL { stateRoot.appendingPathComponent("engine-updates", isDirectory: true) }
    /// The app updater's downloads, cached manifest, swap script and result file.
    public var appUpdates: URL { stateRoot.appendingPathComponent("app-updates", isDirectory: true) }
    /// Engine state saved before a newer engine's first start.
    public var engineBackups: URL { stateRoot.appendingPathComponent("engine-backups", isDirectory: true) }
    /// Updated `yt-dlp` binaries installed into Application Support (`YtDlpStore`).
    public var ytDlpUpdates: URL { stateRoot.appendingPathComponent("yt-dlp-updates", isDirectory: true) }
    /// Temporary staging directory for music downloads and tagging before moving to the final Music folder.
    public var musicStagingDir: URL { stateRoot.appendingPathComponent("music-staging", isDirectory: true) }
    /// Persisted list of Music items.
    public var musicQueueFile: URL { stateRoot.appendingPathComponent("music-queue.json") }

    /// The real app. The state folder is named after the bundle id, never "torlink": the CLI
    /// already owns ~/Library/Application Support/torlink and APFS is case-insensitive.
    /// `DOWNLINK_STATE_DIR` and `DOWNLINK_DOWNLOAD_DIR` override both locations;
    /// `DOWNLINK_ENGINE` and `DOWNLINK_NODE` the engine.
    public static func live(bundleID: String?, bundleURL: URL?,
                            processEnvironment: [String: String] = ProcessInfo.processInfo.environment) -> AppEnvironment {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let id = bundleID ?? "com.executerelentless.downlink.debug"
        let state = processEnvironment["DOWNLINK_STATE_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? home.appendingPathComponent("Library/Application Support/\(id)", isDirectory: true)
        let downloads = processEnvironment["DOWNLINK_DOWNLOAD_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? home.appendingPathComponent("Downloads/Downlink", isDirectory: true)
        let contents = bundleURL?.appendingPathComponent("Contents", isDirectory: true)
        let resources = contents?.appendingPathComponent("Resources", isDirectory: true)
        var env = AppEnvironment(
            home: home, stateRoot: state, defaultDownloadDir: downloads,
            node: contents?.appendingPathComponent("Helpers/node"),
            bundledEngine: resources?.appendingPathComponent("engine", isDirectory: true),
            npm: resources?.appendingPathComponent("npm", isDirectory: true),
            licenses: resources?.appendingPathComponent("licenses", isDirectory: true),
            npmCache: home.appendingPathComponent("Library/Caches/\(id)/npm", isDirectory: true),
            ytDlp: contents?.appendingPathComponent("Helpers/yt-dlp"),
            ffmpeg: contents?.appendingPathComponent("Helpers/ffmpeg"),
            bundledMusicDir: resources?.appendingPathComponent("music", isDirectory: true))
        if let bundleURL, bundleURL.pathExtension == "app" {
            env.appBundle = bundleURL
            env.bundleID = bundleID
            let info = NSDictionary(contentsOf: bundleURL.appendingPathComponent("Contents/Info.plist"))
            env.appVersion = (info?["CFBundleShortVersionString"] as? String).flatMap(AppUpdateCheck.strictVersion)
        }
        env.updateBase = AppUpdateFeed.base(from: processEnvironment["DOWNLINK_UPDATE_BASE"])
        if let node = processEnvironment["DOWNLINK_NODE"] { env.node = URL(fileURLWithPath: node) }
        if let engine = processEnvironment["DOWNLINK_ENGINE"] {
            env.bundledEngine = URL(fileURLWithPath: engine, isDirectory: true)
            env.developerOverride = true
        }
        if let ytDlp = processEnvironment["DOWNLINK_YTDLP"] {
            env.ytDlp = URL(fileURLWithPath: ytDlp)
            env.ytDlpDeveloperOverride = true
        }
        if let ffmpeg = processEnvironment["DOWNLINK_FFMPEG"] { env.ffmpeg = URL(fileURLWithPath: ffmpeg) }
        if let musicDir = processEnvironment["DOWNLINK_MUSIC_DIR"] { env.bundledMusicDir = URL(fileURLWithPath: musicDir, isDirectory: true) }
        return env
    }
}
