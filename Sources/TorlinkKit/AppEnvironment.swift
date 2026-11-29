import Foundation

/// Where the app keeps things. Tests and verification runs point every path at temp dirs.
public struct AppEnvironment: Sendable {
    public var home: URL
    /// App-owned state: `engine/` (TORLINK_STATE_DIR for torlnk) and `engine.pid`.
    public var stateRoot: URL
    public var defaultDownloadDir: URL
    /// `Contents/Helpers/node`, or `TORLINK_MAC_NODE`.
    public var node: URL?
    /// `Contents/Resources/engine`, or `TORLINK_MAC_ENGINE` (any folder holding
    /// `node_modules/torlnk`, for `swift run` and tests).
    public var bundledEngine: URL?
    /// `Contents/Resources/npm`, which installs engine updates.
    public var npm: URL?
    /// `Contents/Resources/licenses`.
    public var licenses: URL?
    /// `TORLINK_MAC_ENGINE` is set: run that engine as it is, never an update.
    public var developerOverride: Bool
    /// npm's cache while an update installs; emptied afterwards.
    public var npmCache: URL

    public init(home: URL, stateRoot: URL, defaultDownloadDir: URL, node: URL? = nil, bundledEngine: URL? = nil,
                npm: URL? = nil, licenses: URL? = nil, developerOverride: Bool = false, npmCache: URL? = nil) {
        self.home = home
        self.stateRoot = stateRoot
        self.defaultDownloadDir = defaultDownloadDir
        self.node = node
        self.bundledEngine = bundledEngine
        self.npm = npm
        self.licenses = licenses
        self.developerOverride = developerOverride
        self.npmCache = npmCache ?? stateRoot.appendingPathComponent("npm-cache", isDirectory: true)
    }

    public var engineStateDir: URL { stateRoot.appendingPathComponent("engine", isDirectory: true) }
    public var pidFile: URL { stateRoot.appendingPathComponent("engine.pid") }
    /// Where online-drive downloads are written before they move to the chosen folder.
    public var stagingDir: URL { stateRoot.appendingPathComponent("Staging", isDirectory: true) }
    /// The app's own record of each item's destination (`DestinationLedger`).
    public var ledgerFile: URL { stateRoot.appendingPathComponent("destinations.json") }
    /// Engines installed by the Update button (`EngineStore`).
    public var engineUpdates: URL { stateRoot.appendingPathComponent("engine-updates", isDirectory: true) }
    /// Engine state saved before a newer engine's first start.
    public var engineBackups: URL { stateRoot.appendingPathComponent("engine-backups", isDirectory: true) }

    /// The real app. The state folder is named after the bundle id, never "torlink": the CLI
    /// already owns ~/Library/Application Support/torlink and APFS is case-insensitive.
    /// `TORLINK_MAC_STATE_DIR` and `TORLINK_MAC_DOWNLOAD_DIR` override both locations;
    /// `TORLINK_MAC_ENGINE` and `TORLINK_MAC_NODE` the engine.
    public static func live(bundleID: String?, bundleURL: URL?,
                            processEnvironment: [String: String] = ProcessInfo.processInfo.environment) -> AppEnvironment {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let id = bundleID ?? "com.executerelentless.torlink.debug"
        let state = processEnvironment["TORLINK_MAC_STATE_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? home.appendingPathComponent("Library/Application Support/\(id)", isDirectory: true)
        let downloads = processEnvironment["TORLINK_MAC_DOWNLOAD_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? home.appendingPathComponent("Downloads/torlink", isDirectory: true)
        let contents = bundleURL?.appendingPathComponent("Contents", isDirectory: true)
        let resources = contents?.appendingPathComponent("Resources", isDirectory: true)
        var env = AppEnvironment(
            home: home, stateRoot: state, defaultDownloadDir: downloads,
            node: contents?.appendingPathComponent("Helpers/node"),
            bundledEngine: resources?.appendingPathComponent("engine", isDirectory: true),
            npm: resources?.appendingPathComponent("npm", isDirectory: true),
            licenses: resources?.appendingPathComponent("licenses", isDirectory: true),
            npmCache: home.appendingPathComponent("Library/Caches/\(id)/npm", isDirectory: true))
        if let node = processEnvironment["TORLINK_MAC_NODE"] { env.node = URL(fileURLWithPath: node) }
        if let engine = processEnvironment["TORLINK_MAC_ENGINE"] {
            env.bundledEngine = URL(fileURLWithPath: engine, isDirectory: true)
            env.developerOverride = true
        }
        return env
    }
}
