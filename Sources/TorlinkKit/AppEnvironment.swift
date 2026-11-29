import Foundation

/// Where the app keeps things. Tests and verification runs point every path at temp dirs.
public struct AppEnvironment: Sendable {
    public var home: URL
    /// App-owned state: `engine/` (TORLINK_STATE_DIR for torlnk) and `engine.pid`.
    public var stateRoot: URL
    public var defaultDownloadDir: URL
    public var systemDirs: [URL]
    /// `TORLINK_MAC_NODE` and `TORLINK_MAC_ENGINE` (an engine folder holding
    /// `node_modules/torlnk`), for `swift run` and tests: run that engine as it is.
    public var developerEngine: (node: URL, engine: URL)?

    public init(home: URL, stateRoot: URL, defaultDownloadDir: URL, systemDirs: [URL] = ToolLocator.defaultSystemDirs,
                developerEngine: (node: URL, engine: URL)? = nil) {
        self.home = home
        self.stateRoot = stateRoot
        self.defaultDownloadDir = defaultDownloadDir
        self.systemDirs = systemDirs
        self.developerEngine = developerEngine
    }

    public var engineStateDir: URL { stateRoot.appendingPathComponent("engine", isDirectory: true) }
    public var pidFile: URL { stateRoot.appendingPathComponent("engine.pid") }
    /// Where online-drive downloads are written before they move to the chosen folder.
    public var stagingDir: URL { stateRoot.appendingPathComponent("Staging", isDirectory: true) }
    /// The app's own record of each item's destination (`DestinationLedger`).
    public var ledgerFile: URL { stateRoot.appendingPathComponent("destinations.json") }

    /// The real app. The state folder is named after the bundle id, never "torlink": the CLI
    /// already owns ~/Library/Application Support/torlink and APFS is case-insensitive.
    /// `TORLINK_MAC_STATE_DIR` and `TORLINK_MAC_DOWNLOAD_DIR` override both locations.
    public static func live(bundleID: String?, processEnvironment: [String: String] = ProcessInfo.processInfo.environment) -> AppEnvironment {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let id = bundleID ?? "com.executerelentless.torlink.debug"
        let state = processEnvironment["TORLINK_MAC_STATE_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? home.appendingPathComponent("Library/Application Support/\(id)", isDirectory: true)
        let downloads = processEnvironment["TORLINK_MAC_DOWNLOAD_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? home.appendingPathComponent("Downloads/torlink", isDirectory: true)
        var developer: (node: URL, engine: URL)?
        if let node = processEnvironment["TORLINK_MAC_NODE"], let engine = processEnvironment["TORLINK_MAC_ENGINE"] {
            developer = (URL(fileURLWithPath: node), URL(fileURLWithPath: engine, isDirectory: true))
        }
        return AppEnvironment(home: home, stateRoot: state, defaultDownloadDir: downloads, developerEngine: developer)
    }
}
