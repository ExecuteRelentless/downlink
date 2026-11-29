import Foundation


public enum AppInfo {
    public static let name = "Downlink"
    /// Where the app is downloaded from, for a damaged copy or an engine that needs a newer app.
    public static let releasesURL = URL(string: "https://github.com/ExecuteRelentless/downlink/releases/latest")!
}
